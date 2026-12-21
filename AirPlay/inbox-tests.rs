#[cfg(test)]
mod inbox_tests {
    use super::*;
    #[test]
    fn flush_preempts_full_decode_backlog() {
        let (tx, rx) = inbox::channel(3);
        for ts in 0..5 {
            tx.send(Command::Silence { ts });
        }
        assert_eq!(rx.stats(), (3, 2, 5));
        tx.send(Command::Flush);
        tx.send(Command::Silence { ts: 99 });
        assert!(rx.interrupted());
        assert!(matches!(rx.recv(), Ok(Command::Flush)));
        assert!(!rx.interrupted());
        assert!(matches!(rx.recv(), Ok(Command::Silence { ts: 99 })));
        tx.send(Command::Stop);
        tx.send(Command::Silence { ts: 100 });
        assert!(rx.interrupted());
        assert!(rx.recv().is_err());
    }
    #[test]
    fn flush_interrupts_clock_wait() {
        let (tx, rx) = inbox::channel(2);
        let th = std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(10));
            tx.send(Command::Flush);
        });
        let t = std::time::Instant::now();
        assert!(!rx.wait_start(Duration::from_secs(2),None));
        assert!(t.elapsed() < Duration::from_secs(1));
        th.join().unwrap();
    }
}

#[cfg(test)]
mod latency_reset_tests {
    use super::*;
    #[test]
    fn new_epoch_after_flush_uses_its_own_first_packet() {
        let (tx,rx)=inbox::stream(8,352,43);
        assert_eq!(tx.lead(),43);
        assert!(rx.first_ns().is_none());
        tx.send(Command::Silence{ts:0});
        let first=rx.first_ns().unwrap();
        tx.send(Command::Silence{ts:352});
        assert_eq!(rx.first_ns(),Some(first));
        tx.network(true,false);
        tx.network(true,true);
        assert_eq!(rx.network(),(2,1));
        tx.send(Command::Flush);
        assert!(rx.first_ns().is_none());
        assert!(matches!(rx.recv(),Ok(Command::Flush)));
        std::thread::sleep(Duration::from_millis(2));
        tx.send(Command::Silence{ts:50});
        assert!(rx.first_ns().unwrap()>first);
    }
}

#[cfg(test)]
mod game_start_tests {
    use super::*;
    #[test]
    fn adaptive_wait_counts_ordered_packets_and_rearms_after_flush() {
        let mode=crate::latency::ADAPTIVE;
        let (tx,rx)=inbox::stream(48,352,crate::latency::lead(mode,44100,352));
        let prime=crate::latency::game_prebuffer(mode,44100,352).unwrap();
        let wake=crate::latency::wake_packets(mode,352,prime);
        assert_eq!(wake,Some(12));
        for ts in 0..11 { tx.send(Command::Frame { ts,packet:vec![1] }); }
        let t=std::time::Instant::now();
        assert!(rx.wait_start(Duration::from_millis(20),wake));
        assert!(t.elapsed()>=Duration::from_millis(15));
        tx.send(Command::Frame { ts:11,packet:vec![1] });
        let t=std::time::Instant::now();
        assert!(rx.wait_start(Duration::from_secs(2),wake));
        assert!(t.elapsed()<Duration::from_secs(1));
        assert_eq!(rx.stats(),(12,0,0));
        tx.send(Command::Flush);
        assert!(!rx.wait_start(Duration::from_secs(2),wake));
        assert!(matches!(rx.recv(),Ok(Command::Flush)));
        assert!(rx.first_ns().is_none());
        assert_eq!(rx.stats(),(0,0,0));
        tx.send(Command::Stop);
        assert!(!rx.wait_start(Duration::from_secs(2),wake));
    }
    #[test]
    fn startup_wakes_on_ordered_media_without_discarding() {
        let (tx,rx) = inbox::stream(48,352,18);
        let wake = crate::latency::wake_packets(crate::latency::GAME,352,10);
        let thread = std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(10));
            for ts in 0..21 { tx.send(Command::Frame {ts,packet: vec![1]}); }
            tx
        });
        let t=std::time::Instant::now();
        assert!(rx.wait_start(Duration::from_secs(2),wake));
        assert!(t.elapsed()<Duration::from_secs(1));
        assert_eq!(rx.stats(),(21,0,0));
        let tx=thread.join().unwrap();
        assert!(rx.wait_start(Duration::from_secs(2),wake));
        assert!(t.elapsed()<Duration::from_secs(1));
        for expected in 0..21 {
            assert!(matches!(rx.recv(), Ok(Command::Frame {ts,..}) if ts==expected));
        }
        tx.send(Command::Stop);
        assert!(!rx.wait_start(Duration::from_secs(2),wake));
    }
    #[test]
    fn game_start_wait_obeys_deadline_and_flush() {
        let (tx,rx)=inbox::stream(48,352,18);
        tx.send(Command::Silence{ts:0});
        let t=std::time::Instant::now();
        assert!(rx.wait_start(Duration::from_millis(20),Some(21)));
        assert!(t.elapsed()>=Duration::from_millis(15));
        let thread=std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(10));
            tx.send(Command::Flush);
        });
        assert!(!rx.wait_start(Duration::from_secs(2),Some(21)));
        assert!(rx.first_ns().is_none());
        assert!(matches!(rx.recv(),Ok(Command::Flush)));
        assert_eq!(rx.stats().0,0);
        thread.join().unwrap();
    }
}

#[cfg(test)]
mod game_repair_tests {
    use super::inbox;
    #[test]
    fn trim_only_long_synthetic_runs_with_surplus_after_start() {
        assert!(!inbox::trim_loss(49,false,70,352));
        assert!(!inbox::trim_loss(3,true,100,352));
        assert!(!inbox::trim_loss(4,true,22,352));
        assert!(inbox::trim_loss(4,true,23,352));
        let skipped = (1..=49).filter(|&i| inbox::trim_loss(i,true,49-i,352)).count();
        assert_eq!(skipped,23);
        let (tx,rx)=inbox::channel(2);
        tx.repairs(7,1);
        tx.repairs(1,0);
        assert_eq!(rx.repairs(),(8,1));
    }
}
