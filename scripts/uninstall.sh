#!/bin/bash
# Removes Naimer Keyboard: the app, its LaunchAgents, the model, what it learned, its logs and its settings.
set -uo pipefail
# every step is tried, whatever fails before it; set -e from the shell that started this one (naimer-keyboard's, through a SHELLOPTS
# the person exported) stopped it at the first step with nothing to do, silently, leaving the app and what it learned
set +e
source "$(cd "$(dirname "$0")" && pwd)/common.sh"
unload_agent "$UPDATE_AGENT"
# an app that could not be ended (stop_app fails only when it is still there after kill -9): its decoder is ended all
# the same, so that none outlives the uninstall
if ! stop_app; then
    say "The app could not be ended; it ends when you log out or restart the Mac."
    stop_lone_decoders
fi
unload_agent "$APP_AGENT"
pkill -f "$EXE_RE" 2>/dev/null
# while the app is still there: tccutil refuses a bundle id it cannot find
tccutil reset Accessibility "$BUNDLE_ID" >/dev/null 2>&1
# both of the app's preference domains: its settings, and the four counts it keeps once autoHand is on (PRIVACY.md)
defaults delete "$BUNDLE_ID" >/dev/null 2>&1
defaults delete "$BUNDLE_ID.counts" >/dev/null 2>&1
rm -f "$HOME/Library/Preferences/$BUNDLE_ID.plist" "$HOME/Library/Preferences/$BUNDLE_ID.counts.plist"
if [[ $(readlink "$HOME/.local/bin/$CMD" 2>/dev/null) == "$SUPPORT/"* ]]; then rm -f "$HOME/.local/bin/$CMD"; fi
rm -rf "$APP" "$APP.old" "$SUPPORT" "$LOGS"
say "Naimer Keyboard is removed, with everything it kept on this Mac."
say "If it is still listed in System Settings > Privacy & Security > Accessibility, remove it there."
exit 0
