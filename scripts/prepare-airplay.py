"""Build a private, pinned iOS variant of the RAOP audio core. No Avahi/DBus."""
from pathlib import Path
import shutil, subprocess, sys

pin = "797837d69d7fe33cb7af6cd7460931599079eaf2"
source = Path(sys.argv[1] if len(sys.argv) > 1 else "RAOPSource").resolve()
if subprocess.check_output(["git","-C",str(source),"rev-parse","HEAD"],text=True).strip()!=pin:
    raise SystemExit("Wrong OpenAirPlay1 revision")
root = Path("build-airplay")
root.mkdir(exist_ok=True)
# Copy only the pinned dependency, not the dashboard or the ALSA frontend.
for part in ["src","tests"]:
    shutil.copytree(source/"openairplay1"/part, root/part, dirs_exist_ok=True)
shutil.copyfile(source/"openairplay1/Cargo.toml",root/"Cargo.toml")
shutil.copyfile("AirPlay/bridge.rs",root/"src/bridge.rs")
shutil.copyfile("AirPlay/Cargo.lock",root/"Cargo.lock")
(root/"NOTICE.txt").write_text((source/"LICENSE").read_text()+"\n"+(source/"NOTICE.md").read_text())
def edit(file,old,new,count=1):
    p=root/file; s=p.read_text()
    if s.count(old)!=count: raise SystemExit(f"{file} upstream mismatch: {old[:40]}")
    p.write_text(s.replace(old,new))
edit('Cargo.toml','zbus = { version = "5", default-features = false, features = ["tokio"] }','')
edit('Cargo.toml','[dependencies]','[lib]\ncrate-type = ["staticlib", "rlib"]\n\n[dependencies]')
edit('src/lib.rs','mod avahi;', 'mod avahi;\nmod bridge;')
# Publish the library's own TXT records through Bonjour, never through Avahi.
p=root/'src/avahi.rs'; a=p.read_text()
p.write_text(a[a.index("/// TXT records"):a.index("/// A live Avahi")]+"""
pub async fn publish(_: &crate::Config) -> std::io::Result<()> {
    Err(std::io::Error::other("Use the host Bonjour API"))
}
""")
# Limit control and every UDP channel to the host of the authenticated VNC socket.
edit('src/server.rs','    // Shared across connections','''    serve_peer(listener, context, observer, None).await
}

pub(crate) async fn serve_peer(
    listener: TcpListener, context: Arc<Context>, observer: Option<AudioObserver>,
    allowed: Option<std::net::IpAddr>,
) -> io::Result<()> {
    let slots = Arc::new(tokio::sync::Semaphore::new(4));
    // Shared across connections''')
edit('src/server.rs','        let context = context.clone();','''        if allowed.is_some_and(|ip| peer.ip()!=ip) { continue; }
        let Ok(permit) = slots.clone().try_acquire_owned() else { continue };
        let context = context.clone();''')
edit('src/server.rs','            debug!("[{peer}] connected");','''            let _permit = permit;
            debug!("[{peer}] connected");''')
edit('src/session.rs','        let params = match (sdp.rsaaeskey','''        if alac.sample_rate != 44100 || alac.raw[7]!=2 || alac.raw[3]!=16 ||
           !(1..=4096).contains(&alac.frames_per_packet) {
            return Response::new(415, "Unsupported Media Type");
        }
        let params = match (sdp.rsaaeskey''')
