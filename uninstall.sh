#!/usr/bin/env bash
# Removes TalkType. Pass --purge to also delete downloaded models and config.
set -euo pipefail
BUNDLE_ID="com.talktype.app"

launchctl bootout "gui/$(id -u)/$BUNDLE_ID" >/dev/null 2>&1 || true
pkill -x talktype >/dev/null 2>&1 || true
rm -f "$HOME/Library/LaunchAgents/$BUNDLE_ID.plist"
rm -rf "$HOME/Applications/TalkType.app"
for svc in Accessibility ListenEvent Microphone; do
  tccutil reset "$svc" "$BUNDLE_ID" >/dev/null 2>&1 || true
done
if [[ "${1:-}" == "--purge" ]]; then
  rm -rf "$HOME/Library/Application Support/TalkType" "$HOME/Library/Logs/TalkType.log"
fi
echo "TalkType removed."
