    // Default follows the sender. The experimental mode sets one deadline
    // per stream/FLUSH, measured from enqueue of the first ordered packet.
    fn await_start_instant(&self, rx: &Receiver, sink: &mut dyn AudioSink) {
        let Some(ts) = self.first_ts else { return };
        let (target, rtp_lead) = {
            let model = self.clock.lock().unwrap();
            (model.play_time(ts), model.sync_lead)
        };
        let Some(first) = rx.first_ns() else { return };
        let now = clock::now_ns();
        let fast = sink.fast_start();
        let wait = crate::latency::wait_ns(fast, first, now, target);
        if wait > 0 && !rx.wait_start(Duration::from_nanos(wait)) { return; }
        if rx.interrupted() { return; }
        let end = clock::now_ns();
        let ms = |ns: u64| ns as f64 / 1_000_000.0;
        sink.start_report(&format!(
            "mode={} framesPerPacket={} maxLead={} clockReady={} rtpLeadFrames={} prebufferMs={:.1} senderWaitMs={:.1} requestMs={:.1} waitedMs={:.1} releaseMs={:.1}",
            if fast {"fast450"} else {"sync"}, rx.frames(), rx.lead(), target.is_some() as u8,
            rtp_lead.map(i64::from).unwrap_or(-1), ms(now.saturating_sub(first)),
            target.map_or(-1., |t| ms(t.saturating_sub(now))), ms(wait),
            ms(end.saturating_sub(now)), ms(end.saturating_sub(first))
        ));
    }