edit('src/session.rs','            control,\n            clock.clone(),','            control,\n            self.peer_ip,\n            clock.clone(),')
edit('src/session.rs','async fn control_receiver(\n    socket: Arc<UdpSocket>,','async fn control_receiver(\n    socket: Arc<UdpSocket>,\n    peer: IpAddr,')
edit('src/session.rs','while let Ok(n) = socket.recv(&mut buf).await {','while let Ok((n, src)) = socket.recv_from(&mut buf).await {\n        if src.ip()!=peer { continue; }')
edit('src/session.rs','result = socket.recv(&mut buf) => {','result = socket.recv_from(&mut buf) => {',2)
edit('src/session.rs','                    Ok(n) => n,','                    Ok((n,src)) if src.ip()==client_control.ip() => n,\n                    Ok(_) => continue,')
edit('src/session.rs','let Ok(n) = result else { return };','let Ok((n,src)) = result else { return };\n                    if src.ip()!=client_timing.ip() {continue;}')
edit('src/rtsp.rs','if reader.read_line(&mut line).await? == 0 {','if reader.take(16385).read_line(&mut line).await? == 0 {')
edit('src/rtsp.rs','    while line.ends_with','    if line.len()>16384 {return Err(bad_data("line too large".into()));}\n    while line.ends_with')
# FLUSH and teardown must preempt queued packets, including during an NTP wait.
shutil.copyfile("AirPlay/inbox.rs",root/"src/inbox.rs")
edit('src/player.rs','use std::sync::mpsc::{Receiver, Sender};',
     '#[path="inbox.rs"] mod inbox;\nuse inbox::{Receiver,Sender};')
edit('src/player.rs','Sender<Command>','Sender',2)
edit('src/player.rs','Receiver<Command>','Receiver',2)
edit('src/player.rs','let prebuffer_packets = prebuffer_packets(&config);',
     '''let prebuffer_packets = crate::latency::game_prebuffer(
            sink.start_mode(), config.sample_rate, config.frames_per_packet,
        ).unwrap_or_else(|| prebuffer_packets(&config));''')
edit('src/player.rs','std::sync::mpsc::channel();',
     'inbox::stream((config.sample_rate * 4 / config.frames_per_packet.max(1)).clamp(8,512) as usize, config.frames_per_packet, crate::latency::lead(sink.start_mode(),config.sample_rate,config.frames_per_packet));')
edit('src/player.rs','let _ = self.tx.send(Command::','self.tx.send(Command::',3)
edit('src/player.rs','let _ = tx.send(Command::Stop);','tx.send(Command::Stop);')
edit('src/player.rs','pcm: &[i16], sink: &mut dyn AudioSink)', 'pcm: &[i16], sink: &mut dyn AudioSink, rx: &Receiver)')
edit('src/player.rs',', sink.as_mut());',', sink.as_mut(), &rx);',2)
edit('src/player.rs','self.await_start_instant();','self.await_start_instant(rx, sink);')
edit('src/player.rs','        sink.write(&chunk);','        if !rx.interrupted() { sink.write(&chunk); }')
# One policy per VNC session. FLUSH re-arms both the media and clock limits.
shutil.copyfile('AirPlay/latency.rs',root/'src/latency.rs')
edit('src/lib.rs','mod player;', 'mod player;\nmod latency;')
edit('src/sink.rs','    fn write(&mut self, pcm: &[i16]);','''    fn write(&mut self, pcm: &[i16]);
    /// Start policy for this sink. Unspecified sinks follow the sender.
    fn start_mode(&self) -> u32 { 0 }
    /// Playback timing after a successful start or seek.
    fn start_report(&mut self, _note:&str) {}
    /// Number of resend replies and packets arriving behind playback.
    fn network_report(&mut self, _replies:u32, _late:u32) {}''')
player=(root/'src/player.rs').read_text()
start=player.index('    /// Hold the first chunk')
end=player.index('    fn reset(&mut self)', start)
edit('src/player.rs',player[start:end],Path('AirPlay/start.inc.rs').read_text())
edit('src/player.rs','impl PlayerSender {','''impl PlayerSender {
    pub(crate) fn max_lead(&self) -> usize { self.tx.lead() }
    pub(crate) fn network(&self, reply:bool, late:bool) { self.tx.network(reply,late); }''')
edit('src/clock.rs','pub struct ClockModel {','pub struct ClockModel {\n    pub(crate) sync_lead: Option<u32>,')
edit('src/clock.rs','            anchor: None,','            anchor: None,\n            sync_lead: None,')
edit('src/session.rs','''            clock
                .lock()
                .unwrap()
                .set_anchor(sync.remote_time_ns, sync.rtp_at_dac);''','''            let mut model = clock.lock().unwrap();
            model.sync_lead = Some(sync.rtp_current.wrapping_sub(sync.rtp_at_dac));
            model.set_anchor(sync.remote_time_ns, sync.rtp_at_dac);''')
