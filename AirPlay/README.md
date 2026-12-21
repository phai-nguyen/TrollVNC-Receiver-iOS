# Receiver v0.3.37 · Bốn chế độ AirPlay

Use Server V10.29.2 (also compatible with V10.29 and V10.29.1) on the sending phone. **Nhận AirPlay từ A11** is on by default. You can switch it off before connecting. The listener starts only after a compatible Wi-Fi session passes VNC password authentication. Keep Receiver in the foreground. In the A11 Control Center's **Now Playing** panel select **TrollVNC A14** as the only speaker. To revert, select iPhone. Do not start screen mirroring or a ReplayKit broadcast.

## Chọn chế độ trước khi kết nối

Khi mở ứng dụng, **Nhận AirPlay từ A11** đã bật sẵn. Trong **Cài đặt**, chọn chế độ hoặc tắt nhận tiếng trước khi kết nối. Để đổi chế độ, ngắt kết nối VNC rồi kết nối lại. Trên A11, chọn loa **TrollVNC A14** trong ô phát nhạc.

- **Đồng bộ** là mặc định. Hẹn giờ theo A11 nếu có đủ dữ liệu đồng hồ, giữ giới hạn chờ 2 giây sau khi nạp và ngưỡng 128 gói khi thiếu dữ liệu. Nếu chưa có mốc đồng bộ, bắt đầu ngay sau khi nạp.
- **450 ms** dành cho thử nghiệm điều khiển và chơi game. Tính từ lúc gói âm thanh đầu tiên vào hàng đợi theo thứ tự đến lúc chuyển PCM cho đầu ra. Khoảng nạp xấp xỉ 200 ms nằm trong 450 ms. Khi đã quá mốc, phát ngay khi đủ dữ liệu. FLUSH khi tua sẽ bỏ mốc cũ. Thời gian nghe thực tế còn phụ thuộc máy gửi, mạng và đầu ra iOS.
- **250 ms** dành cho chơi game. A14 mở đầu ra ngay khi A11 thiết lập phiên âm thanh. Sau khi nạp ban đầu khoảng 80 ms, Receiver chuyển PCM khi đã nhận xấp xỉ 250 ms dữ liệu theo thứ tự hoặc khi đã qua 250 ms từ gói đầu, tùy điều kiện nào đến trước. Với 352 khung mỗi gói, 10 gói đầu đã giải mã cộng 21 gói chờ tương ứng khoảng 247 ms. Bộ đệm PCM tối đa 100 ms. Sau khi tua, Receiver tính lại từ gói mới. Khi dữ liệu đến muộn, Receiver vẫn phải chờ nạp đủ. Mốc 250 ms không giới hạn độ trễ toàn tuyến hoặc lượng dữ liệu chờ trong lúc phát.
- **150 ms** dành cho thử nghiệm chơi game. Với 352 khung mỗi gói ở 44,1 kHz, A14 nạp trước 7 gói (khoảng 56 ms). Receiver chuyển PCM khi đủ tổng cộng 19 gói theo thứ tự hoặc đến mốc 150 ms tính từ gói đầu, tùy điều kiện nào đến trước. Nếu khi đó chưa đủ 7 gói, Receiver chờ nạp đủ. Đây là mốc khởi động. Đo thời gian tiếng đi sau hình bằng video trên thiết bị.
- Ba chế độ thử không đợi lịch phát do A11 yêu cầu. Tiếng có thể đi trước hình khi xem video. Nếu máy gửi chưa có mốc đồng bộ, chế độ mặc định có thể phát sớm hơn. Đổi về **Đồng bộ** khi tiếng lệch hoặc hay ngắt.
- Khi thiếu gói, ngưỡng bỏ qua được tính theo số khung mỗi gói, tối đa 128 gói. Với 352 khung ở 44,1 kHz, ngưỡng là 43 gói ở 450 ms, 18 gói ở 250 ms và 10 gói ở 150 ms. Ngưỡng thấp hơn làm giảm thời gian chờ gói gửi lại và có thể làm tiếng ngắt khi Wi-Fi yếu. Cả ba chế độ giữ nguyên đường truyền hình và cảm ứng.

## Khôi phục gói ở 150 ms

