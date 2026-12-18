#!/usr/bin/env python3
"""Build, sign, and optionally notarize TalkType for macOS distribution.

Usage:
  python3 scripts/package_mac.py                  # Developer ID sign + notarize if profile exists
  python3 scripts/package_mac.py --no-sign        # local/dev ad-hoc package only
  python3 scripts/package_mac.py --version 0.2.0  # override version (default: main.go or $VERSION)

Output under build/:
  TalkType.app
  TalkType-<version>-macos.dmg
  TalkType-<version>-macos.zip
  release.json

Signing uses the Developer ID cert already on this Mac (same team as OFGSS).
Notarization uses a keychain profile (no secrets in the repo):

  xcrun notarytool store-credentials talktype-notary \\
    --apple-id <Apple ID> --team-id H9EXSXW38W \\
    --password <app-specific password from account.apple.com>

Falls back to profile name ofgss-notary if talktype-notary is missing.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import platform
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BUILD = ROOT / "build"
APP_NAME = "TalkType"
BUNDLE_ID = "com.talktype.app"
APP = BUILD / f"{APP_NAME}.app"
ENTITLEMENTS = ROOT / "scripts" / "entitlements.plist"

# Public identity string (certificate lives in the Mac keychain, not in git).
IDENTITY = "Developer ID Application: DevSQL, LLC (H9EXSXW38W)"
NOTARY_PROFILES = ("talktype-notary", "ofgss-notary")

README = """TalkType — push-to-talk dictation for macOS

INSTALL
  Drag TalkType into Applications, then open it from Applications
  (or Spotlight).

FIRST RUN — grant these in System Settings → Privacy & Security:
  • Microphone
  • Input Monitoring
  • Accessibility
  Then quit TalkType from the menu bar and open it again.

USE
  Hold Right Option (configurable in Settings…), speak, release.
  Double-tap for hands-free; tap once more to finish.

  Menu bar → Settings… for permissions status and hotkey.

Models download on first install via ./install.sh (or see the README).
This disk image is the app only.

https://github.com/dsandor/talktype
"""


def run(cmd, **kw):
    print("+", " ".join(str(c) for c in cmd), flush=True)
    return subprocess.run(cmd, check=True, **kw)


def run_ok(cmd) -> bool:
    return subprocess.run(cmd, capture_output=True).returncode == 0


def die(msg: str) -> None:
    print(f"error: {msg}", file=sys.stderr)
    sys.exit(1)


def lib_arch() -> str:
    m = platform.machine()
    if m == "arm64":
        return "aarch64-apple-darwin"
    if m == "x86_64":
        return "x86_64-apple-darwin"
    die(f"unsupported CPU: {m}")


def read_default_version() -> str:
    text = (ROOT / "main.go").read_text()
    m = re.search(r'var version = "([^"]+)"', text)
    if not m:
        die("could not find var version in main.go")
    return m.group(1)


def resolve_version(cli: str | None) -> str:
    v = (cli or os.environ.get("VERSION") or read_default_version()).strip()
    if v.startswith("v"):
        v = v[1:]
    if not re.fullmatch(r"\d+\.\d+\.\d+[-\w.]*", v):
        die(f"invalid version {v!r} (want semver like 0.1.0)")
    return v


def notary_profile(preferred: str | None) -> str | None:
    candidates = []
    if preferred:
        candidates.append(preferred)
    candidates.extend(NOTARY_PROFILES)
    seen = set()
    for name in candidates:
        if name in seen:
            continue
        seen.add(name)
        if run_ok(["xcrun", "notarytool", "history", "--keychain-profile", name]):
            return name
    return None


def build_app(version: str) -> None:
    if not shutil.which("go"):
        die("go not found on PATH")
    if not run_ok(["xcode-select", "-p"]):
        die("Xcode Command Line Tools required")

    BUILD.mkdir(parents=True, exist_ok=True)
    if APP.exists():
        shutil.rmtree(APP)

    ldflags = f"-s -w -X main.version={version}"
    run(
        ["go", "build", "-trimpath", f"-ldflags={ldflags}", "-o", str(BUILD / "talktype"), "."],
        cwd=ROOT,
        env={**os.environ, "CGO_ENABLED": "1"},
    )

    out = subprocess.check_output([str(BUILD / "talktype"), "-version"], text=True).strip()
    if version not in out:
        die(f"binary version mismatch: got {out!r}, expected {version}")

    libdir = subprocess.check_output(
        ["go", "list", "-m", "-f", "{{.Dir}}", "github.com/k2-fsa/sherpa-onnx-go-macos"],
        cwd=ROOT,
        text=True,
    ).strip()
    libdir = Path(libdir) / "lib" / lib_arch()
    for name in ("libsherpa-onnx-c-api.dylib", "libonnxruntime.dylib"):
        if not (libdir / name).is_file():
            die(f"missing {libdir / name}")

    macos = APP / "Contents" / "MacOS"
    frameworks = APP / "Contents" / "Frameworks"
    macos.mkdir(parents=True)
    frameworks.mkdir(parents=True)
    shutil.copy2(BUILD / "talktype", macos / "talktype")
    for name in ("libsherpa-onnx-c-api.dylib", "libonnxruntime.dylib"):
        shutil.copy2(libdir / name, frameworks / name)
    # ensure writable for codesign / install_name_tool
    for p in APP.rglob("*"):
        if p.is_file():
            p.chmod(p.stat().st_mode | 0o200)

    bin_path = macos / "talktype"
    rpaths = subprocess.check_output(["otool", "-l", str(bin_path)], text=True)
    # delete existing rpaths then add bundle-relative one
    lines = rpaths.splitlines()
    for i, line in enumerate(lines):
        if "path " in line and i > 0 and "LC_RPATH" in lines[i - 2]:
            path = line.strip().split()[1]
            subprocess.run(
                ["install_name_tool", "-delete_rpath", path, str(bin_path)],
                check=False,
                capture_output=True,
            )
    run(["install_name_tool", "-add_rpath", "@executable_path/../Frameworks", str(bin_path)])

    plist = f"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>talktype</string>
  <key>CFBundleIdentifier</key><string>{BUNDLE_ID}</string>
  <key>CFBundleName</key><string>{APP_NAME}</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>{version}</string>
  <key>CFBundleVersion</key><string>{version}</string>
  <key>LSMinimumSystemVersion</key><string>11.0</string>
  <key>LSUIElement</key><true/>
  <key>NSMicrophoneUsageDescription</key>
  <string>TalkType listens only while you hold the hotkey and turns your speech into text on this Mac.</string>
</dict>
</plist>
"""
    (APP / "Contents" / "Info.plist").write_text(plist)