edit('src/session.rs','    let mut jitter = JitterBuffer::default();','''    let lead = player.as_ref().map_or(crate::jitter::MAX_LEAD, PlayerSender::max_lead);
    let mut jitter = JitterBuffer::new(lead);''')
edit('src/jitter.rs','    fn slot(seq: u16) -> usize {','''    pub(crate) fn is_late(&self, seq:u16) -> bool {
        self.next_seq.is_some_and(|next| seq_diff(seq,next)<0)
    }
    fn slot(seq: u16) -> usize {''')
for marker,reply in [('datagram = inbox.resends.recv()', 'false'),('_ = service.tick()', 'true')]:
    old='''                jitter.insert(packet.sequence, frame);
                drain_deliveries(&mut jitter, &player, &observer, anchor, frames_per_packet);
            }
            '''+marker
    edit('src/session.rs',old,'''                if let Some(p) = &player { p.network('''+reply+''',jitter.is_late(packet.sequence)); }
'''+old)
# Distinguish loss concealment, inbox overflow and ALAC failures from device starvation.
edit('src/sink.rs','    fn flush(&mut self);','''    fn flush(&mut self);
    /// Receiver diagnostics for jitter loss, queue pressure and decode errors.
    fn diagnostics(&mut self, _queued_ms:u32, _dropped:u32, _lost:u32, _errors:u32) {}''')
edit('src/player.rs','    while let Ok(command)', '''    let mut errors=0u32;
    let mut calls=0u32;
    let report=|sink: &mut dyn AudioSink, errors| {
        let (queued,dropped,lost)=rx.stats();
        let ms=queued as u64 * config.frames_per_packet as u64 * 1000 / config.sample_rate as u64;
        sink.diagnostics(ms as u32,dropped,lost,errors);
        let (replies,late)=rx.network();
        sink.network_report(replies,late);
    };
    while let Ok(command)''')
edit('src/player.rs','        match command {','''        calls=calls.wrapping_add(1);
        if calls % 32 == 0 || matches!(command, Command::Flush) {report(sink.as_mut(),errors);}
        match command {''')
edit('src/player.rs','                    debug!("player: dropping undecodable', '''                    errors=errors.saturating_add(1);
                    debug!("player: dropping undecodable''')
edit('src/player.rs','    debug!("player: stopped, {decoded_packets} packets played");','    report(sink.as_mut(), errors);\n    debug!("player: stopped, {decoded_packets} packets played");')
with (root/'src/player.rs').open('a') as out:
    out.write("\n"+Path('AirPlay/inbox-tests.rs').read_text())

# game150 owns a per-hole repair clock. Leave the upstream lead-based
# pop_ready path intact for sync, fast450, game250 and observer-only flows.
shutil.copyfile("AirPlay/repair.rs",root/"src/repair.rs")
edit('src/lib.rs','mod latency;', 'mod latency;\nmod repair;')
edit('src/jitter.rs','    pub fn pop_ready(&mut self) -> Vec<Delivery> {','''    pub fn pop_ready(&mut self) -> Vec<Delivery> {
        self.pop_when(|highest,next,lead| seq_diff(highest,next) >= lead as i32)
    }

    pub(crate) fn pop_when(&mut self, skip: impl Fn(u16,u16,usize) -> bool) -> Vec<Delivery> {''')
edit('src/jitter.rs','} else if seq_diff(highest, next) >= self.max_lead as i32 {',
     '} else if skip(highest, next, self.max_lead) {')
edit('src/player.rs','pub struct PlayerSender {','pub struct PlayerSender {\n    pub(crate) repair: bool,')
edit('src/player.rs','pub struct Player {','pub struct Player {\n    repair: bool,')
edit('src/player.rs','        let thread_stop = stop.clone();',
     '        let repair = sink.start_mode() == crate::latency::ADAPTIVE;\n        let thread_stop = stop.clone();')
