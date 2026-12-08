#!/usr/bin/env bash
# fetch-livekit-ffi.sh —— 预取 livekit_ffi 的预编译原生库。
#
# 🚨 **为什么需要**:
#   `livekit_ffi` 的 native asset hook 会从 GitHub releases 下载预编译库,
#   而 **Dart 的 `http.get` 不走环境代理**(默认 DIRECT)
#   ⇒ 国内直连 GitHub 会超时(实测:TimeoutException after 0:01:00)
#   ⇒ `flutter build` / `flutter test` 直接失败。
#
# ⭐ **解决**:手工下载,放到 pub cache 的**包根目录**
#   ⇒ hook 检测到本地有库 ⇒ 走「Local mode」⇒ **不再联网**。
#
# 用法:
#   tool/fetch-livekit-ffi.sh              # 按当前平台自动选
#   tool/fetch-livekit-ffi.sh linux-x64    # 指定
#   tool/fetch-livekit-ffi.sh android-arm64
set -euo pipefail

VERSION="${LIVEKIT_FFI_VERSION:-0.16.0}"
BASE="https://github.com/livekit/rust-sdks/releases/download/livekit-ffi"

detect_target() {
  local os arch
  os="$(uname -s)"
  arch="$(uname -m)"
  case "$os" in
    Linux)
      case "$arch" in
        x86_64) echo "linux-x64:x86_64-unknown-linux-gnu:liblivekit_ffi.so" ;;
        aarch64|arm64) echo "linux-arm64:aarch64-unknown-linux-gnu:liblivekit_ffi.so" ;;
        *) echo "❌ 不认识的架构:$arch" >&2; exit 1 ;;
      esac
      ;;
    Darwin) echo "❌ macOS 请直接跑 flutter(hook 会自动下 darwin 版)" >&2; exit 1 ;;
    *) echo "❌ 不认识的系统:$os" >&2; exit 1 ;;
  esac
}

TARGET="${1:-$(detect_target)}"
case "$TARGET" in
  linux-x64)          TRIPLE="x86_64-unknown-linux-gnu";   LIB="liblivekit_ffi.so" ;;
  linux-arm64)        TRIPLE="aarch64-unknown-linux-gnu";   LIB="liblivekit_ffi.so" ;;
  android-arm64)      TRIPLE="aarch64-linux-android";      LIB="liblivekit_ffi.so" ;;
  android-arm)        TRIPLE="armv7-linux-androideabi";    LIB="liblivekit_ffi.so" ;;
  android-x64)        TRIPLE="x86_64-linux-android";       LIB="liblivekit_ffi.so" ;;
  ios-arm64)          TRIPLE="aarch64-apple-ios";          LIB="liblivekit_ffi.dylib" ;;
  ios-arm64-sim)      TRIPLE="aarch64-apple-ios-simulator"; LIB="liblivekit_ffi.dylib" ;;
  windows-x64)        TRIPLE="x86_64-pc-windows-msvc";     LIB="livekit_ffi.dll" ;;
  *) echo "❌ 未知 target:$TARGET" >&2; exit 1 ;;
esac

# ⭐ **pub cache 路径**随镜像源变( pub.flutter-io.cn / pub.dev)
PKG_DIR="$(find "${PUB_CACHE:-$HOME/.pub-cache}/hosted" -maxdepth 2 -type d \
  -name "livekit_ffi-$VERSION" 2>/dev/null | head -1)"
if [ -z "$PKG_DIR" ]; then
  echo "❌ 找不到 livekit_ffi-$VERSION(先跑 flutter pub get)" >&2
  exit 1
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

URL="$BASE/v$VERSION/build-$TRIPLE.zip"
echo "⬇️  下载 $URL"
curl -sSL --retry 2 -o "$TMP/lib.zip" "$URL"

echo "📦  解出 $LIB"
unzip -o -j "$TMP/lib.zip" "$LIB" -d "$PKG_DIR"

echo "✅ 已放到:$PKG_DIR/$LIB"
echo "   ⇒ hook 会走 Local mode,不再联网下载"
