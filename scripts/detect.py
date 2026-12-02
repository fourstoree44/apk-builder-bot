#!/usr/bin/env python3
"""Deteksi tipe project + root-nya + versi JDK + compileSdk yang dibutuhkan.

Output ke $GITHUB_OUTPUT dan $GITHUB_ENV (kalau ada), kalau nggak ya dicetak.
Argumen: [src_dir]   env: SUBDIR, JDK (auto|17|21)
"""
import os
import re
import sys

SRC = os.path.realpath(sys.argv[1] if len(sys.argv) > 1 else "/tmp/src")
SUBDIR = (os.environ.get("SUBDIR") or "").strip().strip("/")
JDK_IN = (os.environ.get("JDK") or "auto").strip()
SKIP = {"node_modules", ".git", "build", ".gradle", "Pods", ".idea", "__MACOSX", ".dart_tool"}
MAXDEPTH = 6


def fail(msg):
    print(f"::error::{msg}")
    sys.exit(1)


def walk(base):
    """yield (dirpath, files) sampai MAXDEPTH, lewati folder sampah."""
    base_depth = base.rstrip(os.sep).count(os.sep)
    for dp, dns, fns in os.walk(base):
        if dp.count(os.sep) - base_depth >= MAXDEPTH:
            dns[:] = []
        dns[:] = sorted(d for d in dns if d not in SKIP)
        yield dp, fns


def depth(p):
    return p.rstrip(os.sep).count(os.sep)


def read(p):
    try:
        with open(p, "r", encoding="utf-8", errors="ignore") as f:
            return f.read()
    except OSError:
        return ""


base = SRC
if SUBDIR:
    cand = os.path.realpath(os.path.join(SRC, SUBDIR))
    if not cand.startswith(SRC + os.sep) and cand != SRC:
        fail("Subfolder nggak valid.")
    if not os.path.isdir(cand):
        fail(f"Subfolder '{SUBDIR}' nggak ada di dalam arsip.")
    base = cand

pubspecs, settings, gradle_files, pkgs, apps = [], [], [], [], set()
for dp, fns in walk(base):
    for fn in fns:
        full = os.path.join(dp, fn)
        if fn == "pubspec.yaml":
            if re.search(r"^flutter:", read(full), re.M):
                pubspecs.append(dp)
        elif fn in ("settings.gradle", "settings.gradle.kts"):
            settings.append(dp)
        elif fn in ("build.gradle", "build.gradle.kts"):
            gradle_files.append(full)
            if re.search(r"com\.android\.application|android\.application|apply plugin:\s*['\"]com\.android\.application", read(full)):
                apps.add(dp)
        elif fn == "package.json":
            pkgs.append(dp)


def shallowest(paths):
    return sorted(set(paths), key=lambda p: (depth(p), p))[0] if paths else None


kind = project = node_dir = None

# 1) Flutter
fl = shallowest(pubspecs)
if fl:
    kind, project, node_dir = "flutter", fl, fl

# 2) Node (Capacitor / React Native / Ionic): package.json + android/ gradle
if not kind:
    for pk in sorted(set(pkgs), key=lambda p: (depth(p), p)):
        a = os.path.join(pk, "android")
        if any(os.path.isfile(os.path.join(a, n)) for n in ("settings.gradle", "settings.gradle.kts")):
            kind, project, node_dir = "node", a, pk
            break

# 3) Gradle biasa — utamakan root yang punya modul com.android.application
if not kind:
    def has_app(root):
        return any(a == root or a.startswith(root + os.sep) for a in apps)

    with_app = [s for s in settings if has_app(s)]
    pick = shallowest(with_app) or shallowest(settings)
    if pick:
        kind, project = "gradle", pick
    elif apps:  # modul tunggal tanpa settings.gradle
        kind, project = "gradle", shallowest(apps)
    elif gradle_files:
        kind, project = "gradle", os.path.dirname(sorted(gradle_files, key=lambda p: (depth(p), p))[0])

if not kind:
    top = ", ".join(sorted(os.listdir(base))[:15])
    fail(f"Bukan project Android/Flutter. Isi arsip: {top}")

# ── JDK ──
jdk = JDK_IN if JDK_IN in ("17", "21") else "17"
if JDK_IN == "auto" and kind != "flutter":
    pat = re.compile(r"VERSION_21|jvmToolchain\(\s*21\s*\)|JavaLanguageVersion\.of\(\s*21\s*\)|jvmTarget\s*=\s*[\"']21[\"']")
    for dp, fns in walk(project):
        if any(pat.search(read(os.path.join(dp, f))) for f in fns if f.endswith((".gradle", ".kts", ".toml"))):
            jdk = "21"
            break
    else:
        toml = os.path.join(project, "gradle", "libs.versions.toml")
        if os.path.isfile(toml) and re.search(r"^\s*jvmTarget\s*=\s*[\"']21[\"']", read(toml), re.M):
            jdk = "21"

# ── compileSdk ──
sdk_pats = [
    re.compile(r"compileSdk(?:Version)?\s*[=(]?\s*['\"]?(\d{2,3})\b"),
    re.compile(r"compileSdk\s*\{[^}]*?release\(\s*(\d{2,3})", re.S),
    re.compile(r"compileSdk(?:Version)?\s*=\s*['\"](\d{2,3})['\"]"),
]
sdks = set()
for dp, fns in walk(project):
    for fn in fns:
        if fn.endswith((".gradle", ".kts", ".toml")):
            txt = read(os.path.join(dp, fn))
            for p in sdk_pats:
                sdks.update(int(m) for m in p.findall(txt))
sdks = sorted(s for s in sdks if 21 <= s <= 99)

out = {
    "kind": kind,
    "project_dir": project,
    "node_dir": node_dir or "",
    "jdk": jdk,
    "sdks": " ".join(str(s) for s in sdks),
}
for k, v in out.items():
    print(f"{k} = {v}")

go = os.environ.get("GITHUB_OUTPUT")
if go:
    with open(go, "a") as f:
        for k, v in out.items():
            f.write(f"{k}={v}\n")
ge = os.environ.get("GITHUB_ENV")
if ge:
    with open(ge, "a") as f:
        f.write(f"KIND_DETECTED={kind}\nPROJECT_DIR={project}\nNODE_DIR={node_dir or ''}\nSDK_LEVELS={' '.join(str(s) for s in sdks)}\n")
