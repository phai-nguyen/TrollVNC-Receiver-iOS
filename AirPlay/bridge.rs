// SPDX-License-Identifier: MIT
// One synchronous lifetime per VNC connection. The host keeps ctx alive
// until the runtime and all its player threads have been dropped.
use crate::{server, AudioSink, Config, Event};
use std::{net::Ipv4Addr, sync::Arc, time::Duration};
use tokio::{net::TcpListener, sync::mpsc};

type Callback = extern "C" fn(usize, u32, u32, u32, *const u8, usize) -> i32;

#[derive(Clone, Copy)]
struct Host {
    mode: u32,
    ctx: usize,
    notify: Callback,
}
impl Host {
    fn signal(&self, kind: u32, a: u32, b: u32) -> bool {
        (self.notify)(self.ctx, kind, a, b, std::ptr::null(), 0) != 0
    }
}
impl AudioSink for Host {
    fn start_mode(&self) -> u32 { self.mode }
    fn start_report(&mut self, message: &str) {
        (self.notify)(self.ctx, 9, 0, 0, message.as_ptr(), message.len());
    }
    fn network_report(&mut self, replies: u32, late: u32) {
        self.signal(10, replies, late);
    }
    fn repair_report(&mut self, filled:u32, retries:u32, trimmed:u32) {
        self.signal(11,filled,retries);
        self.signal(12,trimmed,0);
    }
    fn write(&mut self, pcm: &[i16]) {
        // Split the initial prebuffer into bounded writes. Only this dedicated
        // player thread waits for hardware. RTSP and RFB never wait on PCM.
        for block in pcm.chunks(2 * 882) {
            if (self.notify)(
                self.ctx,
                4,
                0,
                0,
                block.as_ptr().cast(),
                std::mem::size_of_val(block),
            ) == 0
            {
                break;
            }
        }
    }
    fn diagnostics(&mut self, queued_ms: u32, dropped: u32, lost: u32, errors: u32) {
        self.signal(7, queued_ms, dropped);
        self.signal(8, lost, errors);
    }
    fn flush(&mut self) {
        self.signal(5, 0, 0);
    }
}
async fn run(host: Host, local: Ipv4Addr, peer: Ipv4Addr, id: u64) -> std::io::Result<()> {
    let listener = TcpListener::bind((local, 0)).await?;
    let port = listener.local_addr()?.port();
    let mut mac = [0u8; 6];
    mac.copy_from_slice(&id.to_be_bytes()[2..]);
    let config = Config {
        name: "TrollVNC A14".into(),
        mac,
        port,
        password: None,
    };
    let mut txt = crate::txt_records(None);
    // Only advertise what this integration actually consumes.
    txt.retain(|s| !s.starts_with("md=") && !s.starts_with("cn="));
    txt.push("cn=1".into());
    txt.insert(0, config.service_name());
    let msg = txt.join("\n");
    if (host.notify)(host.ctx, 1, port.into(), 0, msg.as_ptr(), msg.len()) == 0 {
        return Ok(());
    }
    let (events, mut rx) = mpsc::unbounded_channel();
    let context = Arc::new(server::Context {
        config,
        events,
        sink_factory: Arc::new(move |_, _| Box::new(host)),
    });
    let service = server::serve_peer(listener, context, None, Some(peer.into()));
    tokio::pin!(service);
    let mut poll = tokio::time::interval(Duration::from_millis(100));
    loop {
        tokio::select! {
            _ = poll.tick() => if !host.signal(0,0,0) {return Ok(())},
            done = &mut service => return done,
            event = rx.recv() => match event {
                Some(Event::SessionStarted {rate,channels,..}) => { host.signal(2,rate,channels.into()); }
                Some(Event::Volume {db}) => {
                    let gain = if !db.is_finite() || db<=-100. {0.} else {10f32.powf(db.min(0.)/20.)};
                    host.signal(3,(gain*65535.).round() as u32,0);
                }
                Some(Event::SessionEnded) => { host.signal(6,0,0); }
                Some(_) => (),
                None => return Ok(()),
            }
        }
    }
}

