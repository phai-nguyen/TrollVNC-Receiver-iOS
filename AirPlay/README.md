# Receiver v0.3.30 · AirPlay audio lab

Use Server V10.29.1 (also compatible with V10.29) on the sending phone. Enable **Nhận AirPlay từ A11** on the receiving phone before a password-authenticated Wi-Fi session. Keep Receiver in the foreground. In the A11 Control Center's **Now Playing** panel select **TrollVNC A14** as the only speaker. To revert, select iPhone. Do not start screen mirroring or a ReplayKit broadcast.

## Scope

- Classic AirPlay (RAOP) ALAC stereo at 44.1 kHz. No AirPlay 2, video receiver, HLS or DRM support. Sender support, hotspot discovery and A/V sync require on-device testing.
- Independent from the existing H.264 and input queues. The opt-in listener binds to the local VNC IPv4 interface and filters RTSP, media, timing and control by peer IP. IP filtering is not cryptographic identity. Use only on a trusted LAN. VNC passwords are not forwarded to AirPlay.
- The source node pulls stereo PCM from a ring as the mixer requests frames. One decoder worker writes to the ring. The render block never waits for a completion handler or dispatches work. Silence fills a short read. Playback re-primes at 1,764 frames (40 ms) with a ceiling of 8,820 PCM frames (200 ms). These limits describe the PCM queue only.
- The network layer still reorders RTP and requests missing packets, then uses the upstream clock and initial prebuffer. The ALAC inbox holds up to roughly four seconds (maximum 512 packets) to accommodate sender lead. A full inbox discards its oldest media. FLUSH clears pending packets, interrupts the initial clock wait and invalidates queued PCM on the next render pass. An ordinary metadata change alone does not trigger a seek.
- The Android reference [audio engine](https://github.com/jqssun/android-airplay-server/blob/a46cca0a6a1274e9e33c0e750f0f1c1eb1d881ea/app/src/main/cpp/audio_engine.cpp) separates decode, timestamp buffering and device output. [Oboe pulls samples](https://github.com/jqssun/android-airplay-server/blob/a46cca0a6a1274e9e33c0e750f0f1c1eb1d881ea/app/src/main/cpp/audio_output.h) from a [timeline buffer](https://github.com/jqssun/android-airplay-server/blob/a46cca0a6a1274e9e33c0e750f0f1c1eb1d881ea/app/src/main/cpp/timeline_buffer.h). This iOS implementation uses AVAudioSourceNode and keeps the existing H.264 session independent. Continuous clock drift correction and shared video timestamps remain outside this build.
- The bridge uses [OpenAirPlay1](https://github.com/st3fan/openairplay1/tree/797837d69d7fe33cb7af6cd7460931599079eaf2) under its MIT license. Read the upstream NOTICE.md on third-party AirPlay interoperability material. The build bundles LICENSE and NOTICE.md as NOTICE.txt. No separate credentials or keys from either phone are included.

## Đo trên A14

Giữ nguyên A11, Wi-Fi, độ phân giải và bitrate khi so sánh. Phát nhạc liên tục 60 giây. Sau đó chuyển bài, tua, tạm dừng, phát tiếp và chọn lại loa iPhone. Xuất nhật ký A14. Dùng clip có tín hiệu chớp và tiếng bíp cùng lúc để kiểm tra lệch hình và tiếng.

| Trường trong log RAOP | Ý nghĩa |
| --- | --- |
| `renderRate`, `renderedFrames` | Số khung PCM mỗi giây và tổng số khung mà bộ trộn đã lấy. Khi phát ổn định, trung bình dài hạn cần gần 44.100. Bao gồm mẫu im lặng do lớp mạng chèn. Chưa xác nhận âm phát ra loa. |
| `underruns`, `missingFrames`, `primingFrames` | Số lần cạn bộ đệm sau khi bắt đầu phát, số khung thiếu ngay lần hụt và số khung im lặng trong lúc chờ nạp. Tách riêng khoảng dừng và chuyển bài. |
| `pcmQueueMs`, `alacQueueMs` | Lượng PCM chờ bộ trộn và ước tính dữ liệu nén chờ giải mã. Khoảng chờ phát theo đồng hồ AirPlay có thể làm hàng đợi dài ngay từ đầu. Theo dõi xu hướng qua nhiều lần ghi. |
| `lostPackets`, `packetDrops`, `decodeErrors` | Gói không khôi phục được sau khi chờ, gói bị loại do đầy hàng đợi, lỗi giải mã. |
| `flushes`, `discardedPCM`, `stalls` | Số lần nhận lệnh xoá, số khung PCM bị bỏ và số lần đầu ra kẹt ít nhất 250 ms khi ghi. |
| `setupMs`, `latencyMs`, `ioMs` | Thời gian từ thiết lập đến mở đầu ra, độ trễ đầu ra do iOS báo và thời lượng bộ đệm I/O. Cần tín hiệu hình và tiếng chuẩn để đo độ trễ toàn tuyến. |

## Rebuild

Use the pinned RAOPSource checkout from the workflow, then run from the repository root:

```sh
python3 scripts/prepare-airplay.py
cargo test --locked --manifest-path build-airplay/Cargo.toml --lib --tests
rustup target add aarch64-apple-ios
IPHONEOS_DEPLOYMENT_TARGET=15.0 cargo build --release --locked --manifest-path build-airplay/Cargo.toml --target aarch64-apple-ios
```

Generate the Xcode project after the native archive, notice and VNC dependencies exist. Test on-device first with local music, then with an audio sync marker and YouTube. Compare Wi-Fi via router to Personal Hotspot. Record any speaker selection failure, missing sound or drift separately.
