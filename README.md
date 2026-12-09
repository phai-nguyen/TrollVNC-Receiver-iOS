# TrollVNC Receiver iOS v0.1.2

Native UIKit RFB viewer for your own TrollVNC V7 server over trusted LAN. Target: iPhone 12 Pro Max, iOS 18.7 (deployment target iOS 15.0). No jailbreak or privileged entitlement is required by the receiver. Install the unsigned IPA using your normal authorized signing method.

## Baseline
- TCP 5901, classic VNC password authentication (1–8 UTF-8 bytes), no password persistence.
- LibVNCClient, aspect-fit framebuffer, resize support, portrait/landscape.
- Single-touch down/move/up, view-only mode, text via KeyEvent (Unicode not yet verified).
- Vietnamese UIKit tabs: connection, viewer, diagnostics, settings; manual reconnect; TXT export.
- No automatic background reconnect, Home/Lock mapping, H.264, HEVC, Bonjour discovery or multi-touch in v0.1.2.

## Security
Classic RFB is not encrypted. Use only a trusted local network and a password-protected server; never expose the port publicly. The app does not log passwords or typed content. The address and port are stored locally; the password is not.

## Build
GitHub Actions uses Xcode 16.4 and XcodeGen. LibVNCClient 0.9.15 is rebuilt from upstream commit 9b54b1ec32731bd23158ca014dc18014db4194c3 for iOS ARM64 with SASL and TLS disabled, built-in classic VNC authentication, zlib, internal miniLZO and JPEG. The pinned Server V7 repository commit 4c56415787f9a8d303161d833b36135e0cdc08ae supplies the JPEG headers and ARM64 static library only. The matching upstream headers and generated rfbconfig.h are used; the old libvncclient.a and libsasl2.a are not linked. The IPA is unsigned and must be signed for the device. CI build success is not a device test.

## License and third-party source
GPL-2.0-or-later for the receiver source; see COPYING. Linked dependencies retain their respective licenses. TrollVNC (OwnGoal Studio / 82Flex and contributors) source and vendored libraries: https://github.com/phai-nguyen/TrollVNC-ios/tree/4c56415787f9a8d303161d833b36135e0cdc08ae . LibVNCClient: https://github.com/LibVNC/libvncserver . Exact provenance/build configuration of the vendored binary libraries requires verification before distributing externally. This is a development build for testing.


## v0.1.3 — H.264 Decoder Probe

Offline synthetic fixture generated in CI with FFmpeg/libx264: 120 frames, 628x1116, 30 FPS, AVC Baseline, no B-frames, target 3 Mbps. In Settings, disconnect RFB and tap Kiểm thử giải mã H.264. AVAssetReader reads compressed samples, VTDecompressionSession decodes to NV12, logs SPS/PPS, output count, dimensions, decode time, throughput and whole-process CPU; displays only the last frame after measurement. PASS requires 120/120 valid decoded frames at expected dimensions and SPS/PPS. Throughput is unpaced offline decoding, not live FPS. VTIsHardwareDecodeSupported reports device capability only; hardwareActive=unknown because no per-session public hardware property is available on iOS. No new network protocol or audio; keep Server V8.2 and native RFB baseline. Export TXT from Nhật ký. CI package checks bundled fixture before IPA packaging. Runtime test still required.


## v0.1.4 — Direct AVC Decoder Input Fix

Device v0.1.3 log: hardwareSupported=1, reason=not-avc, submitted=0. CI fixture verified H.264 Constrained Baseline 628x1116 30fps 120 frames. Root cause of sample format mismatch not yet confirmed. MP4 diagnostic logs track and first up to 8 sample FourCC (hex), sample count, bytes and marker flag, skipping empty samples. Primary decode path is now direct local TVP1 fixture: CI converts MP4 to Annex B with AUD, extracts SPS/PPS and groups 120 access units, packs AVCC four-byte NAL lengths. Runtime validates bounded fixture and IDR first, builds CMVideoFormatDescription from SPS/PPS, creates timed CMSampleBuffers and decodes via VideoToolbox. No network changes, RFB unchanged. Hardware support vs active usage remains distinct. Offline throughput not live FPS. Build and device test required.


## v0.1.5 — V9-P synthetic AVC receiver

Settings → Nhận video mẫu V9-P. Requires the separate V9-P sender app (commit b476f0d). Disconnect RFB and finish offline probe first. Explicit receiver advertising and invitation approval; MCEncryptionRequired; one selected peer. Only 120-frame synthetic test format TV9C/TV9F/TV9A, bounded messages, SPS/PPS, expected dimensions and sequence. Decode with VideoToolbox and enqueue NV12 frames for preview with AVSampleBufferDisplayLayer. ACK after successful decode; previewEnqueued counts submitted frames, not actual display refresh. Stop on background/close/timeout/disconnect; no remote screen capture, commands or input transport. Receiver logs decoded/ACK count, decode timings, preview counts, app payload bytes and elapsed; existing Nhật ký exports TXT. Offline v0.1.4 probe remains available. RFB unchanged. No claim of hardware-active or real screen latency. Build and device pairing not yet verified.


## v0.2.0 — V9-L foreground app sharing

Settings → Nhận chia sẻ ứng dụng V9-L. Separate service tvnc-v9-live, explicit pairing approval, encrypted MCSession, sender consent via ReplayKit. Only foreground portrait app-sharing, bounded 300 frames/30 seconds. Receive config and ordered AVC, verify 628x1116, decode and render, ACK on successful decode. Partial runs are logged separately, not PASS. No control messages, no background screen sharing or whole-device capture. Existing RFB, offline probe and V9-P synthetic transport remain available separately. Build and device tests pending.


## v0.2.1 — V9-L.1 foreground optimization

Requires Sender V9-L.1 (new service tvnc-v9-live1). 600 frames, sender stops at 60s. Receiver continues explicit local approval, one selected peer, required encryption, stop on background or disconnect. No new screen scope or input path. Adds receive FPS sampled over ~1 second, steady FPS separate from startup-inclusive FPS, render enqueue timing (not actual presentation latency), large preview toggle retaining stop and close controls, suppress duplicate partial summaries. RFB and synthetic V9-P unchanged. The sender's serial codec worker and bounded pixel buffer pool are being benchmarked; stop-and-wait ACK remains, so no performance improvement is claimed without device tests. Prior V9-L and v0.2.0 downloadable from their original runs.


## v0.2.2 — V9-L.2 local benchmark and fullscreen preview

New service tvnc-v9-live2; requires V9-L.2 sender. Validate 15 or 30 target FPS in config and use matching sample timing. Existing 600-frame cap and sender 60s limit, explicit local approval and required encryption unchanged. Fullscreen moves the same preview layer into safe-area overlay with always-present stop/exit buttons. Cached image format is reused only if matching pixel buffer. Log local ACK sendData call duration, not network latency. Receive FPS still not physical display FPS. Existing RFB, offline probe and V9-P retained. No expanded capture scope or input path. Build/device tests pending.


## v0.3.0 — Unified codec lab, stage 1

RFB connection, authentication, rendering and input behavior remain unchanged. Settings now groups the existing H.264 offline decoder and new bounded BGRA synthetic memory-copy test under V10 video diagnostics. Both write to the existing TXT log. Raw test uses the same color-band generation as the sender lab; AVC fixture is independently generated and is not an exact encode/decode pairing. Raw bytes and copy timings are not RFB network bandwidth or end-to-end latency. Existing V9-P and V9-L.2 diagnostic entries remain. No new network negotiation or capture scope; no H.264 transport changes. Build and device validation pending.
