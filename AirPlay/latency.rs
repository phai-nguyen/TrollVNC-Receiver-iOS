// SPDX-License-Identifier: MIT
//! Per-stream RAOP start policy. All times here use the local monotonic clock.
use crate::jitter::MAX_LEAD;
const MS: u64 = 1_000_000;
// FFI mode numbers are shared with TV134AudioMode.
pub(crate) const FAST: u32 = 1;
pub(crate) const GAME: u32 = 2;
pub(crate) const ADAPTIVE: u32 = 3;
const ADAPTIVE_MS: u64 = 150;
const SAFETY_MS: u64 = 100;
const GAME_MS: u64 = 250;
const FAST_MS: u64 = 450;

pub(crate) fn name(mode: u32) -> &'static str {
    match mode { ADAPTIVE => "game150", GAME => "game250", FAST => "fast450", _ => "sync" }
}

fn target(mode: u32) -> Option<u64> {
    match mode {
        ADAPTIVE => Some(ADAPTIVE_MS),
        GAME => Some(GAME_MS),
        FAST => Some(FAST_MS),
        _ => None,
    }
}

fn packets(ms: u64, rate: u32, frames: u32) -> usize {
    (ms * u64::from(rate) / (1000 * u64::from(frames.max(1)))).max(1) as usize
}

pub(crate) fn game_prebuffer(mode: u32, rate: u32, frames: u32) -> Option<usize> {
    match mode {
        ADAPTIVE => Some(packets(60, rate, frames)),
        GAME => Some(packets(80, rate, frames)),
        _ => None,
    }
}

// The bridge only accepts 44.1 kHz. Count decoded startup packets too so
// moving PCM out of the inbox cannot create another full wait budget.
pub(crate) fn wake_packets(mode: u32, frames: u32, primed: usize) -> Option<usize> {
    let count = match mode {
        // 19 packets of 352 frames cover 150 ms. The separate wall-clock
        // deadline still wins if the last packet arrives late.
        ADAPTIVE => (ADAPTIVE_MS * 44100).div_ceil(1000 * u64::from(frames.max(1))) as usize,
        GAME => packets(GAME_MS, 44100, frames),
        _ => return None,
    };
    Some(count.saturating_sub(primed))
}

pub(crate) fn lead(mode: u32, rate: u32, frames: u32) -> usize {
    if mode == ADAPTIVE { return packets(80, rate, frames).min(MAX_LEAD); }
    match target(mode) {
        Some(ms) => packets(ms - SAFETY_MS, rate, frames).min(MAX_LEAD),
        None => MAX_LEAD,
    }
}

