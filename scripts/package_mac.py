#!/usr/bin/env python3
"""Build, sign, and optionally notarize TalkType for macOS distribution.

Usage:
  python3 scripts/package_mac.py                  # local: keychain identity + notary profile
  python3 scripts/package_mac.py --no-sign        # ad-hoc only (CI compile check)
  python3 scripts/package_mac.py --version 0.2.0
  python3 scripts/package_mac.py --ci             # GitHub Actions: secrets via env (see below)

Output under build/:
  TalkType.app
  TalkType-<version>-macos.dmg
  TalkType-<version>-macos.zip
  release.json

Local signing identity (public name; cert stays in keychain):
  Developer ID Application: DevSQL, LLC (H9EXSXW38W)

CI secrets (GitHub Actions secrets — never commit these):
  MACOS_P12_BASE64       base64 of Developer ID Application .p12
  MACOS_P12_PASSWORD     .p12 password
  APPLE_API_KEY_P8       App Store Connect API key (.p8 PEM body)
  APPLE_API_KEY_ID       key id (e.g. KCT4ZPMXKB)
  APPLE_API_ISSUER_ID    issuer UUID
"""
from __future__ import annotations

import argparse
import base64
import hashlib
import json
import os
import platform
import re
import secrets as pysecrets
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

IDENTITY = "Developer ID Application: DevSQL, LLC (H9EXSXW38W)"
NOTARY_PROFILES = ("talktype-notary", "ofgss-notary")

