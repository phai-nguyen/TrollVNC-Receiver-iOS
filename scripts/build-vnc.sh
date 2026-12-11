#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
git -C VNCSource apply "$root/scripts/libvncclient-openh264.patch"
sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
test -f Vendor/include/jpeg/jpeglib.h
test -f Vendor/lib/libjpeg.a
xcrun lipo Vendor/lib/libjpeg.a -verify_arch arm64
cmake -S VNCSource -B build-vnc \
  -DCMAKE_POLICY_VERSION_MINIMUM=3.10 \
  -DCMAKE_SYSTEM_NAME=iOS \
  -DCMAKE_OSX_SYSROOT="$sdk" \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 \
  -DCMAKE_BUILD_TYPE=Release \
  -DBUILD_SHARED_LIBS=OFF \
  -DWITH_SASL=OFF -DWITH_OPENSSL=OFF -DWITH_GNUTLS=OFF -DWITH_GCRYPT=OFF \
  -DWITH_ZLIB=ON -DWITH_JPEG=ON -DWITH_LZO=OFF -DWITH_PNG=OFF \
  -DZLIB_INCLUDE_DIR="$sdk/usr/include" -DZLIB_LIBRARY="$sdk/usr/lib/libz.tbd" \
  -DJPEG_INCLUDE_DIR="$root/Vendor/include/jpeg" -DJPEG_LIBRARY="$root/Vendor/lib/libjpeg.a" \
  -DWITH_SDL=OFF -DWITH_GTK=OFF -DWITH_QT=OFF -DWITH_XCB=OFF \
  -DWITH_LIBSSHTUNNEL=OFF -DWITH_FFMPEG=OFF -DWITH_SYSTEMD=OFF \
  -DWITH_WEBSOCKETS=OFF -DWITH_TIGHTVNC_FILETRANSFER=OFF \
  -DWITH_EXAMPLES=OFF -DWITH_TESTS=OFF -DLIBVNCSERVER_INSTALL=OFF
config=build-vnc/include/rfb/rfbconfig.h
test -f "$config"
grep -E '^#define LIBVNCSERVER_HAVE_LIBZ([[:space:]]|$)' "$config"
grep -E '^#define LIBVNCSERVER_HAVE_LIBJPEG([[:space:]]|$)' "$config"
if grep -E '^#define LIBVNCSERVER_HAVE_SASL([[:space:]]|$)' "$config"; then
  echo "Unexpected SASL dependency" >&2
  exit 1
fi
cmake --build build-vnc --target vncclient --parallel 4
test -f build-vnc/libvncclient.a
xcrun lipo build-vnc/libvncclient.a -verify_arch arm64
xcrun nm -u build-vnc/libvncclient.a > diagnostics/vnc-symbols.txt
if grep -E ' _sasl_|_sasl[A-Za-z0-9]+_plug_init' diagnostics/vnc-symbols.txt; then
  echo "Unexpected SASL symbol" >&2
  exit 1
fi
echo "LibVNCClient ARM64 compiled without SASL"
