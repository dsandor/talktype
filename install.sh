#!/usr/bin/env bash
# TalkType installer — builds the app, downloads a speech model, starts it at login.
#
#   ./install.sh                  # Parakeet TDT v2 (English, fastest + most accurate)
#   ./install.sh parakeet-v3      # Parakeet TDT v3 (25 European languages)
#   ./install.sh whisper-turbo    # Whisper large-v3-turbo (99 languages, slower)
#
# Optional env: SIGN_IDENTITY="Apple Development: You (XXXX)" keeps permissions across rebuilds.
set -euo pipefail

MODEL="${1:-${TALKTYPE_MODEL:-parakeet-v2}}"
APP_NAME="TalkType"
BUNDLE_ID="com.talktype.app"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
APP_DIR="$HOME/Applications/$APP_NAME.app"
SUPPORT="$HOME/Library/Application Support/TalkType"
AGENT="$HOME/Library/LaunchAgents/$BUNDLE_ID.plist"
ROOT="$(cd "$(dirname "$0")" && pwd)"

say() { printf "\033[1;34m==>\033[0m %s\n" "$*"; }
die() { printf "\033[1;31merror:\033[0m %s\n" "$*" >&2; exit 1; }

[[ "$(uname)" == "Darwin" ]] || die "TalkType is macOS-only."
case "$(uname -m)" in
  arm64)  LIBARCH=aarch64-apple-darwin ;;
  x86_64) LIBARCH=x86_64-apple-darwin ;;
  *) die "Unsupported CPU: $(uname -m)" ;;
esac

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

# -------------------------------------------------------------------- build
say "Building TalkType"
cd "$ROOT"
go mod tidy
CGO_ENABLED=1 go build -trimpath -ldflags "-s -w" -o build/talktype .
VERSION="$(./build/talktype -version | awk '{print $2}')"

LIBDIR="$(go list -m -f '{{.Dir}}' github.com/k2-fsa/sherpa-onnx-go-macos)/lib/$LIBARCH"
STAGE="$ROOT/build/$APP_NAME.app"
rm -rf "$STAGE"
mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Frameworks"
cp build/talktype "$STAGE/Contents/MacOS/talktype"
cp "$LIBDIR/libsherpa-onnx-c-api.dylib" "$LIBDIR/libonnxruntime.dylib" "$STAGE/Contents/Frameworks/"
chmod -R u+w "$STAGE"

# Point the binary at the bundled dylibs instead of the Go module cache.
BIN="$STAGE/Contents/MacOS/talktype"
otool -l "$BIN" | awk '/LC_RPATH/{getline; getline; print $2}' | while read -r rp; do
  install_name_tool -delete_rpath "$rp" "$BIN" 2>/dev/null || true
done
install_name_tool -add_rpath "@executable_path/../Frameworks" "$BIN"

cat > "$STAGE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>talktype</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>11.0</string>
  <key>LSUIElement</key><true/>
  <key>NSMicrophoneUsageDescription</key>
  <string>TalkType listens only while you hold the hotkey and turns your speech into text on this Mac.</string>
</dict>
</plist>
PLIST

say "Signing (identity: $SIGN_IDENTITY)"
codesign --force --sign "$SIGN_IDENTITY" "$STAGE/Contents/Frameworks/"*.dylib
codesign --force --sign "$SIGN_IDENTITY" --identifier "$BUNDLE_ID" "$STAGE"

# ------------------------------------------------------------------ install
say "Installing to $APP_DIR"
launchctl bootout "gui/$(id -u)/$BUNDLE_ID" >/dev/null 2>&1 || true
pkill -x talktype >/dev/null 2>&1 || true
if [[ -d "$APP_DIR" && "$SIGN_IDENTITY" == "-" ]]; then
  # Ad-hoc signatures change every build, so old grants go stale. Reset them for a clean prompt.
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
  # Keep only the int8 weights when present (they're what TalkType loads).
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

$(printf "\033[1;32m✓ TalkType installed and running\033[0m") (mic icon in the menu bar)

First run only — macOS will ask for three permissions. Allow all of them:
  • Microphone
  • Input Monitoring   (to see the push-to-talk key)
  • Accessibility      (to type into the focused app)
Then quit TalkType from its menu bar icon and run:  open -a TalkType

Use it: hold Right Option, speak, release. Double-tap for hands-free; tap to stop.
Config: $SUPPORT/config.json    Log: ~/Library/Logs/TalkType.log
EOF
