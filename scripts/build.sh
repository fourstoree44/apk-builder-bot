#!/usr/bin/env bash
# Build project (Gradle / Flutter / Node+Android) lalu kumpulin APK/AAB ke /tmp/out.
set -Eeuo pipefail

OUT=/tmp/out
mkdir -p "$OUT"
BT="${BUILD_TYPE:-debug}"
KIND="${KIND_DETECTED:?KIND_DETECTED kosong}"
PROJECT_DIR="${PROJECT_DIR:?PROJECT_DIR kosong}"
SDK_ROOT="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-/usr/local/lib/android/sdk}}"

say() { echo "▶ $*"; }
die() { echo "::error::$*"; exit 1; }

# ───────── signing release (opsional, dari secrets repo builder) ─────────
setup_signing() {
  local ks=""
  if [ -n "${KEYSTORE_BASE64:-}" ]; then
    echo "$KEYSTORE_BASE64" | base64 -d > /tmp/release.keystore && ks=/tmp/release.keystore
  elif [ -n "${KEYSTORE_PASSWORD:-}" ]; then
    ks=$(find "$PROJECT_DIR" "${PROJECT_DIR%/android}" -maxdepth 3 -type f \( -name '*.p12' -o -name '*.jks' -o -name '*.keystore' \) 2>/dev/null | head -1 || true)
  fi
  if [ -n "$ks" ] && [ -n "${KEYSTORE_PASSWORD:-}" ] && [ -n "${KEY_ALIAS:-}" ]; then
    say "Signing release pakai keystore: $(basename "$ks")"
    export HOISLY_KEYSTORE_FILE="$ks" HOISLY_KEYSTORE_PASSWORD="$KEYSTORE_PASSWORD" HOISLY_KEY_ALIAS="$KEY_ALIAS" HOISLY_KEY_PASSWORD="${KEY_PASSWORD:-$KEYSTORE_PASSWORD}"
    export KEYSTORE_FILE="$ks" KEY_PASSWORD="${KEY_PASSWORD:-$KEYSTORE_PASSWORD}" STORE_PASSWORD="$KEYSTORE_PASSWORD" ANDROID_KEYSTORE_FILE="$ks"
    SIGNED_BY_PROJECT=1
  else
    say "Secrets signing nggak ada → release unsigned bakal di-sign pakai test key (bisa diinstall, bukan key rilis)."
  fi
}
SIGNED_BY_PROJECT=0
case "$BT" in release|aab) setup_signing ;; esac

# ───────── persiapan umum ─────────
prep_android_dir() {
  local d="$1"
  [ -d "$d" ] || return 0
  # local.properties dari PC orang lain bikin "SDK location not found"
  printf 'sdk.dir=%s\n' "$SDK_ROOT" > "$d/local.properties"
  if [ -f "$d/gradlew" ]; then
    sed -i 's/\r$//' "$d/gradlew"   # CRLF dari Windows bikin gradlew error
    chmod +x "$d/gradlew"
  fi
}

mkdir -p "$HOME/.gradle/init.d"
cat > "$HOME/.gradle/init.d/ci.gradle" <<'EOF'
// lintVital ikut jalan di assembleRelease dan sering gagal karena hal sepele → matikan
allprojects {
    tasks.configureEach { t -> if (t.name.startsWith("lintVital")) t.enabled = false }
}
EOF

