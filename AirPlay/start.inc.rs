    // Recompute after each FLUSH. In game mode release at the earlier
    // of the first-packet deadline and a full ordered media budget.
    fn await_start_instant(&self, rx: &Receiver, sink: &mut dyn AudioSink) {
        let Some(ts) = self.first_ts else { return };
        let (target, rtp_lead) = {
            let model = self.clock.lock().unwrap();
            (model.play_time(ts), model.sync_lead)
        };
        let Some(first) = rx.first_ns() else { return };
        let now = clock::now_ns();
        let mode = sink.start_mode();
        let primed = self.prebuffer.threshold_packets;
        let wake = crate::latency::wake_packets(mode, rx.frames(), primed);
        let wait = crate::latency::wait_ns(mode, first, now, target);
        if wait > 0 && !rx.wait_start(Duration::from_nanos(wait), wake) { return; }
        if rx.interrupted() { return; }
        let end = clock::now_ns();
        let (queued, _, _) = rx.stats();
        let filled = wake.is_some_and(|n| queued as usize >= n);
        let buffered_ms = (primed + queued as usize) as f64 * rx.frames() as f64 / 44.1;
        let ms = |ns: u64| ns as f64 / 1_000_000.0;
        sink.start_report(&format!(
            "mode={} framesPerPacket={} maxLead={} clockReady={} rtpLeadFrames={} prebufferMs={:.1} senderWaitMs={:.1} requestMs={:.1} waitedMs={:.1} releaseMs={:.1} primedPackets={} queuedPackets={} mediaReady={} releaseBufferedMs={:.1}",
            crate::latency::name(mode), rx.frames(), rx.lead(), target.is_some() as u8,
            rtp_lead.map(i64::from).unwrap_or(-1), ms(now.saturating_sub(first)),
            target.map_or(-1., |t| ms(t.saturating_sub(now))), ms(wait),
            ms(end.saturating_sub(now)), ms(end.saturating_sub(first)),
            primed, queued, filled as u8, buffered_ms
        ));
    }