def sign_app(identity: str) -> None:
    if not ENTITLEMENTS.is_file():
        die(f"missing {ENTITLEMENTS}")
    dylibs = sorted((APP / "Contents" / "Frameworks").glob("*.dylib"))
    for dylib in dylibs:
        run(
            [
                "codesign",
                "--force",
                "--options",
                "runtime",
                "--timestamp",
                "--sign",
                identity,
                str(dylib),
            ]
        )
    run(
        [
            "codesign",
            "--force",
            "--options",
            "runtime",
            "--timestamp",
            "--entitlements",
            str(ENTITLEMENTS),
            "--sign",
            identity,
            "--identifier",
            BUNDLE_ID,
            str(APP),
        ]
    )
    run(["codesign", "--verify", "--deep", "--strict", str(APP)])


def adhoc_sign() -> None:
    for dylib in (APP / "Contents" / "Frameworks").glob("*.dylib"):
        run(["codesign", "--force", "--sign", "-", str(dylib)])
    run(["codesign", "--force", "--sign", "-", "--identifier", BUNDLE_ID, str(APP)])


def make_zip(version: str) -> Path:
    zip_path = BUILD / f"TalkType-{version}-macos.zip"
    zip_path.unlink(missing_ok=True)
    # ditto preserves extended attributes / signatures better than zip
    run(["ditto", "-c", "-k", "--keepParent", str(APP), str(zip_path)])
    return zip_path


