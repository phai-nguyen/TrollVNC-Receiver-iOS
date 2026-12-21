// SPDX-License-Identifier: MIT
// Bounded ALAC inbox, used by the network and decoder threads only.
// FLUSH and STOP are out-of-band so a full queue cannot hide a seek.
use super::Command;
use std::collections::VecDeque;
use std::sync::{Arc, Condvar, Mutex};
use std::time::Duration;

#[derive(Default)]
struct State {
    queue: VecDeque<Command>,
    flush: bool,
    stopped: bool,
    drops: u32,
    lost: u32,
    first_ns: Option<u64>,
    wake_packets: Option<usize>,
    resend_replies: u32,
    late: u32,
    filled: u32,
    retries: u32,
}
struct Shared {
    state: Mutex<State>,
    ready: Condvar,
    limit: usize,
    frames: u32,
    lead: usize,
}
#[derive(Clone)]
pub(super) struct Sender(Arc<Shared>);
pub(super) struct Receiver(Arc<Shared>);

#[cfg(test)]
pub(super) fn channel(limit: usize) -> (Sender, Receiver) {
    stream(limit, 352, crate::jitter::MAX_LEAD)
}
pub(super) fn stream(limit: usize, frames: u32, lead: usize) -> (Sender, Receiver) {
    let shared = Arc::new(Shared {
        state: Mutex::default(),
        ready: Condvar::new(),
        limit, frames, lead,
    });
    (Sender(shared.clone()), Receiver(shared))
}
impl Sender {
    pub(super) fn lead(&self) -> usize { self.0.lead }
    pub(super) fn network(&self, reply: bool, late: bool) {
        if !reply && !late { return; }
        let mut s = self.0.state.lock().unwrap();
        s.resend_replies = s.resend_replies.saturating_add(reply as u32);
        s.late = s.late.saturating_add(late as u32);
    }
    pub(super) fn repairs(&self, filled:u32, retries:u32) {
        if filled == 0 && retries == 0 { return; }
        let mut s = self.0.state.lock().unwrap();
        s.filled = s.filled.saturating_add(filled);
        s.retries = s.retries.saturating_add(retries);
    }
    pub(super) fn send(&self, cmd: Command) {
        let mut s = self.0.state.lock().unwrap();
        if s.stopped {
            return;
        }
        match cmd {
            Command::Stop => {
                s.queue.clear();
                s.stopped = true;
            }
            Command::Flush => {
                s.queue.clear();
                s.first_ns = None;
                s.flush = true;
            }
            _ => {
                s.first_ns.get_or_insert_with(crate::clock::now_ns);
                if matches!(cmd, Command::Silence { .. }) {
                    s.lost = s.lost.saturating_add(1);
                }
                if s.queue.len() >= self.0.limit {
                    s.queue.pop_front();
                    s.drops = s.drops.saturating_add(1);
                }
                s.queue.push_back(cmd);
                if s.queue.len() > 1 && s.wake_packets != Some(s.queue.len()) {
                    return;
                }
            }
        }
        drop(s);
        self.0.ready.notify_one();
    }
}
impl Receiver {
    pub(super) fn lead(&self) -> usize { self.0.lead }
    pub(super) fn frames(&self) -> u32 { self.0.frames }
    pub(super) fn first_ns(&self) -> Option<u64> { self.0.state.lock().unwrap().first_ns }
    pub(super) fn network(&self) -> (u32,u32) {
        let s = self.0.state.lock().unwrap();
        (s.resend_replies,s.late)
    }
    pub(super) fn repairs(&self) -> (u32,u32) {
        let s = self.0.state.lock().unwrap();
        (s.filled,s.retries)
    }
    pub(super) fn stats(&self) -> (u32, u32, u32) {
        let s = self.0.state.lock().unwrap();
        (s.queue.len() as u32, s.drops, s.lost)
    }
    pub(super) fn interrupted(&self) -> bool {
        let s = self.0.state.lock().unwrap();
        s.stopped || s.flush
    }
    // The single decoder may also wake on a full game startup budget.
    // Install the threshold under the same mutex as send to avoid lost wakes.
    pub(super) fn wait_start(&self, wait: Duration, packets: Option<usize>) -> bool {
        let mut s = self.0.state.lock().unwrap();
        s.wake_packets = packets;
        let (mut s, _) = self.0.ready.wait_timeout_while(s, wait, |s| {
            !s.stopped && !s.flush && packets.is_none_or(|n| s.queue.len() < n)
        }).unwrap();
        s.wake_packets = None;
        !s.stopped && !s.flush
    }
    pub(super) fn recv(&self) -> Result<Command, ()> {
        let mut s = self.0.state.lock().unwrap();
        loop {
            if s.stopped {
                return Err(());
            }
            if s.flush {
                s.flush = false;
                return Ok(Command::Flush);
            }
            if let Some(cmd) = s.queue.pop_front() {
                return Ok(cmd);
            }
            s = self.0.ready.wait(s).unwrap();
        }
    }
}

// Trim only a run of synthetic loss placeholders, never a decoded packet.
// Keep 3 placeholders for short gaps and at least 180 ms of *additional*
// queued media. Playout must already be running. Host output is 44.1 kHz.
pub(super) fn trim_loss(run:u32, started:bool, queued:u32, frames:u32) -> bool {
    started && run > 3 && u64::from(queued)*u64::from(frames) >= 7938
}