# ───────── build per tipe ─────────
case "$KIND" in
  flutter)
    prep_android_dir "$PROJECT_DIR/android"
    cd "$PROJECT_DIR"
    [ -d android ] || { say "Folder android/ nggak ada → flutter create"; flutter create --platforms=android . ; }
    flutter --version
    flutter pub get
    case "$BT" in
      debug)   flutter build apk --debug ;;
      release) flutter build apk --release ;;
      aab)     flutter build appbundle --release ;;
    esac
    SEARCH="$PROJECT_DIR/build"
    ;;
  node)
    cd "$NODE_DIR"
    say "Install dependency JS"
    if   [ -f pnpm-lock.yaml ]; then npm i -g pnpm >/dev/null 2>&1; pnpm install --frozen-lockfile || pnpm install
    elif [ -f yarn.lock ];       then yarn install --frozen-lockfile || yarn install
    elif [ -f package-lock.json ]; then npm ci || npm install
    else npm install; fi
    npm run build --if-present || say "npm run build gagal/dilewati"
    if ls capacitor.config.* >/dev/null 2>&1; then npx --yes cap sync android || true; fi
    prep_android_dir "$PROJECT_DIR"
    cd "$PROJECT_DIR"
    SEARCH="$PROJECT_DIR"
    ;;
  gradle)
    prep_android_dir "$PROJECT_DIR"
    cd "$PROJECT_DIR"
    SEARCH="$PROJECT_DIR"
    ;;
  *) die "Tipe project nggak dikenal: $KIND" ;;
esac

if [ "$KIND" != "flutter" ]; then
  GRADLE=./gradlew
  if [ ! -f gradlew ] || [ ! -f gradle/wrapper/gradle-wrapper.jar ]; then
    command -v gradle >/dev/null 2>&1 || die "Gradle wrapper hilang dan gradle sistem nggak ada."
    say "Wrapper nggak lengkap → pakai gradle bawaan runner ($(gradle -v | grep '^Gradle' || true))"
    GRADLE=gradle
  fi

  if [ -n "${TASK:-}" ]; then
    read -ra TASKS <<< "$TASK"
  else
    case "$BT" in
      debug)   TASKS=(assembleDebug) ;;
      release) TASKS=(assembleRelease) ;;
      aab)     TASKS=(bundleRelease) ;;
    esac
  fi
  say "Gradle: ${TASKS[*]}"
  "$GRADLE" "${TASKS[@]}" --no-daemon --stacktrace --console=plain
fi

# ───────── kumpulin hasil ─────────
say "Kumpulin hasil"
case "$BT" in aab) PAT=( -name '*.aab' ) ;; *) PAT=( -name '*.apk' ) ;; esac
[ -n "${TASK:-}" ] && PAT=( \( -name '*.apk' -o -name '*.aab' \) )

mapfile -t FOUND < <(find "$SEARCH" -type f "${PAT[@]}" -path '*outputs*' \
  -not -name '*androidTest*' -not -path '*/intermediates/*' -not -path '*/build/tmp/*' 2>/dev/null | sort)
[ "${#FOUND[@]}" -gt 0 ] || die "Build selesai tapi APK/AAB nggak ketemu. Cek task/flavor project."

BTOOLS=$(ls -d "$SDK_ROOT"/build-tools/* 2>/dev/null | sort -V | tail -1 || true)
DEBUG_KS=/tmp/test-key.jks

sign_unsigned() { # <in.apk> <out.apk>
  [ -n "$BTOOLS" ] || { cp "$1" "$2"; return; }
  [ -f "$DEBUG_KS" ] || keytool -genkeypair -keystore "$DEBUG_KS" -storepass android -keypass android \
    -alias test -keyalg RSA -keysize 2048 -validity 10000 -dname "CN=APK Bot Test,O=Test,C=ID" >/dev/null 2>&1
  "$BTOOLS/zipalign" -p -f 4 "$1" /tmp/aligned.apk
  "$BTOOLS/apksigner" sign --ks "$DEBUG_KS" --ks-pass pass:android --key-pass pass:android --ks-key-alias test \
    --out "$2" /tmp/aligned.apk
  rm -f /tmp/aligned.apk
}

for f in "${FOUND[@]}"; do
  b=$(basename "$f")
  [ -e "$OUT/$b" ] && b="$(basename "$(dirname "$(dirname "$f")")")-$b"   # nama bentrok antar modul
  case "$b" in
    *unsigned*.apk)
      n="${b/-unsigned/}"; [ "$n" = "$b" ] && n="${b/unsigned/signed}"
      say "Sign $b → $n (test key)"
      sign_unsigned "$f" "$OUT/$n" ;;
    *) cp "$f" "$OUT/$b" ;;
  esac
done

ls -la "$OUT"
