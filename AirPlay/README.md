# Receiver v0.3.34 · Ba chế độ AirPlay

Use Server V10.29.2 (also compatible with V10.29 and V10.29.1) on the sending phone. **Nhận AirPlay từ A11** is on by default. You can switch it off before connecting. The listener starts only after a compatible Wi-Fi session passes VNC password authentication. Keep Receiver in the foreground. In the A11 Control Center's **Now Playing** panel select **TrollVNC A14** as the only speaker. To revert, select iPhone. Do not start screen mirroring or a ReplayKit broadcast.

## Chọn chế độ trước khi kết nối

Khi mở ứng dụng, **Nhận AirPlay từ A11** đã bật sẵn. Trong **Cài đặt**, chọn chế độ hoặc tắt nhận tiếng trước khi kết nối. Để đổi chế độ, ngắt kết nối VNC rồi kết nối lại. Trên A11, chọn loa **TrollVNC A14** trong ô phát nhạc.

- **Đồng bộ** là mặc định. Hẹn giờ theo A11 nếu có đủ dữ liệu đồng hồ, giữ giới hạn chờ 2 giây sau khi nạp và ngưỡng 128 gói khi thiếu dữ liệu. Nếu chưa có mốc đồng bộ, bắt đầu ngay sau khi nạp.
- **450 ms** dành cho thử nghiệm điều khiển và chơi game. Tính từ lúc gói âm thanh đầu tiên vào hàng đợi theo thứ tự đến lúc chuyển PCM cho đầu ra. Khoảng nạp xấp xỉ 200 ms nằm trong 450 ms. Khi đã quá mốc, phát ngay khi đủ dữ liệu. FLUSH khi tua sẽ bỏ mốc cũ. Thời gian nghe thực tế còn phụ thuộc máy gửi, mạng và đầu ra iOS.
- **250 ms** dành cho chơi game. A14 mở đầu ra ngay khi A11 thiết lập phiên âm thanh. Sau khi nạp ban đầu khoảng 80 ms, Receiver chuyển PCM khi đã nhận xấp xỉ 250 ms dữ liệu theo thứ tự hoặc khi đã qua 250 ms từ gói đầu, tùy điều kiện nào đến trước. Với 352 khung mỗi gói, 10 gói đầu đã giải mã cộng 21 gói chờ tương ứng khoảng 247 ms. Bộ đệm PCM tối đa 100 ms. Sau khi tua, Receiver tính lại từ gói mới. Khi dữ liệu đến muộn, Receiver vẫn phải chờ nạp đủ. Mốc 250 ms không giới hạn độ trễ toàn tuyến hoặc lượng dữ liệu chờ trong lúc phát.
- Hai chế độ thử không đợi lịch phát do A11 yêu cầu. Tiếng có thể đi trước hình khi xem video. Nếu máy gửi chưa có mốc đồng bộ, chế độ mặc định có thể phát sớm hơn. Đổi về **Đồng bộ** khi tiếng lệch hoặc hay ngắt.
- Khi thiếu gói, ngưỡng bỏ qua được tính theo số khung mỗi gói, tối đa 128 gói. Với 352 khung ở 44,1 kHz, ngưỡng là 43 gói cho chế độ 450 ms và 18 gói cho chế độ 250 ms. Ngưỡng thấp hơn làm giảm thời gian chờ gói gửi lại và có thể làm tiếng ngắt khi Wi-Fi yếu. Cả hai chế độ giữ nguyên đường truyền hình và cảm ứng.

## So sánh trên thiết bị

Giữ cùng cảnh, loa, Wi-Fi, độ phân giải và bitrate. Mỗi chế độ thử 3 lượt, mỗi lượt 2 phút. Dùng cùng clip bíp và chớp sáng, sau đó thử âm thanh khi chạm trong game. Phân biệt thời gian từ lúc chạm đến khi nghe và độ lệch của tiếng so với hình. Thử thêm tua, tạm dừng, đổi bài và chọn lại loa. Trong nhật ký A14, so sánh từng lần bắt đầu, tách lúc tua và lúc ngắt chủ động.

| Trường RAOP | Cách đọc |
| --- | --- |
| `phase=start`, `mode`, `framesPerPacket`, `maxLead` | Chế độ sync, fast450 hoặc game250, số khung mỗi gói và ngưỡng chờ gói thiếu. |
| `clockReady`, `rtpLeadFrames`, `senderWaitMs` | Có lịch phát, khoảng cách hai mốc RTP trong gói đồng bộ và thời gian còn phải chờ theo A11. Giá trị −1 là chưa có dữ liệu. |
| `prebufferMs`, `requestMs`, `waitedMs`, `releaseMs` | Thời gian nạp, thời gian chờ theo chế độ, thời gian chờ thực tế và tổng từ gói đầu đến lúc chuyển PCM. |
| `releaseToPullMs`, `releaseToSignalMs` | Từ lúc chuyển PCM đến lần bộ trộn lấy được mẫu đầu và khối đầu có mẫu khác 0, đo trước khi áp dụng âm lượng. −1 là chưa quan sát được. Chưa bao gồm thời gian phát ra loa. |
| `primedPackets`, `queuedPackets`, `releaseBufferedMs` | Số gói đã nạp, số gói còn chờ và tổng thời lượng ước tính lúc bắt đầu chuyển PCM. |
| `mediaReady` | Giá trị 1 khi chế độ 250 ms đã nhận đủ số gói mục tiêu tại lúc ghi nhận. |
| `pcmLimitMs`, `bufferedEstimateMs` | Giới hạn PCM và tổng thời lượng PCM cùng mẫu hàng đợi ALAC gần nhất. Hai mốc đo có thể khác nhau. Cần video để xác định độ lệch hình và tiếng. |
| `resendReplies`, `latePackets` | Phản hồi gửi lại và số gói đến sau khi đã đi qua vị trí của chúng, có thể gồm gói trùng. |

## Scope

- Classic AirPlay (RAOP) ALAC stereo at 44.1 kHz. No AirPlay 2, video receiver, HLS or DRM support. Sender support, hotspot discovery and A/V sync require on-device testing.
- Independent from the existing H.264 and input queues. The listener binds to the local VNC IPv4 interface and filters RTSP, media, timing and control by peer IP. IP filtering is not cryptographic identity. Use only on a trusted LAN. VNC passwords are not forwarded to AirPlay.
- The source node pulls stereo PCM from a ring as the mixer requests frames. One decoder worker writes to the ring. The render block never waits for a completion handler or dispatches work. Silence fills a short read. Playback re-primes at 1,764 frames (40 ms) with a ceiling of 8,820 PCM frames (200 ms) in sync and fast450 or 4,410 (100 ms) in game250. These limits describe the PCM queue only.
- The network layer still reorders RTP and requests missing packets, then applies the selected start policy after prebuffering. The ALAC inbox holds up to roughly four seconds (maximum 512 packets) to accommodate sender lead. A full inbox discards its oldest media. FLUSH clears pending packets, interrupts the initial clock wait and invalidates queued PCM on the next render pass. An ordinary metadata change alone does not trigger a seek.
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