edit('src/player.rs','        Player {\n            tx:', '        Player {\n            repair,\n            tx:')
edit('src/player.rs','        PlayerSender {\n            tx:', '        PlayerSender {\n            repair: self.repair,\n            tx:')
edit('src/player.rs','impl PlayerSender {','''impl PlayerSender {
    pub(crate) fn repairs(&self, filled:u32, retries:u32) { self.tx.repairs(filled, retries); }''')
edit('src/session.rs','    let mut resend = ResendTracker::default();','''    let mut resend = ResendTracker::default();
    let mut repair = player.as_ref().is_some_and(|p| p.repair).then(crate::repair::Repair::default);''')
edit('src/session.rs','    let mut service = tokio::time::interval(SERVICE_INTERVAL);',
     '''    let interval = if repair.is_some() { Duration::from_millis(10) } else { SERVICE_INTERVAL };
    let mut service = tokio::time::interval(interval);''')
drain='                drain_deliveries(&mut jitter, &player, &observer, anchor, frames_per_packet);'
edit('src/session.rs',drain,'',3)
edit('src/session.rs','                request_resends(&jitter, &mut resend, &control, client_control).await;',
     '''                if repair.is_none() {
                    drain_deliveries(jitter.pop_ready(), &player, &observer, anchor, frames_per_packet);
                    request_resends(&jitter, &mut resend, &control, client_control).await;
                    continue;
                }''')
edit('src/session.rs','                resend.clear();','''                resend.clear();
                if let Some(window) = &mut repair { window.clear(); }''')
edit('src/session.rs','''                    player.flush();
                }
            }
        }
    }
}''','''                    player.flush();
                }
                continue;
            }
        }
        if let Some(window) = &mut repair {
            let batch = window.poll(&mut jitter,Instant::now());
            if let Some(p) = &player { p.repairs(batch.filled,batch.retries); }
            drain_deliveries(batch.deliveries, &player, &observer, anchor, frames_per_packet);
            for (first,count) in batch.requests {
                let req = rtp::resend_request(first,count);
                if let Err(e) = control.send_to(&req,client_control).await {
                    debug!("audio: resend request for seq={first} failed: {e}");
                }
            }
        } else {
            drain_deliveries(jitter.pop_ready(), &player, &observer, anchor, frames_per_packet);
        }
    }
}''')
edit('src/session.rs','fn drain_deliveries(\n    jitter: &mut JitterBuffer,',
     'fn drain_deliveries(\n    deliveries: Vec<Delivery>,')
edit('src/session.rs','    for delivery in jitter.pop_ready() {','    for delivery in deliveries {')
edit('src/sink.rs','    fn network_report(&mut self, _replies:u32, _late:u32) {}','''    fn network_report(&mut self, _replies:u32, _late:u32) {}
    fn repair_report(&mut self, _filled:u32, _retries:u32, _trimmed:u32) {}''')
edit('src/player.rs','    let report=|sink: &mut dyn AudioSink, errors| {','''    let adaptive = sink.start_mode() == crate::latency::ADAPTIVE;
    let mut loss_run=0u32;
    let mut trimmed=0u32;
    let report=|sink: &mut dyn AudioSink, errors, trimmed| {''')
edit('src/player.rs','        sink.network_report(replies,late);','''        if adaptive {
            let (filled,retries)=rx.repairs();
            sink.repair_report(filled,retries,trimmed);
        }
        sink.network_report(replies,late);''')
edit('src/player.rs','report(sink.as_mut(),errors);','report(sink.as_mut(),errors,trimmed);')
edit('src/player.rs','report(sink.as_mut(), errors);','report(sink.as_mut(),errors,trimmed);')
edit('src/player.rs','                let pcm = match decoder.decode(&packet) {','''                loss_run=0;
                let pcm = match decoder.decode(&packet) {''')
edit('src/player.rs','                playout.feed(ts, &silence_frame, sink.as_mut(), &rx);','''                loss_run=loss_run.saturating_add(1);
                if adaptive && inbox::trim_loss(loss_run,playout.started,rx.stats().0,rx.frames()) {
                    trimmed=trimmed.saturating_add(rx.frames());
                } else {
                    playout.feed(ts, &silence_frame, sink.as_mut(), &rx);
                }''')
edit('src/player.rs','                playout.reset();','                loss_run=0;\n                playout.reset();')
