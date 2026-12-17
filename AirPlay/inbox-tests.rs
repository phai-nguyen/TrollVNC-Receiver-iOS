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