Với chế độ 150 ms, A14 yêu cầu gửi lại ngay khi phát hiện khoảng trống trong dãy số thứ tự. Mỗi lượt gửi tối đa 4 yêu cầu, mỗi yêu cầu tối đa 16 gói liên tiếp. Gói còn thiếu được yêu cầu lại thêm một lần sau ít nhất 24 ms. Gói đến đúng thứ tự không phải chờ.

A14 theo dõi tối đa 64 vị trí phía sau gói mới nhất. Trong phạm vi này, máy chỉ bỏ qua gói thiếu khi đã chờ ít nhất 40 ms và đạt ngưỡng bỏ qua, hoặc khi chạm hạn 64 ms. Máy kiểm tra lúc nhận gói và theo nhịp 10 ms. Khi tua, máy xóa các yêu cầu đang chờ. Gói đến sau khi đã phát qua vị trí đó vẫn được tính vào `latePackets`.

Nếu không khôi phục được một chuỗi gói, sau khi bắt đầu phát máy giữ ba gói im lặng đầu tiên. Từ gói thứ tư, chỉ lược phần im lặng do mất gói khi phía sau còn ít nhất 180 ms dữ liệu trong hàng đợi giải mã. Máy không cắt các gói âm thanh đã nhận, kể cả khi nội dung là khoảng lặng.

## Bộ đệm tự điều chỉnh ở 150 ms

Khi đang phát, mỗi đợt báo cáo của bộ giải mã (thường sau 32 gói) có ít nhất 4 phản hồi gửi lại, 2 gói trễ hoặc 1 gói mất sẽ báo hiệu cho bộ trộn. Từng lần hụt PCM cũng kích hoạt tăng mức. Các tín hiệu cùng một lần lấy mẫu chỉ tăng một nấc.

| Mức | Dung lượng PCM cho phép | Lượng cần nạp để phát lại sau khi hụt |
| --- | --- | --- |
| 0 | 100 ms | 40 ms |
| 1 | 140 ms | 80 ms |
| 2 | 180 ms | 120 ms |

Khi còn âm thanh, bộ trộn tiếp tục phát bình thường, cho phép giải mã trước nhiều hơn nếu có sẵn dữ liệu. Chỉ khi đã hụt âm thanh mới chờ nạp lại. Sau mỗi 10 giây phát ổn định, ngưỡng giảm một nấc. Bộ trộn theo dõi riêng phần âm thanh còn chờ để giảm dần độ trễ đã tích lũy. Lệnh FLUSH khi tua đặt lại mức ở lần lấy mẫu tiếp theo. Phiên âm thanh mới bắt đầu từ mức 0. Các mức này chỉ áp dụng cho PCM và không cộng thêm vào mốc khởi động.

### Phát bù khi mạng ổn định

Chỉ chế độ **150 ms** cho phép phát nhanh tạm thời. Mỗi lần bộ giải mã báo số gói ALAC còn chờ, Receiver cộng thời lượng đó với lượng PCM trong bộ đệm tại thời điểm nhận báo cáo. Sau ít nhất 2 giây phát ổn định và hai báo cáo liên tiếp từ 185 ms trở lên, máy bắt đầu phát bù. Tốc độ tăng 2% khi tổng từ 215 ms trở lên, giảm còn 1% khi thấp hơn và trở về bình thường khi tổng còn tối đa 155 ms. Máy giữ dự phòng ít nhất 40 ms PCM sau mỗi khối phát bù. Sau hai báo cáo liên tiếp từ 300 ms trở lên, máy có thể tăng tốc 3% nếu vẫn còn ít nhất 60 ms PCM dự phòng. Khi tổng xuống dưới 270 ms hoặc không còn đủ dự phòng cho mức 3%, máy giảm tốc.

Nếu thiếu mẫu, có báo hiệu mạng chập chờn, số liệu quá 600 ms hoặc không đủ dự phòng, máy dừng phát bù và chờ ổn định lại. Khi tua, máy bỏ ước tính cũ. Hai kênh dùng chung vị trí nội suy, vì thế cao độ có thể tăng nhẹ trong lúc phát bù. Mốc điều khiển hàng đợi không phải số đo độ lệch giữa hình và tiếng.

## So sánh trên thiết bị

