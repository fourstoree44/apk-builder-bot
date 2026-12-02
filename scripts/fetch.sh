#!/usr/bin/env bash
# Ambil source ke /tmp/src. Support: zip, 7z, rar, tar(.gz/.bz2/.xz/.zst), link langsung,
# Google Drive, Dropbox, git clone, dan arsip di dalam arsip.
set -Eeuo pipefail

SRC=/tmp/src
RAW=/tmp/raw
rm -rf "$SRC" "$RAW"
mkdir -p "$SRC" "$RAW"

say() { echo "▶ $*"; }
die() { echo "::error::$*"; exit 1; }

magic() { head -c 6 "$1" 2>/dev/null | od -An -tx1 | tr -d ' \n'; }

ensure_bsdtar() {
  command -v bsdtar >/dev/null 2>&1 || { sudo apt-get update -qq >/dev/null 2>&1; sudo apt-get install -y -qq libarchive-tools >/dev/null 2>&1; } || true
}

# extract <file> <dest> — coba beberapa extractor sampai ada yang berhasil
extract() {
  local f="$1" d="$2" m rc=0
  mkdir -p "$d"
  m=$(magic "$f")
  case "$m" in
    504b*)            unzip -q -o "$f" -d "$d" || rc=$?; [ "$rc" -le 1 ] && return 0 ;;   # rc 1 = cuma warning
    377abcaf271c*)    7z x -y -bso0 -bsp0 -o"$d" "$f" && return 0 ;;
    526172211a07*)    7z x -y -bso0 -bsp0 -o"$d" "$f" && return 0 ;;
    1f8b*|425a68*|fd377a585a00*|28b52ffd*) tar -xf "$f" -C "$d" && return 0 ;;
    *)                tar -xf "$f" -C "$d" 2>/dev/null && return 0 ;;
  esac
  say "extractor utama gagal, coba cadangan..."
  7z x -y -bso0 -bsp0 -o"$d" "$f" 2>/dev/null && return 0
  ensure_bsdtar
  bsdtar -xf "$f" -C "$d" 2>/dev/null && return 0
  unzip -q -o "$f" -d "$d" 2>/dev/null && return 0
  return 1
}

has_project() {
  find "$SRC" -maxdepth 5 \( -name node_modules -o -name .git -o -name build \) -prune -o -type f \
    \( -name gradlew -o -name 'settings.gradle' -o -name 'settings.gradle.kts' -o -name 'build.gradle' \
       -o -name 'build.gradle.kts' -o -name pubspec.yaml \) -print -quit | grep -q .
}

find_inner_archive() {
  find "$SRC" -maxdepth 3 -type f \( -iname '*.zip' -o -iname '*.7z' -o -iname '*.rar' -o -iname '*.tar' \
    -o -iname '*.tgz' -o -iname '*.tar.gz' -o -iname '*.tar.bz2' -o -iname '*.tar.xz' -o -iname '*.tar.zst' \) \
    -not -path '*/node_modules/*' -not -path '*/gradle/wrapper/*' | head -1
}

# ───────── ambil sumber ─────────
case "${KIND:-file}" in
  file)
    [ -f "$SOURCE" ] || die "File sumber nggak ada di repo: $SOURCE"
    say "Sumber: file upload ($(du -h "$SOURCE" | cut -f1))"
    cp "$SOURCE" "$RAW/input"
    ;;
  url)
    url="$SOURCE"
    say "Sumber: link langsung"
    case "$url" in
      *dropbox.com/*) url=$(echo "$url" | sed -E 's/[?&]dl=0/?dl=1/; t; s/$/?dl=1/') ;;
      *github.com/*/blob/*) url=$(echo "$url" | sed -E 's#github.com/(.*)/blob/#raw.githubusercontent.com/\1/#') ;;
    esac
    case "$url" in
      *drive.google.com/*|*docs.google.com/*)
        say "Google Drive → gdown"
        pip install -q gdown >/dev/null 2>&1 || pip3 install -q gdown
        gdown --fuzzy "$url" -O "$RAW/input" || die "Gagal unduh dari Google Drive (pastikan link 'Anyone with the link')."
        ;;
      *)
        curl -fL --retry 3 --retry-delay 3 --connect-timeout 30 --max-time 1200 -A "Mozilla/5.0" \
          -o "$RAW/input" "$url" || die "Gagal unduh link. Pastikan link langsung ke file (bukan halaman web)."
        ;;
    esac
    if head -c 300 "$RAW/input" | grep -qiE '<(!doctype html|html)'; then
      die "Link itu halaman web, bukan file arsip. Pakai link unduhan langsung."
    fi
    ;;
  git)
    say "Sumber: git clone"
    export GIT_TERMINAL_PROMPT=0
    args=(--depth 1 --recurse-submodules --shallow-submodules)
    [ -n "${BRANCH:-}" ] && args+=(--branch "$BRANCH")
    git clone "${args[@]}" "$SOURCE" "$SRC" || die "git clone gagal. Repo private? Kirim sebagai ZIP atau link GitHub (pakai login bot)."
    ;;
  *) die "KIND nggak dikenal: ${KIND:-}" ;;
esac

# ───────── ekstrak ─────────
if [ "${KIND:-file}" != "git" ]; then
  [ -s "$RAW/input" ] || die "File kosong."
  say "Ekstrak arsip (magic: $(magic "$RAW/input"))"
  extract "$RAW/input" "$SRC" || die "Format arsip nggak dikenali / rusak / berpassword."
fi

# buang sampah macOS/Windows
find "$SRC" -name '__MACOSX' -prune -exec rm -rf {} + 2>/dev/null || true
find "$SRC" -name '.DS_Store' -delete 2>/dev/null || true

# arsip di dalam arsip (maks 3 lapis)
for _ in 1 2 3; do
  has_project && break
  inner=$(find_inner_archive || true)
  [ -z "$inner" ] && break
  say "Ketemu arsip di dalam: ${inner#"$SRC"/}"
  dest="${inner%.*}_x"
  if extract "$inner" "$dest"; then rm -f "$inner"; else break; fi
done

has_project || die "Bukan project Android/Flutter: nggak ada gradlew, settings.gradle, build.gradle, atau pubspec.yaml di dalam arsip."

say "Source siap:"
ls -la "$SRC" | head -30
du -sh "$SRC"
