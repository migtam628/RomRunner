#!/usr/bin/env bash
# Builds one of RomRunner's own cores (cores/n64, cores/ps1) and puts it
# where the app looks for it.
#
#   tool/build_core.sh n64 android   # -> app/android/app/src/main/jniLibs/<abi>/libromrunner_n64_libretro_android.so
#   tool/build_core.sh n64 ios       # -> app/ios/cores/romrunner_n64_libretro_ios.dylib
#   tool/build_core.sh n64 macos     # -> $DEST/romrunner_n64_libretro.dylib (universal)
#   tool/build_core.sh n64 linux     # -> $DEST/romrunner_n64_libretro.so
#   tool/build_core.sh n64 windows   # -> $DEST/romrunner_n64_libretro.dll (Git Bash, MSVC)
#
# DEST defaults to the app support cores folder, like tool/fetch_cores.sh.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CORE="${1:-}"
[ -n "$CORE" ] && [ -f "$ROOT/cores/$CORE/CMakeLists.txt" ] || { echo "usage: $0 n64|ps1 android|ios|macos|linux|windows" >&2; exit 2; }
SRC="$ROOT/cores/$CORE"
BUILD="${BUILD_DIR:-$ROOT/build-$CORE}"
NAME_VAR="RR$(printf %s "$CORE" | tr a-z A-Z)_OUTPUT_NAME"
APP="$ROOT/app"

cmake_build() { # <build dir> <cmake args...>
  local dir=$1; shift
  cmake -S "$SRC" -B "$dir" -DCMAKE_BUILD_TYPE=Release "$@"
  cmake --build "$dir" --config Release --parallel
}

target=${2:-}
case "$target" in
  android)
    ndk="${ANDROID_NDK_LATEST_HOME:-${ANDROID_NDK_HOME:-${ANDROID_NDK_ROOT:?set ANDROID_NDK_HOME}}}"
    for abi in arm64-v8a armeabi-v7a; do
      cmake_build "$BUILD/android-$abi" \
        -DCMAKE_TOOLCHAIN_FILE="$ndk/build/cmake/android.toolchain.cmake" \
        -DANDROID_ABI="$abi" -DANDROID_PLATFORM=android-21 \
        "-D$NAME_VAR=libromrunner_${CORE}_libretro_android"
      out="$APP/android/app/src/main/jniLibs/$abi"
      mkdir -p "$out"
      cp "$BUILD/android-$abi/libromrunner_${CORE}_libretro_android.so" "$out/"
      echo "  $out/libromrunner_${CORE}_libretro_android.so"
    done
    ;;
  ios)
    cmake_build "$BUILD/ios" -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_ARCHITECTURES=arm64 \
      -DCMAKE_OSX_DEPLOYMENT_TARGET=13.0 "-D$NAME_VAR=romrunner_${CORE}_libretro_ios"
    out="${DEST:-$APP/ios/cores}"
    mkdir -p "$out"
    cp "$BUILD/ios/romrunner_${CORE}_libretro_ios.dylib" "$out/"
    install_name_tool -id "@rpath/romrunner_${CORE}_libretro_ios.dylib" "$out/romrunner_${CORE}_libretro_ios.dylib"
    echo "  $out/romrunner_${CORE}_libretro_ios.dylib"
    ;;
  macos)
    cmake_build "$BUILD/macos" "-DCMAKE_OSX_ARCHITECTURES=arm64;x86_64" -DCMAKE_OSX_DEPLOYMENT_TARGET=10.15
    out="${DEST:-$HOME/Library/Application Support/com.mttech.romrunner/cores}"
    mkdir -p "$out"
    cp "$BUILD/macos/romrunner_${CORE}_libretro.dylib" "$out/"
    codesign --force --sign - "$out/romrunner_${CORE}_libretro.dylib"
    echo "  $out/romrunner_${CORE}_libretro.dylib"
    ;;
  linux)
    cmake_build "$BUILD/linux"
    out="${DEST:-${XDG_DATA_HOME:-$HOME/.local/share}/com.mttech.romrunner/cores}"
    mkdir -p "$out"
    cp "$BUILD/linux/romrunner_${CORE}_libretro.so" "$out/"
    echo "  $out/romrunner_${CORE}_libretro.so"
    ;;
  windows)
    cmake_build "$BUILD/windows" -A x64
    out="${DEST:-${APPDATA:?run this from Git Bash on Windows}/com.mttech/RomRunner/cores}"
    mkdir -p "$out"
    cp "$BUILD/windows/Release/romrunner_${CORE}_libretro.dll" "$out/"
    echo "  $out/romrunner_${CORE}_libretro.dll"
    ;;
  *)
    echo "usage: $0 n64|ps1 android|ios|macos|linux|windows" >&2
    exit 2
    ;;
esac
