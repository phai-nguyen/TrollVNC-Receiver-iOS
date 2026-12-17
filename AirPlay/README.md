# Receiver v0.3.29 · AirPlay audio lab

Use Server V10.29 on the sending phone. Enable **Nhận AirPlay từ A11** on the receiving phone before a password-authenticated Wi-Fi session. Keep Receiver in the foreground. In the A11 Control Center's **Now Playing** panel select **TrollVNC A14** as the only speaker. To revert, select iPhone. Do not start screen mirroring or a ReplayKit broadcast.

## Scope

- Classic AirPlay (RAOP) ALAC stereo at 44.1 kHz. No AirPlay 2, video receiver, HLS or DRM support. Sender support, hotspot discovery and A/V sync require on-device testing.
- Independent from the existing H.264 and input queues. The opt-in listener binds to the local VNC IPv4 interface and filters RTSP, media, timing and control by peer IP. IP filtering is not cryptographic identity. Use only on a trusted LAN. VNC passwords are not forwarded to AirPlay.
- RAOP events log discovery, setup, PCM frames delivered to the output, playback completion callbacks, peak, gain and stalls. A playback callback alone cannot establish that the physical speaker is audible.
- The bridge uses [OpenAirPlay1](https://github.com/st3fan/openairplay1/tree/797837d69d7fe33cb7af6cd7460931599079eaf2) under its MIT license. Read the upstream NOTICE.md on third-party AirPlay interoperability material. The build bundles LICENSE and NOTICE.md as NOTICE.txt. No separate credentials or keys from either phone are included.

## Rebuild

Use the pinned RAOPSource checkout from the workflow, then run from the repository root:

```sh
python3 scripts/prepare-airplay.py
cargo test --locked --manifest-path build-airplay/Cargo.toml --lib --tests
rustup target add aarch64-apple-ios
IPHONEOS_DEPLOYMENT_TARGET=15.0 cargo build --release --locked --manifest-path build-airplay/Cargo.toml --target aarch64-apple-ios
```

Generate the Xcode project after the native archive, notice and VNC dependencies exist. Test on-device first with local music, then with an audio sync marker and YouTube. Compare Wi-Fi via router to Personal Hotspot. Record any speaker selection failure, missing sound or drift separately.
