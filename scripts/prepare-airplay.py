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
# Bound player memory even when the phone stalls. Do not block the RTSP runtime.
edit('src/player.rs','use std::sync::mpsc::{Receiver, Sender};','use std::sync::mpsc::{Receiver, SyncSender as Sender};')
edit('src/player.rs','std::sync::mpsc::channel();','std::sync::mpsc::sync_channel(512);')
for cmd in ['Frame','Silence','Flush','Stop']:
    edit('src/player.rs','.send(Command::'+cmd,'.try_send(Command::'+cmd)
