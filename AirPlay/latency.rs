// SPDX-License-Identifier: MIT
//! Per-stream RAOP start policy. All times here use the local monotonic clock.
use crate::jitter::MAX_LEAD;
const MS: u64 = 1_000_000;
pub(crate) const TARGET_MS: u64 = 450;
const SAFETY_MS: u64 = 100;

// Express the remaining wait budget in complete negotiated ALAC packets.
// Never increase the original skip threshold, even for tiny packets.
pub(crate) fn lead(fast: bool, rate: u32, frames: u32) -> usize {
    if !fast { return MAX_LEAD; }
    let packets = (TARGET_MS - SAFETY_MS) * u64::from(rate)
        / (1000 * u64::from(frames.max(1)));
    (packets as usize).clamp(1, MAX_LEAD)
}

pub(crate) fn wait_ns(fast: bool, first: u64, now: u64, sender: Option<u64>) -> u64 {
    if fast {
        // Count time spent decoding and prebuffering toward the target.
        return (TARGET_MS * MS).saturating_sub(now.saturating_sub(first));
    }
    sender.unwrap_or(now).saturating_sub(now).min(2000 * MS)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn sync_keeps_the_original_clock_and_fallback() {
        assert_eq!(lead(false, 44100, 352), 128);
        assert_eq!(wait_ns(false, 0, 200*MS, None), 0);
        assert_eq!(wait_ns(false, 0, 200*MS, Some(10*MS)), 0);
        assert_eq!(wait_ns(false, 0, 200*MS, Some(1900*MS)), 1700*MS);
        assert_eq!(wait_ns(false, 0, 200*MS, Some(9000*MS)), 2000*MS);
    }
    #[test]
    fn fast_deadline_includes_prebuffer_and_respects_packet_duration() {
        let first = 17000*MS;
        assert_eq!(wait_ns(true, first, first+200*MS, Some(first+1900*MS)), 250*MS);
        assert_eq!(wait_ns(true, first, first+200*MS, None), 250*MS);
        assert_eq!(wait_ns(true, first, first+500*MS, None), 0);
        assert_eq!(lead(true,44100,352),43);
        assert_eq!(lead(true,44100,4096),3);
        for f in 1..=4096 {
            let k=lead(true,44100,f);
            assert!((1..=128).contains(&k));
            assert!(k * f as usize * 1000 <= 350*44100);
        }
    }
    #[test]
    fn fast_gap_can_recover_or_conceal_across_sequence_wrap() {
        use crate::jitter::{Delivery, JitterBuffer};
        let mut j=JitterBuffer::new(lead(true,44100,352));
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
