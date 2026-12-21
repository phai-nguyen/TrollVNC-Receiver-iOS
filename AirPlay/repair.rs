// SPDX-License-Identifier: MIT
//! Short RTP repair window for game150. The network task owns all state.
//! Only missing packets wait. Normal ordered traffic passes through immediately.
use crate::jitter::{seq_diff, Delivery, JitterBuffer};
use std::collections::HashMap;
use std::time::{Duration, Instant};

const RETRY: Duration = Duration::from_millis(24);
const MIN_WAIT: Duration = Duration::from_millis(40);
const DEADLINE: Duration = Duration::from_millis(64);
const MAX_AHEAD: i32 = 64;
const RANGE: u16 = 16;
const MAX_REQUESTS: usize = 4;

#[derive(Default)]
pub(crate) struct Repair {
    gaps: HashMap<u16, (Instant, u8)>,
}

#[derive(Default)]
pub(crate) struct Batch {
    pub deliveries: Vec<Delivery>,
    pub requests: Vec<(u16,u16)>,
    pub filled: u32,
    pub retries: u32,
}

impl Repair {
    pub fn clear(&mut self) { self.gaps.clear(); }

    pub fn poll(&mut self, jitter: &mut JitterBuffer, now: Instant) -> Batch {
        // Do not immediately conceal an entire burst just because the first
        // packet after it is already more than max_lead packets ahead.
        let deliveries = jitter.pop_when(|highest, next, lead| {
            let ahead = seq_diff(highest, next);
            if ahead > MAX_AHEAD { return true; }
            self.gaps.get(&next).is_some_and(|&(start,_)| {
                let elapsed = now.saturating_duration_since(start);
                elapsed >= DEADLINE || (elapsed >= MIN_WAIT && ahead >= lead as i32)
            })
        });
        let mut batch = Batch { deliveries, ..Batch::default() };
        for item in &batch.deliveries {
            match item {
                Delivery::Packet { seq, .. } => {
                    if self.gaps.remove(seq).is_some() { batch.filled += 1; }
                }
                Delivery::Lost { seq } => { self.gaps.remove(seq); }
            }
        }
        // A deadline is attached to each hole, not to each attempt. Even
        // when a datagram could not be sent, the queue cannot wait forever.
        for seq in jitter.missing() {
            let (start, attempts) = self.gaps.entry(seq).or_insert((now,0));
            let age = now.saturating_duration_since(*start);
            if age >= DEADLINE || *attempts >= 2 || (*attempts == 1 && age < RETRY) {
                continue;
            }
            // Never straddle a 16-bit sequence wrap in a resend datagram.
            if let Some((_, count)) = batch.requests.last_mut().filter(|(first, count)| {
                *count < RANGE && first.checked_add(*count) == Some(seq)
            }) {
                *count += 1;
            } else if batch.requests.len() < MAX_REQUESTS {
                batch.requests.push((seq,1));
            } else {
                continue;
            }
            if *attempts != 0 { batch.retries += 1; }
            *attempts += 1;
        }
        batch
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use Delivery::*;
    fn at(start: Instant, ms: u64) -> Instant { start + Duration::from_millis(ms) }

    #[test]
    fn burst_49_gets_a_chance_before_concealment() {
        let mut j = JitterBuffer::new(10);
        let mut r = Repair::default();
        let t = Instant::now();
        j.insert(100, vec![1]);
        assert_eq!(r.poll(&mut j,t).deliveries.len(),1);
        j.insert(150,vec![2]);
        let b = r.poll(&mut j,t);
        assert!(b.deliveries.is_empty());
        assert_eq!(b.requests,vec![(101,16),(117,16),(133,16),(149,1)]);
        assert!(r.poll(&mut j,at(t,23)).requests.is_empty());
        for seq in (102..150).rev() {
            j.insert(seq,vec![3]);
            assert!(r.poll(&mut j,at(t,23)).deliveries.is_empty());
        }
        let b = r.poll(&mut j,at(t,24));
        assert_eq!(b.requests,vec![(101,1)]);
        assert_eq!(b.retries,1);
        assert!(r.poll(&mut j,at(t,39)).requests.is_empty());
        j.insert(101,vec![4]);
        let b = r.poll(&mut j,at(t,39));
        assert_eq!(b.filled,49);
        assert_eq!(b.deliveries.len(),50);
        for (i,d) in b.deliveries.iter().enumerate() {
            assert!(matches!(d,Packet{seq,..} if *seq==101+i as u16));
        }
        assert!(r.gaps.is_empty());
    }

    #[test]
    fn deadline_without_more_input_and_late_duplicate() {
        let mut j = JitterBuffer::new(10);
        j.reset(Some(20));
        let mut r = Repair::default();
        let t = Instant::now();
        j.insert(21,vec![7]);
        assert_eq!(r.poll(&mut j,t).requests,vec![(20,1)]);
        assert_eq!(r.poll(&mut j,at(t,30)).retries,1);
        assert!(r.poll(&mut j,at(t,63)).deliveries.is_empty());
        assert_eq!(r.poll(&mut j,at(t,64)).deliveries,
                   vec![Lost{seq:20},Packet{seq:21,frame:vec![7]}]);
        assert!(j.is_late(20));
        j.insert(20,vec![8]);
        assert!(r.poll(&mut j,at(t,65)).deliveries.is_empty());
        assert!(r.gaps.is_empty());
    }

    #[test]
    fn wrap_flush_and_bounded_burst() {
        let t = Instant::now();
        let mut j = JitterBuffer::new(10);
        let mut r = Repair::default();
        j.reset(Some(65534));
        j.insert(2,vec![2]);
        assert_eq!(r.poll(&mut j,t).requests,vec![(65534,2),(0,2)]);
        j.reset(Some(65534)); r.clear();
        j.insert(65535,vec![2]);
        assert_eq!(r.poll(&mut j,at(t,90)).requests,vec![(65534,1)]);
        j.insert(65534,vec![3]);
        assert_eq!(r.poll(&mut j,at(t,91)).filled,1);
        j.insert(90,vec![2]);
        let b = r.poll(&mut j,at(t,92));
        assert_eq!(b.deliveries.len(),26);
        assert_eq!(b.requests.len(),4);
        assert_eq!(r.gaps.len(),64);
        assert!(r.poll(&mut j,at(t,131)).deliveries.is_empty());
        assert_eq!(r.poll(&mut j,at(t,132)).deliveries.len(),55);
        assert_eq!(r.poll(&mut j,at(t,156)).deliveries.len(),10);
        assert!(r.gaps.is_empty());
    }
}
