#!/usr/bin/env bash
# Pasang platform Android sesuai compileSdk project (termasuk SDK baru kayak 37).
set -Eeuo pipefail

SDK_ROOT="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-/usr/local/lib/android/sdk}}"
SDKM="$(command -v sdkmanager || true)"
[ -z "$SDKM" ] && SDKM="$SDK_ROOT/cmdline-tools/latest/bin/sdkmanager"
[ -x "$SDKM" ] || { echo "::error::sdkmanager nggak ketemu"; exit 1; }

echo "SDK root : $SDK_ROOT"
echo "Level    : ${SDK_LEVELS:-<tidak terdeteksi>}"

set +o pipefail
yes | "$SDKM" --sdk_root="$SDK_ROOT" --licenses >/dev/null 2>&1 || true
set -o pipefail

for lvl in ${SDK_LEVELS:-}; do
  if [ -d "$SDK_ROOT/platforms/android-$lvl" ] || [ -d "$SDK_ROOT/platforms/android-$lvl.0" ]; then
    echo "platform android-$lvl sudah ada"
  else
    echo "install platform android-$lvl"
    if ! "$SDKM" --sdk_root="$SDK_ROOT" --install "platforms;android-$lvl" >/dev/null 2>&1; then
      "$SDKM" --sdk_root="$SDK_ROOT" --install "platforms;android-$lvl.0" >/dev/null 2>&1 \
        || echo "::warning::platform android-$lvl gagal diinstall manual, biar Gradle coba sendiri"
    fi
  fi
  # SDK baru dipublish sebagai android-NN.0, AGP kadang nyari android-NN
  if [ -d "$SDK_ROOT/platforms/android-$lvl.0" ] && [ ! -e "$SDK_ROOT/platforms/android-$lvl" ]; then
    ln -s "android-$lvl.0" "$SDK_ROOT/platforms/android-$lvl"
  fi
done

# build-tools minimal satu (dipakai zipalign/apksigner buat sign release)
if ! ls "$SDK_ROOT"/build-tools/* >/dev/null 2>&1; then
  "$SDKM" --sdk_root="$SDK_ROOT" --install "build-tools;34.0.0" >/dev/null 2>&1 || true
fi
ls "$SDK_ROOT/platforms" "$SDK_ROOT/build-tools" 2>/dev/null || true