#[no_mangle]
pub extern "C" fn tv129_run(ctx: usize, local: u32, peer: u32, id: u64, mode: u32, notify: Callback) -> i32 {
    let host = Host { ctx, notify, mode };
    std::panic::catch_unwind(|| {
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()?;
        rt.block_on(run(host, local.into(), peer.into(), id))
    })
    .map_or(-1, |r| {
        r.err().map_or(0, |e| e.raw_os_error().unwrap_or(-2))
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{Read, Write};
    use std::net::{TcpStream, UdpSocket};
    use std::sync::atomic::{AtomicBool, AtomicU16, Ordering::*};
    static POLICY: AtomicU16 = AtomicU16::new(0);
    static PORT: AtomicU16 = AtomicU16::new(0);
    static STOP: AtomicBool = AtomicBool::new(false);
    static SOUND: AtomicBool = AtomicBool::new(false);
    static FLUSH: AtomicBool = AtomicBool::new(false);
    static READY: AtomicBool = AtomicBool::new(false);
    static ENDED: AtomicBool = AtomicBool::new(false);
    extern "C" fn recv(_: usize, kind: u32, a: u32, b: u32, p: *const u8, n: usize) -> i32 {
        match kind {
            1 => {
                let txt = unsafe { std::slice::from_raw_parts(p, n) };
                if txt.starts_with(b"020000000099@TrollVNC A14\n") {
                    PORT.store(a as u16, SeqCst);
                }
            }
            2 => READY.store(a == 44100 && b == 2, SeqCst),
            4 => {
                let pcm = unsafe { std::slice::from_raw_parts(p, n) };
                if n <= 3528 && pcm.iter().any(|&s| s != 0) {
                    SOUND.store(true, SeqCst);
                }
            }
            5 => FLUSH.store(true, SeqCst),
            6 => ENDED.store(true, SeqCst),
            9 => {
                let note=unsafe { std::slice::from_raw_parts(p,n) };
                let note=String::from_utf8_lossy(note);
                let policy=if note.starts_with("mode=fast450 framesPerPacket=4096 maxLead=3 ") {2}
                    else if note.starts_with("mode=game250 framesPerPacket=4096 maxLead=1 ") {3}
                    else if note.starts_with("mode=game150 framesPerPacket=4096 maxLead=1 ") {4}
                    else if note.starts_with("mode=sync framesPerPacket=4096 maxLead=128 ") {1}
                    else {0};
                POLICY.store(policy,SeqCst);
            }
            _ => {}
        }
        (!STOP.load(SeqCst)) as i32
    }
    fn wait(f: impl Fn() -> bool) {
        for _ in 0..300 {
            if f() {
                return;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        panic!("audio event timeout")
    }
    fn request(t: &mut TcpStream, request: &str) -> String {
        t.write_all(request.as_bytes()).unwrap();
        let mut resp = vec![];
        while !resp.ends_with(b"\r\n\r\n") {
            let mut c = [0];
            t.read_exact(&mut c).unwrap();
            resp.push(c[0]);
        }
        let r = String::from_utf8(resp).unwrap();
        assert!(r.starts_with("RTSP/1.0 200"), "{r}");
        r
    }
    #[test]
    fn rejects_different_peer() {
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        rt.block_on(async {
            use tokio::io::AsyncReadExt;
            let sock = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).await.unwrap();
            let addr = sock.local_addr().unwrap();
            let (events, _rx) = mpsc::unbounded_channel();
            let context = Arc::new(server::Context {
                config: Config {
                    name: "test".into(),
                    port: addr.port(),
                    mac: [2; 6],
                    password: None,
                },
                events,
                sink_factory: Arc::new(|_, _| panic!("wrong sender")),
            });
            let service = tokio::spawn(server::serve_peer(
                sock,
                context,
                None,
                Some(Ipv4Addr::new(127, 0, 0, 2).into()),
            ));
            let mut c = tokio::net::TcpStream::connect(addr).await.unwrap();
            let result = tokio::time::timeout(Duration::from_secs(2), c.read_u8())
                .await
                .unwrap();
            assert!(result.is_err());
            service.abort();
        });
    }

    #[test]
    fn vnc_bridge_pcm_flush_teardown() {
        // Exercise all four per-connection policies without concurrent use of the test callback.
        for mode in [0u32,1,2,3] {
            PORT.store(0,SeqCst);
            POLICY.store(0,SeqCst);
            for flag in [&STOP,&SOUND,&FLUSH,&READY,&ENDED] { flag.store(false,SeqCst); }
            handoff(mode);
        }
    }
    fn handoff(mode:u32) {
        let ip = Ipv4Addr::LOCALHOST;
        let t =
            std::thread::spawn(move || tv129_run(0, ip.into(), ip.into(), 0x020000000099, mode, recv));
        wait(|| PORT.load(SeqCst) > 0);
        let mut tcp = TcpStream::connect((ip, PORT.load(SeqCst))).unwrap();
        tcp.set_read_timeout(Some(Duration::from_secs(3))).unwrap();
        let sdp="v=0\r\nm=audio 0 RTP/AVP 96\r\na=rtpmap:96 AppleLossless\r\na=fmtp:96 4096 0 16 40 10 14 2 0 16388 1411200 44100\r\n";
        request(&mut tcp,&format!("ANNOUNCE rtsp://127.0.0.1/1 RTSP/1.0\r\nCSeq: 1\r\nContent-Type: application/sdp\r\nContent-Length: {}\r\n\r\n{sdp}",sdp.len()));
        let control = UdpSocket::bind((ip, 0)).unwrap();
        let timing = UdpSocket::bind((ip, 0)).unwrap();
        let resp=request(&mut tcp,&format!("SETUP rtsp://127.0.0.1/1 RTSP/1.0\r\nCSeq: 2\r\nTransport: RTP/AVP/UDP;unicast;mode=record;control_port={};timing_port={}\r\n\r\n",control.local_addr().unwrap().port(),timing.local_addr().unwrap().port()));
        let port: u16 = resp
            .split("server_port=")
            .nth(1)
            .unwrap()
            .split(|c: char| !c.is_ascii_digit())
            .next()
            .unwrap()
            .parse()
            .unwrap();
        request(
            &mut tcp,
            "RECORD rtsp://127.0.0.1/1 RTSP/1.0\r\nCSeq: 3\r\nRTP-Info: seq=100;rtptime=0\r\n\r\n",
        );
        wait(|| READY.load(SeqCst));
        assert!(!SOUND.load(SeqCst));
        let udp = UdpSocket::bind((ip, 0)).unwrap();
        for seq in 0..10u8 {
            let mut packet = vec![0x80, 0x60, 0, 100 + seq];
            packet.extend_from_slice(&(4096 * seq as u32).to_be_bytes());
            packet.extend_from_slice(&[1, 2, 3, 4]);
            packet.extend_from_slice(include_bytes!("../tests/data/golden_packet.bin"));
            udp.send_to(&packet, (ip, port)).unwrap();
        }
        wait(|| SOUND.load(SeqCst));
        assert_eq!(POLICY.load(SeqCst),1 + mode as u16);
        request(&mut tcp,"FLUSH rtsp://127.0.0.1/1 RTSP/1.0\r\nCSeq: 4\r\nRTP-Info: seq=109;rtptime=40960\r\n\r\n");
        wait(|| FLUSH.load(SeqCst));
        request(
            &mut tcp,
            "TEARDOWN rtsp://127.0.0.1/1 RTSP/1.0\r\nCSeq: 5\r\n\r\n",
        );
        wait(|| ENDED.load(SeqCst));
        STOP.store(true, SeqCst);
        assert_eq!(t.join().unwrap(), 0);
        assert!(TcpStream::connect((ip, PORT.load(SeqCst))).is_err());
    }
}
