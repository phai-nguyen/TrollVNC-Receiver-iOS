# TrollVNC Receiver iOS v0.1.0

Native UIKit RFB viewer for your own TrollVNC V7 server over trusted LAN. Target: iPhone 12 Pro Max, iOS 18.7 (deployment target iOS 15.0). No jailbreak or privileged entitlement is required by the receiver. Install the unsigned IPA using your normal authorized signing method.

## Baseline
- TCP 5901, classic VNC password authentication (1–8 UTF-8 bytes), no password persistence.
- LibVNCClient, aspect-fit framebuffer, resize support, portrait/landscape.
- Single-touch down/move/up, view-only mode, text via KeyEvent (Unicode not yet verified).
- Vietnamese UIKit tabs: connection, viewer, diagnostics, settings; manual reconnect; TXT export.
- No automatic background reconnect, Home/Lock mapping, H.264, HEVC, Bonjour discovery or multi-touch in v0.1.0.

## Security
Classic RFB is not encrypted. Use only a trusted local network and a password-protected server; never expose the port publicly. The app does not log passwords or typed content. The address and port are stored locally; the password is not.

## Build
GitHub Actions uses Xcode 16.4 and XcodeGen, fetching the pinned public Server V7 repository commit 4c56415787f9a8d303161d833b36135e0cdc08ae for its ARM64 libraries and headers. The IPA is unsigned and must be signed for the device. CI build success is not a device test.

## License and third-party source
GPL-2.0-or-later for the receiver source; see COPYING. Linked dependencies retain their respective licenses. TrollVNC (OwnGoal Studio / 82Flex and contributors) source and vendored libraries: https://github.com/phai-nguyen/TrollVNC-ios/tree/4c56415787f9a8d303161d833b36135e0cdc08ae . LibVNCClient: https://github.com/LibVNC/libvncserver . Exact provenance/build configuration of the vendored binary libraries requires verification before distributing externally. This is a development build for testing.
