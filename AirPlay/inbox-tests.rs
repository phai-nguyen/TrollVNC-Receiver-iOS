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
        assert!(!rx.wait_start(Duration::from_secs(2)));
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