def make_dmg(version: str) -> Path:
    dmg = BUILD / f"TalkType-{version}-macos.dmg"
    dmg.unlink(missing_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        stage = Path(tmp) / "stage"
        stage.mkdir()
        run(["ditto", str(APP), str(stage / APP.name)])
        (stage / "Applications").symlink_to("/Applications")
        (stage / "READ ME FIRST.txt").write_text(README)
        used = sum(f.lstat().st_size for f in stage.rglob("*") if not f.is_symlink() and f.is_file())
        size_mb = max(int(used / 1e6 * 1.3) + 20, 40)
        run(
            [
                "hdiutil",
                "create",
                "-volname",
                "TalkType",
                "-srcfolder",
                str(stage),
                "-fs",
                "HFS+",
                "-size",
                f"{size_mb}m",
                "-ov",
                "-format",
                "UDZO",
                str(dmg),
            ]
        )
    return dmg


def notarize(path: Path, profile: str) -> None:
    run(
        [
            "xcrun",
            "notarytool",
            "submit",
            str(path),
            "--keychain-profile",
            profile,
            "--wait",
        ]
    )
    run(["xcrun", "stapler", "staple", str(path)])


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--version", help="version string (default: main.go / $VERSION)")
    ap.add_argument("--no-sign", action="store_true", help="ad-hoc sign only (dev/CI compile check)")
    ap.add_argument("--identity", default=IDENTITY, help="Developer ID Application identity")
    ap.add_argument(
        "--notary-profile",
        default=None,
        help="notarytool keychain profile (default: talktype-notary, then ofgss-notary)",
    )
    ap.add_argument(
        "--require-notarize",
        action="store_true",
        help="fail if notarization credentials are missing (use on release)",
    )
    args = ap.parse_args()

    if platform.system() != "Darwin":
        die("macOS only")

    version = resolve_version(args.version)
    print(f"==> packaging TalkType {version}")
    os.chdir(ROOT)
    # ensure modules present
    run(["go", "mod", "download"], cwd=ROOT)
    build_app(version)

    signed = not args.no_sign
    notarized = False
    profile = None

    if signed:
        if not run_ok(["security", "find-identity", "-v", "-p", "codesigning"]):
            die("no codesigning identities in keychain")
        # verify identity is present
        ids = subprocess.check_output(["security", "find-identity", "-v", "-p", "codesigning"], text=True)
        if args.identity not in ids:
            die(f"identity not found in keychain: {args.identity}")
        sign_app(args.identity)
        profile = notary_profile(args.notary_profile)
        if not profile and args.require_notarize:
            die(
                "no notarytool keychain profile found. Create one once:\n"
                "  xcrun notarytool store-credentials talktype-notary "
                "--apple-id <id> --team-id H9EXSXW38W --password <app-specific-password>"
            )
    else:
        adhoc_sign()

    zip_path = make_zip(version)
    dmg = make_dmg(version)

    if signed:
        run(["codesign", "--force", "--timestamp", "--sign", args.identity, str(dmg)])

    if signed and profile:
        # Prefer notarizing the DMG (what users download). Also staple the app inside via zip path if needed.
        print(f"==> notarizing with profile {profile}")
        notarize(dmg, profile)
        # Re-zip stapled app: staple the app bundle from the notarized dmg is awkward;
        # submit the zip too so Gatekeeper accepts .app from zip, then staple zip is N/A —
        # staple works on dmg/pkg/app. Extract isn't needed; submit zip and staple app.
        run(
            [
                "xcrun",
                "notarytool",
                "submit",
                str(zip_path),
                "--keychain-profile",
                profile,
                "--wait",
            ]
        )
        # Staple the .app then rebuild zip so both artifacts are Gatekeeper-clean.
        run(["xcrun", "stapler", "staple", str(APP)])
        zip_path.unlink(missing_ok=True)
        zip_path = make_zip(version)
        notarized = True
        run(
            [
                "spctl",
                "-a",
                "-vv",
                "-t",
                "open",
                "--context",
                "context:primary-signature",
                str(dmg),
            ]
        )
    elif signed:
        print(
            f"\nSigned but NOT notarized: no keychain profile among {NOTARY_PROFILES}.\n"
            "See script docstring for store-credentials.",
            flush=True,
        )

    meta = {
        "name": APP_NAME,
        "version": version,
        "bundle_id": BUNDLE_ID,
        "dmg": dmg.name,
        "zip": zip_path.name,
        "dmg_sha256": hashlib.sha256(dmg.read_bytes()).hexdigest(),
        "zip_sha256": hashlib.sha256(zip_path.read_bytes()).hexdigest(),
        "size_mb": round(dmg.stat().st_size / 1e6, 2),
        "signed": signed,
        "notarized": notarized,
        "identity": args.identity if signed else "-",
        "arch": platform.machine(),
    }
    (BUILD / "release.json").write_text(json.dumps(meta, indent=2) + "\n")
    print(json.dumps(meta, indent=2))
    print(f"\n==> ready: {dmg}  and  {zip_path}")


if __name__ == "__main__":
    main()