pub(crate) fn wait_ns(mode: u32, first: u64, now: u64, sender: Option<u64>) -> u64 {
    if let Some(ms) = target(mode) {
        return (ms * MS).saturating_sub(now.saturating_sub(first));
    }
    sender.unwrap_or(now).saturating_sub(now).min(2000 * MS)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn adaptive_counts_primed_media_once_and_limits_wall_time() {
        assert_eq!(name(ADAPTIVE), "game150");
        assert_eq!(game_prebuffer(ADAPTIVE,44100,352),Some(7));
        assert_eq!(wake_packets(ADAPTIVE,352,7),Some(12));
        assert_eq!(wake_packets(ADAPTIVE,352,25),Some(0));
        assert_eq!(lead(ADAPTIVE,44100,352),10);
        assert_eq!(wait_ns(ADAPTIVE,100*MS,156*MS,None),94*MS);
        assert_eq!(wait_ns(ADAPTIVE,100*MS,156*MS,Some(1800*MS)),94*MS);
        assert_eq!(wait_ns(ADAPTIVE,100*MS,250*MS,None),0);
        assert_eq!(wait_ns(ADAPTIVE,100*MS,800*MS,None),0);
        assert_eq!(game_prebuffer(FAST,44100,352),None);
        assert_eq!(game_prebuffer(0,44100,352),None);
        for f in 1..=4096 {
            let lead = lead(ADAPTIVE,44100,f);
            assert!((1..=128).contains(&lead));
            let prime = game_prebuffer(ADAPTIVE,44100,f).unwrap();
            let total = prime + wake_packets(ADAPTIVE,f,prime).unwrap();
            assert!(prime >= 1 && (total-1)* (f as usize) < 6615);
            assert!(total * f as usize >= 6615);
        }
    }
    #[test]
    fn adaptive_gap_waits_for_resend_and_unblocks_across_wrap() {
        use crate::jitter::{Delivery,JitterBuffer};
        let mut j=JitterBuffer::new(lead(ADAPTIVE,44100,352));
        j.reset(Some(65535));
        for i in 0..9 { j.insert(i,vec![1]); }
        assert!(j.pop_ready().is_empty());
        j.insert(65535,vec![2]);
        let recovered=j.pop_ready();
        assert_eq!(recovered.len(),10);
        assert!(recovered.iter().all(|p| matches!(p,Delivery::Packet{..})));
        for i in 10..=19 { j.insert(i,vec![1]); }
        let ready=j.pop_ready();
        assert_eq!(ready[0],Delivery::Lost{seq:9});
        assert_eq!(ready.len(),11);
    }
    #[test]
    fn game_budgets_include_both_queues_and_allow_missing_clock() {
        let first = 1000*MS;
        assert_eq!(game_prebuffer(GAME,44100,352),Some(10));
        assert_eq!(wake_packets(GAME,352,10),Some(21));
        assert_eq!(wake_packets(FAST,352,25),None);
        assert_eq!(wake_packets(0,352,25),None);
        assert_eq!(wait_ns(GAME,first,first+80*MS,None),170*MS);
        assert_eq!(wait_ns(GAME,first,first+80*MS,Some(first+2000*MS)),170*MS);
        assert_eq!(wait_ns(GAME,first,first+260*MS,None),0);
        assert_eq!(lead(GAME,44100,352),18);
        assert_eq!(lead(GAME,44100,4096),1);
        assert_eq!(wake_packets(GAME,4096,1),Some(1));
        assert_eq!(name(99),"sync");
        for f in 1..=4096 {
            let k = lead(GAME,44100,f);
            assert!((1..=128).contains(&k));
            assert!(k * f as usize * 1000 <= 150*44100);
            let prime = game_prebuffer(GAME,44100,f).unwrap();
            let total = prime + wake_packets(GAME,f,prime).unwrap();
            assert!(total * f as usize <= 11025);
            assert!((total+1) * f as usize > 11025);
        }
    }
    #[test]
    fn game_gap_recovers_or_conceals_at_18_packets() {
        use crate::jitter::{Delivery, JitterBuffer};
        let mut j=JitterBuffer::new(lead(GAME,44100,352));
        j.reset(Some(100));
        for i in 101..118 { j.insert(i,vec![1]); }
        assert!(j.pop_ready().is_empty());
        j.insert(100,vec![2]);
        let ready=j.pop_ready();
        assert_eq!(ready.len(),18);
        assert!(ready.iter().all(|p| matches!(p,Delivery::Packet{..})));
        for i in 119..=136 { j.insert(i,vec![1]); }
        let ready=j.pop_ready();
        assert_eq!(ready[0],Delivery::Lost{seq:118});
        assert_eq!(ready.len(),19);
    }
    #[test]
    fn sync_keeps_the_original_clock_and_fallback() {
        assert_eq!(lead(0, 44100, 352), 128);
        assert_eq!(wait_ns(0, 0, 200*MS, None), 0);
        assert_eq!(wait_ns(0, 0, 200*MS, Some(10*MS)), 0);
        assert_eq!(wait_ns(0, 0, 200*MS, Some(1900*MS)), 1700*MS);
        assert_eq!(wait_ns(0, 0, 200*MS, Some(9000*MS)), 2000*MS);
    }
    #[test]
    fn fast_deadline_includes_prebuffer_and_respects_packet_duration() {
        let first = 17000*MS;
        assert_eq!(wait_ns(FAST, first, first+200*MS, Some(first+1900*MS)), 250*MS);
        assert_eq!(wait_ns(FAST, first, first+200*MS, None), 250*MS);
        assert_eq!(wait_ns(FAST, first, first+500*MS, None), 0);
        assert_eq!(lead(FAST,44100,352),43);
        assert_eq!(lead(FAST,44100,4096),3);
        for f in 1..=4096 {
            let k=lead(FAST,44100,f);
            assert!((1..=128).contains(&k));
            assert!(k * f as usize * 1000 <= 350*44100);
        }
    }
    #[test]
    fn fast_gap_can_recover_or_conceal_across_sequence_wrap() {
        use crate::jitter::{Delivery, JitterBuffer};
        let mut j=JitterBuffer::new(lead(FAST,44100,352));
        j.reset(Some(65535));
        for i in 0..37 { j.insert(i, vec![1]); }
        assert!(j.pop_ready().is_empty());
        j.insert(65535, vec![2]);
        let ready=j.pop_ready();
        assert_eq!(ready.len(),38);
        assert!(ready.iter().all(|p|matches!(p, Delivery::Packet{..})));
        for i in 38..80 { j.insert(i, vec![1]); }
        assert!(j.pop_ready().is_empty());
        j.insert(80, vec![1]);
        let ready=j.pop_ready();
        assert_eq!(ready[0],Delivery::Lost{seq:37});
        assert_eq!(ready.len(),44);
    }
}