README = """TalkType — push-to-talk dictation for macOS

INSTALL
  Drag TalkType into Applications, then open it from Applications
  (or Spotlight).

FIRST RUN — grant these in System Settings → Privacy:
  • Microphone
  • Input Monitoring
  • Device Control and Data Access
    (not the top-level Accessibility pane — that is VoiceOver etc.)
  Then quit TalkType from the menu bar and open it again.

USE
  Hold Right Option (configurable in Settings…), speak, release.
  Double-tap for hands-free; tap once more to finish.

  Menu bar → Settings… for permissions status and hotkey.

On first launch the default speech model downloads automatically
(progress in the menu bar). Pick another model any time in Settings.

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
    for p in APP.rglob("*"):
        if p.is_file():
            p.chmod(p.stat().st_mode | 0o200)

    bin_path = macos / "talktype"
    rpaths = subprocess.check_output(["otool", "-l", str(bin_path)], text=True)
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


def sign_app(identity: str, keychain: str | None = None) -> None:
    if not ENTITLEMENTS.is_file():
        die(f"missing {ENTITLEMENTS}")
    kc = ["--keychain", keychain] if keychain else []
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
                *kc,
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
            *kc,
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


def notarize_with_profile(path: Path, profile: str) -> None:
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


def notarize_with_api_key(path: Path, key_path: Path, key_id: str, issuer: str, staple: bool = True) -> None:
    run(
        [
            "xcrun",
            "notarytool",
            "submit",
            str(path),
            "--key",
            str(key_path),
            "--key-id",
            key_id,
            "--issuer",
            issuer,
            "--wait",
        ]
    )
    # stapler only works on .app / .dmg / .pkg — not zip
    if staple and path.suffix.lower() in {".app", ".dmg", ".pkg"}:
        run(["xcrun", "stapler", "staple", str(path)])
    elif path.is_dir() and path.suffix == ".app":
        run(["xcrun", "stapler", "staple", str(path)])


class CIKeychain:
    """Import Developer ID .p12 into a throwaway keychain for GitHub-hosted runners."""

    def __init__(self, p12_b64: str, password: str):
        self.p12_b64 = p12_b64
        self.password = password
        self.tmp: Path | None = None
        self.path: str | None = None
        self.identity = IDENTITY
        self._kc_pass = pysecrets.token_hex(24)
        self._orig: list[str] = []
        self._created = False

    def __enter__(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="talktype-sign-"))
        os.chmod(self.tmp, 0o700)
        self.path = str(self.tmp / "build.keychain-db")
        listing = subprocess.check_output(["security", "list-keychains", "-d", "user"], text=True)
        self._orig = re.findall(r'"([^"]+)"', listing)
        run(["security", "create-keychain", "-p", self._kc_pass, self.path])
        self._created = True
        run(["security", "set-keychain-settings", "-lut", "21600", self.path])
        run(["security", "unlock-keychain", "-p", self._kc_pass, self.path])
        p12_path = self.tmp / "cert.p12"
        p12_path.write_bytes(base64.b64decode(self.p12_b64))
        run(
            [
                "security",
                "import",
                str(p12_path),
                "-k",
                self.path,
                "-P",
                self.password,
                "-f",
                "pkcs12",
                "-T",
                "/usr/bin/codesign",
                "-T",
                "/usr/bin/security",
            ]
        )
        p12_path.unlink(missing_ok=True)
        run(
            [
                "security",
                "set-key-partition-list",
                "-S",
                "apple-tool:,apple:,codesign:",
                "-s",
                "-k",
                self._kc_pass,
                self.path,
            ]
        )
        run(["security", "list-keychains", "-d", "user", "-s", self.path, *self._orig])
        ids = subprocess.check_output(["security", "find-identity", "-v", "-p", "codesigning", self.path], text=True)
        if "Developer ID Application:" not in ids:
            die("no Developer ID Application identity after importing MACOS_P12_BASE64")
        # Prefer DevSQL identity string if present
        m = re.search(r'"(Developer ID Application: [^"]+)"', ids)
        if m:
            self.identity = m.group(1)
        return self

    def __exit__(self, *exc):
        try:
            if self._orig:
                subprocess.run(
                    ["security", "list-keychains", "-d", "user", "-s", *self._orig],
                    capture_output=True,
                )
        except Exception:
            pass
        try:
            if self._created and self.path:
                subprocess.run(["security", "delete-keychain", self.path], capture_output=True)
        except Exception:
            pass
        if self.tmp:
            shutil.rmtree(self.tmp, ignore_errors=True)
        return False


def ci_env() -> dict[str, str]:
    need = (
        "MACOS_P12_BASE64",
        "MACOS_P12_PASSWORD",
        "APPLE_API_KEY_P8",
        "APPLE_API_KEY_ID",
        "APPLE_API_ISSUER_ID",
    )
    vals = {k: os.environ.get(k, "").strip() for k in need}
    # password may intentionally have spaces; don't strip it beyond ends
    vals["MACOS_P12_PASSWORD"] = os.environ.get("MACOS_P12_PASSWORD", "")
    missing = [k for k, v in vals.items() if not v]
    if missing:
        die("CI signing requires secrets: " + ", ".join(missing))
    # Normalize p8: allow raw PEM or base64 of PEM
    p8 = vals["APPLE_API_KEY_P8"]
    if "BEGIN PRIVATE KEY" not in p8:
        try:
            decoded = base64.b64decode(p8).decode()
            if "BEGIN PRIVATE KEY" in decoded:
                p8 = decoded
        except Exception:
            pass
    if "BEGIN PRIVATE KEY" not in p8:
        die("APPLE_API_KEY_P8 must be a PEM private key (or base64 of one)")
    vals["APPLE_API_KEY_P8"] = p8 if p8.endswith("\n") else p8 + "\n"
    return vals


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--version", help="version string (default: main.go / $VERSION)")
    ap.add_argument("--no-sign", action="store_true", help="ad-hoc sign only")
    ap.add_argument("--ci", action="store_true", help="sign+notarize using GitHub Actions secrets env vars")
    ap.add_argument("--identity", default=IDENTITY, help="Developer ID Application identity (local mode)")
    ap.add_argument("--notary-profile", default=None, help="notarytool keychain profile (local mode)")
    ap.add_argument(
        "--require-notarize",
        action="store_true",
        help="fail if notarization cannot run",
    )
    args = ap.parse_args()

    if platform.system() != "Darwin":
        die("macOS only")

    version = resolve_version(args.version)
    print(f"==> packaging TalkType {version}")
    os.chdir(ROOT)
    run(["go", "mod", "download"], cwd=ROOT)
    build_app(version)

    signed = False
    notarized = False
    identity_used = "-"
    keychain = None
    ci_kc = None
    api_key_path = None
    api_key_id = None
    api_issuer = None
    profile = None
    tmp_notary = None

    try:
        if args.no_sign:
            adhoc_sign()
        elif args.ci:
            env = ci_env()
            ci_kc = CIKeychain(env["MACOS_P12_BASE64"], env["MACOS_P12_PASSWORD"])
            ci_kc.__enter__()
            keychain = ci_kc.path
            identity_used = ci_kc.identity
            sign_app(identity_used, keychain=keychain)
            signed = True
            tmp_notary = Path(tempfile.mkdtemp(prefix="talktype-notary-"))
            os.chmod(tmp_notary, 0o700)
            api_key_path = tmp_notary / "AuthKey.p8"
            api_key_path.write_text(env["APPLE_API_KEY_P8"])
            api_key_id = env["APPLE_API_KEY_ID"]
            api_issuer = env["APPLE_API_ISSUER_ID"]
        else:
            if not run_ok(["security", "find-identity", "-v", "-p", "codesigning"]):
                die("no codesigning identities in keychain")
            ids = subprocess.check_output(["security", "find-identity", "-v", "-p", "codesigning"], text=True)
            if args.identity not in ids:
                die(f"identity not found in keychain: {args.identity}")
            identity_used = args.identity
            sign_app(identity_used)
            signed = True
            profile = notary_profile(args.notary_profile)
            if not profile and args.require_notarize:
                die(
                    "no notarytool keychain profile found. Create one once:\n"
                    "  xcrun notarytool store-credentials talktype-notary "
                    "--apple-id <id> --team-id H9EXSXW38W --password <app-specific-password>\n"
                    "Or use --ci with GitHub Actions secrets."
                )

        zip_path = make_zip(version)
        dmg = make_dmg(version)

        if signed:
            kc = ["--keychain", keychain] if keychain else []
            run(
                [
                    "codesign",
                    "--force",
                    "--timestamp",
                    "--sign",
                    identity_used,
                    *kc,
                    str(dmg),
                ]
            )

        if signed and (api_key_path or profile):
            print("==> notarizing", flush=True)
            if api_key_path:
                # Notarize the DMG (primary download) and staple it.
                notarize_with_api_key(dmg, api_key_path, api_key_id, api_issuer, staple=True)
                # Also submit the app bundle path via a fresh zip so Gatekeeper can look up the ticket;
                # staple the .app, then rebuild the zip (zips themselves cannot be stapled).
                notarize_with_api_key(zip_path, api_key_path, api_key_id, api_issuer, staple=False)
            else:
                notarize_with_profile(dmg, profile)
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
        elif signed and args.require_notarize:
            die("notarization required but no credentials available")
        elif signed:
            print(
                f"\nSigned but NOT notarized: no keychain profile among {NOTARY_PROFILES} "
                "and not running with --ci.",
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
            "identity": identity_used if signed else "-",
            "arch": platform.machine(),
        }
        (BUILD / "release.json").write_text(json.dumps(meta, indent=2) + "\n")
        print(json.dumps(meta, indent=2))
        print(f"\n==> ready: {dmg}  and  {zip_path}")
    finally:
        if ci_kc is not None:
            ci_kc.__exit__(None, None, None)
        if tmp_notary is not None:
            shutil.rmtree(tmp_notary, ignore_errors=True)


if __name__ == "__main__":
    main()
