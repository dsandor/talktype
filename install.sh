#!/usr/bin/env bash
# TalkType installer — packages the app, downloads a speech model, starts it at login.
#
#   ./install.sh                  # Parakeet TDT v2 (English, fastest + most accurate)
#   ./install.sh parakeet-v3      # Parakeet TDT v3 (25 European languages)
#   ./install.sh whisper-turbo    # Whisper large-v3-turbo (99 languages, slower)
#
# Optional env:
#   SIGN_IDENTITY="Developer ID Application: …"  # default: Developer ID if present, else ad-hoc
#   TALKTYPE_MODEL=parakeet-v2
set -euo pipefail

MODEL="${1:-${TALKTYPE_MODEL:-parakeet-v2}}"
APP_NAME="TalkType"
BUNDLE_ID="com.talktype.app"
APP_DIR="$HOME/Applications/$APP_NAME.app"
SUPPORT="$HOME/Library/Application Support/TalkType"
AGENT="$HOME/Library/LaunchAgents/$BUNDLE_ID.plist"
ROOT="$(cd "$(dirname "$0")" && pwd)"
STAGE="$ROOT/build/$APP_NAME.app"

say() { printf "\033[1;34m==>\033[0m %s\n" "$*"; }
die() { printf "\033[1;31merror:\033[0m %s\n" "$*" >&2; exit 1; }

[[ "$(uname)" == "Darwin" ]] || die "TalkType is macOS-only."

case "$MODEL" in
  parakeet-v2)   ENGINE=parakeet; TARBALL=sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8 ;;
  parakeet-v3)   ENGINE=parakeet; TARBALL=sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8 ;;
  whisper-turbo) ENGINE=whisper;  TARBALL=sherpa-onnx-whisper-turbo ;;
  *) die "Unknown model '$MODEL'. Use parakeet-v2, parakeet-v3 or whisper-turbo." ;;
esac

# ---------------------------------------------------------------- toolchain
if ! xcode-select -p >/dev/null 2>&1; then
  xcode-select --install >/dev/null 2>&1 || true
  die "Xcode Command Line Tools are required. Finish the dialog that just opened, then re-run."
fi
if ! command -v go >/dev/null 2>&1; then
  command -v brew >/dev/null 2>&1 || die "Go not found. Install it from https://go.dev/dl (or Homebrew), then re-run."
  say "Installing Go with Homebrew"
  brew install go
fi
command -v python3 >/dev/null 2>&1 || die "python3 is required"

# -------------------------------------------------------------------- package
say "Building TalkType"
cd "$ROOT"
PKG_ARGS=()
if [[ -n "${SIGN_IDENTITY:-}" ]]; then
  if [[ "$SIGN_IDENTITY" == "-" ]]; then
    PKG_ARGS+=(--no-sign)
  else
    PKG_ARGS+=(--identity "$SIGN_IDENTITY")
  fi
elif ! security find-identity -v -p codesigning 2>/dev/null | grep -q "Developer ID Application: DevSQL, LLC"; then
  PKG_ARGS+=(--no-sign)
fi
python3 scripts/package_mac.py "${PKG_ARGS[@]}"
[[ -d "$STAGE" ]] || die "package failed: $STAGE missing"
VERSION="$("$STAGE/Contents/MacOS/talktype" -version | awk '{print $2}')"

# ------------------------------------------------------------------ install
say "Installing to $APP_DIR"
launchctl bootout "gui/$(id -u)/$BUNDLE_ID" >/dev/null 2>&1 || true
pkill -x talktype >/dev/null 2>&1 || true
# Ad-hoc signatures change every build, so old grants go stale.
if codesign -dv "$STAGE" 2>&1 | grep -q 'Signature=adhoc'; then
  tccutil reset Accessibility "$BUNDLE_ID" >/dev/null 2>&1 || true
  tccutil reset ListenEvent "$BUNDLE_ID" >/dev/null 2>&1 || true
fi
mkdir -p "$HOME/Applications"
rm -rf "$APP_DIR"
cp -R "$STAGE" "$APP_DIR"

# -------------------------------------------------------------------- model
MODEL_DIR="$SUPPORT/models/$MODEL"
if [[ ! -f "$MODEL_DIR/.complete" ]]; then
  say "Downloading $MODEL model (one time, several hundred MB)"
  mkdir -p "$SUPPORT/models"
  TMP="$(mktemp -d)"
  trap 'rm -rf "$TMP"' EXIT
  curl -fL --progress-bar \
    "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/$TARBALL.tar.bz2" \
    | tar -xj -C "$TMP"
  rm -rf "$MODEL_DIR"
  mv "$TMP/$TARBALL" "$MODEL_DIR"
  rm -rf "$MODEL_DIR/test_wavs"
  if compgen -G "$MODEL_DIR/*int8*.onnx" >/dev/null; then
    find "$MODEL_DIR" -maxdepth 1 \( -name '*.onnx' -o -name '*.weights' \) ! -name '*int8*' -delete
  fi
  touch "$MODEL_DIR/.complete"
fi
"$APP_DIR/Contents/MacOS/talktype" -engine "$ENGINE" -model-dir "$MODEL_DIR" -save >/dev/null

# ------------------------------------------------------------ launch at login
mkdir -p "$(dirname "$AGENT")"
cat > "$AGENT" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$BUNDLE_ID</string>
  <key>ProgramArguments</key>
  <array><string>/usr/bin/open</string><string>-g</string><string>-a</string><string>$APP_DIR</string></array>
  <key>RunAtLoad</key><true/>
</dict>
</plist>
PLIST
launchctl bootstrap "gui/$(id -u)" "$AGENT" 2>/dev/null || open -g -a "$APP_DIR"

cat <<EOF

$(printf "\033[1;32m✓ TalkType $VERSION installed and running\033[0m") (mic icon in the menu bar)

First run only — macOS will ask for three permissions. Allow all of them:
  • Microphone
  • Input Monitoring              (push-to-talk key)
  • Device Control and Data Access  (insert text; under Privacy, not the Accessibility pane)
Then quit TalkType from its menu bar icon and run:  open -a TalkType

Use it: hold Right Option, speak, release. Double-tap for hands-free; tap to stop.
Menu bar → Settings… for permissions and hotkey.
Config: $SUPPORT/config.json    Log: ~/Library/Logs/TalkType.log
EOF
