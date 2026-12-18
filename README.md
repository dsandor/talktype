# TalkType

Push-to-talk dictation for macOS, written in Go. Hold a key, talk, let go. The text lands in whatever has focus: a browser text box, Slack, VS Code, Terminal or iTerm. Everything runs on your Mac, with no cloud and no API keys.

- **Speech engine:** NVIDIA **Parakeet TDT 0.6B** (int8 ONNX), run through [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx). On English it is more accurate than Whisper large-v3 and many times faster. A few seconds of speech usually transcribes in well under half a second on Apple Silicon. Whisper large-v3-turbo is available if you need a language Parakeet doesn't cover.
- **Push-to-talk:** a global key tap on Right Option (configurable). If you hold Option and press another key (for example ⌥E for an accent), TalkType cancels the dictation, so your normal shortcuts keep working.
- **Hands-free mode:** double-tap the key to keep listening. Tap it once more to transcribe.
- **Output:** pastes through the clipboard with ⌘V, then puts back what was on the clipboard before (images and files too). It works in terminals and CLIs. You can switch to `"output": "type"` to send synthetic keystrokes instead.
- **Menu bar icon:** a mic that turns red while recording, orange in hands-free mode, and a waveform while transcribing.
- **Floating indicator:** a small capsule under the menu bar shows live input levels while you talk and "Transcribing…" afterwards. Turn it off in Settings.
- **Model picker:** choose Parakeet v2, Parakeet v3 or Whisper turbo in Settings. A model you don't have yet downloads in the app, and the switch happens without a restart.

## Install

### From a GitHub Release (recommended)

1. Download **TalkType-*-macos.dmg** from [Releases](https://github.com/dsandor/talktype/releases)
2. Drag **TalkType** into Applications and open it
3. Grant **Microphone**, **Input Monitoring**, and **Device Control and Data Access** (menu bar → **Settings…**). In System Settings these live under **Privacy** — not the top-level Accessibility pane (that one is VoiceOver etc.).
4. Quit from the menu bar and open TalkType again
5. On first launch TalkType downloads the default speech model (Parakeet v2, several hundred MB). Progress shows in the menu bar and in the floating indicator. Pick a different model any time in **Settings…**

### From source

Requirements: macOS 11+, Xcode Command Line Tools, Go 1.22+, Python 3.

```bash
git clone https://github.com/dsandor/talktype.git && cd talktype
./install.sh
```

The installer builds and signs the app (Developer ID when that cert is in your keychain, otherwise ad-hoc), installs to `~/Applications/TalkType.app`, downloads the model, and sets login launch.

**First run:** allow the three permissions, then quit and reopen. Ad-hoc rebuilds reset TCC grants; Developer ID keeps them across updates.

## Releases (maintainers)

Releases build on **GitHub-hosted `macos-14`** runners: sign + notarize + publish DMG/ZIP. Apple credentials are **GitHub Actions secrets only** (never committed).

Required secrets (Settings → Secrets and variables → Actions):

| Secret | Contents |
|--------|----------|
| `MACOS_P12_BASE64` | `base64 -i DeveloperID.p12` |
| `MACOS_P12_PASSWORD` | `.p12` password |
| `APPLE_API_KEY_P8` | App Store Connect API key PEM (`.p8` file contents) |
| `APPLE_API_KEY_ID` | Key ID |
| `APPLE_API_ISSUER_ID` | Issuer UUID |

```bash
git tag v0.2.0
git push origin v0.2.0
# → Actions “Release” → GitHub Release with notarized DMG + ZIP
```

Local package:

```bash
python3 scripts/package_mac.py              # keychain identity + notary profile if present
python3 scripts/package_mac.py --no-sign    # ad-hoc (same as CI compile check)
python3 scripts/package_mac.py --ci         # same path as Actions (needs env secrets)
```

## Configure

Open **Settings…** from the menu bar icon to:

- see **Microphone**, **Input Monitoring**, and **Device Control** status (Granted ✓ or not)
- click **Grant…** / **Open Settings** for each permission
- pick a different **hotkey** and **output** mode (paste vs type)
- pick the speech **model** (downloads on Save if it isn't on this Mac yet) and the number of inference **threads**
- turn the start/stop **sounds**, the **trailing space** and the **floating indicator** on or off

Hotkey, output and the checkboxes apply as soon as you save. A model or thread change loads in the background; the previous model keeps working until the new one is ready.

After granting a permission that was missing, quit TalkType from the menu bar and reopen it so the grant sticks.

You can still edit `~/Library/Application Support/TalkType/config.json` by hand:

```json
{
  "hotkey": "right_option",
  "engine": "parakeet",
  "model_dir": "~/Library/Application Support/TalkType/models/parakeet-v2",
  "language": "",
  "output": "paste",
  "threads": 4,
  "sounds": true,
  "trailing_space": true,
  "min_seconds": 0.3,
  "overlay": true
}
```

| key | values |
|---|---|
| `hotkey` | `right_option`, `right_command`, `right_control`, `right_shift`, `left_option`, `left_control`, `fn` |
| `output` | `paste` (fast, works everywhere) or `type` (doesn't touch the clipboard) |
| `language` | Whisper only: `en`, `es`, `de`, … or empty for auto-detect |

To use **fn / 🌐** as the hotkey, first set *System Settings → Keyboard → "Press 🌐 key to" → Do Nothing*.

## Develop

```bash
go run .            # runs from the terminal; Terminal/iTerm needs the three permissions
tail -f ~/Library/Logs/TalkType.log
```

| file | role |
|---|---|
| `main.go` | push-to-talk state machine and the transcription worker |
| `audio.go` | 16 kHz mono capture through miniaudio (malgo). The mic is only live while you hold the key. |
| `stt.go` | sherpa-onnx offline recognizer for Parakeet or Whisper, with a warm-up at startup |
| `models.go` | the model list and the in-app downloader |
| `bridge.m` | Cocoa menu bar, settings window, floating indicator, CGEventTap hotkey, clipboard paste and unicode typing |
| `config.go` | config file and hotkey keycode table |
| `scripts/package_mac.py` | build `.app`, Developer ID sign, notarize, DMG/ZIP |
| `.github/workflows/release.yml` | tag `v*` → signed GitHub Release |

## Notes and limits

- Whisper only transcribes the first 30 seconds of a clip. Parakeet handles several minutes in one go.
- Paste mode sends ⌘ plus the key in the ANSI "V" position, which is fine for QWERTY and "Dvorak – QWERTY ⌘" layouts. Use `"output": "type"` with pure Dvorak or Colemak.
- Uninstall with `./uninstall.sh`. Add `--purge` to also remove the models and config.