Giữ cùng cảnh, loa, Wi-Fi, độ phân giải và bitrate. Mỗi chế độ thử 3 lượt, mỗi lượt 2 phút. Dùng cùng clip bíp và chớp sáng, sau đó thử âm thanh khi chạm trong game. Phân biệt thời gian từ lúc chạm đến khi nghe và độ lệch của tiếng so với hình. Thử thêm tua, tạm dừng, đổi bài và chọn lại loa. Trong nhật ký A14, so sánh từng lần bắt đầu, tách lúc tua và lúc ngắt chủ động.

| Trường RAOP | Cách đọc |
| --- | --- |
| `phase=start`, `mode`, `framesPerPacket`, `maxLead` | Chế độ sync, fast450, game250 hoặc game150, số khung mỗi gói và ngưỡng chờ gói thiếu. |
| `clockReady`, `rtpLeadFrames`, `senderWaitMs` | Có lịch phát, khoảng cách hai mốc RTP trong gói đồng bộ và thời gian còn phải chờ theo A11. Giá trị −1 là chưa có dữ liệu. |
| `prebufferMs`, `requestMs`, `waitedMs`, `releaseMs` | Thời gian nạp, thời gian chờ theo chế độ, thời gian chờ thực tế và tổng từ gói đầu đến lúc chuyển PCM. |
| `releaseToPullMs`, `releaseToSignalMs` | Từ lúc chuyển PCM đến lần bộ trộn lấy được mẫu đầu và khối đầu có mẫu khác 0, đo trước khi áp dụng âm lượng. −1 là chưa quan sát được. Chưa bao gồm thời gian phát ra loa. |
| `primedPackets`, `queuedPackets`, `releaseBufferedMs` | Số gói đã nạp, số gói còn chờ và tổng thời lượng ước tính lúc bắt đầu chuyển PCM. |
| `mediaReady` | Giá trị 1 khi chế độ 150 ms hoặc 250 ms đã nhận đủ số gói mục tiêu tại lúc ghi nhận. |
| `pcmLimitMs`, `bufferedEstimateMs` | Giới hạn PCM và tổng thời lượng PCM cùng mẫu hàng đợi ALAC gần nhất. Hai mốc đo có thể khác nhau. Cần video để xác định độ lệch hình và tiếng. |
| `adaptiveLevel`, `boosts`, `rePrimeMs` | Mức hiện tại, số lần tăng mức từ lúc mở đầu ra và ngưỡng nạp lại. Riêng chế độ 150 ms. |
| `controlQueueMs` | Tổng ALAC và PCM tại báo cáo điều khiển gần nhất. Khác với `bufferedEstimateMs` lấy PCM ở thời điểm ghi nhật ký. |
| `catchupPct`, `recoveryStarts`, `recoveredMs` | Phần trăm tốc độ tăng thêm, số lần bắt đầu phát bù và tổng thời lượng đã rút ngắn từ khi mở đầu ra. Các bộ đếm cộng dồn qua lần tua và đặt lại khi mở đầu ra mới. |
| `gapFilled` | Số vị trí thiếu đã được điền và chuyển sang bộ giải mã kịp thời. Bao gồm cả gói tự đến muộn và gói được gửi lại. |
| `gapRetries` | Số vị trí được lên lịch yêu cầu lần thứ hai. Một yêu cầu có thể chứa nhiều vị trí. |
| `trimSilenceMs` | Tổng thời lượng im lặng nhân tạo đã lược khi hàng đợi dư, tính bằng mili giây. |
| `resendReplies`, `latePackets` | Phản hồi gửi lại và số gói đến sau khi đã đi qua vị trí của chúng, có thể gồm gói trùng. |

## Scope

- Classic AirPlay (RAOP) ALAC stereo at 44.1 kHz. No AirPlay 2, video receiver, HLS or DRM support. Sender support, hotspot discovery and A/V sync require on-device testing.
- Independent from the existing H.264 and input queues. The listener binds to the local VNC IPv4 interface and filters RTSP, media, timing and control by peer IP. IP filtering is not cryptographic identity. Use only on a trusted LAN. VNC passwords are not forwarded to AirPlay.
- The source node pulls stereo PCM from a ring as the mixer requests frames. One decoder worker writes to the ring. The render block never waits for a completion handler or dispatches work. Silence fills a short read. Playback re-primes at 1,764 frames (40 ms) with a ceiling of 8,820 PCM frames (200 ms) in sync and fast450 or 4,410 (100 ms) in game250. In game150 the mixer uses the adaptive refill thresholds and PCM ceilings above. These limits describe the PCM queue only.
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
