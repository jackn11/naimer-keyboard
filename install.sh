#!/bin/bash
# Installs Naimer Keyboard from this repository's latest release. Run it again at any time to repair an install.
set -euo pipefail
unset CDPATH
# it needs the rest of its clone: piped into bash (curl ... | bash) it says how to install, and never runs a
# scripts/common.sh that happens to be in the folder the person is in
if [[ -z ${BASH_SOURCE[0]:-} || ! -f "$(dirname "${BASH_SOURCE[0]}")/scripts/common.sh" ]]; then
    echo "error: install.sh runs from a clone of the repository: git clone https://github.com/jackn11/naimer-keyboard.git && cd naimer-keyboard && ./install.sh" >&2
    exit 1
fi
cd "$(dirname "${BASH_SOURCE[0]}")"
source scripts/common.sh

# hw.optional.arm64, not uname -m: a terminal running under Rosetta reports x86_64 on a Mac with Apple silicon
[[ $(uname -s) == Darwin && $(sysctl -n hw.optional.arm64 2>/dev/null) == 1 ]] || die "Naimer Keyboard needs a Mac with Apple silicon (M1 or later)"
major=$(sw_vers -productVersion | cut -d. -f1)
(( major >= 14 )) || die "Naimer Keyboard needs macOS 14 or later"
# the beta and the releases before 1.0.3 are left as they are: this one stops and says what to do
if other=$(other_install); then die "$other"; fi
refuse_other_copies
has_gui_session || die "install.sh needs you logged in on this Mac's screen (the keyboard and its LaunchAgents run in that session); log in, then run it again"
take_lock || die "The keyboard is being installed or updated now (another run of install.sh, or its update); run this again once that has finished"
# the naimer-keyboard command is put in place only at the end: a run that stops before says what to do next
stopped() {
    local rc=$?
    rm -rf "$SUPPORT/.update.lock" "$SUPPORT/.staging"
    if (( rc )); then
        printf '\n%s\n' "The install did not finish. Run $(printf %q "$PWD/install.sh") again to go on where it stopped, or $(printf %q "$PWD/scripts/uninstall.sh") to remove what it put on this Mac." >&2
    fi
}
trap stopped EXIT
free_gb=$(df -g "$HOME" | awk 'NR==2 {print $4}')
if [[ $free_gb =~ ^[0-9]+$ ]] && (( free_gb < 3 )); then
    die "Naimer Keyboard needs about 3 GB of free disk space while it installs (the model alone is 1.3 GB), and this Mac has ${free_gb} GB free. Free some space, then run this again"
fi

mkdir -p "$SUPPORT" "$LOGS"
chmod 700 "$SUPPORT"
[[ -f $SUPPORT/layout ]] || printf 'qwerty\n' > "$SUPPORT/layout"
tag=$(latest_release)
[[ -n $tag ]] || die "no release of $REPO was found; check the connection"
# a repair never goes back to an older release, as the updater never does: when GitHub names one older than the one in
# place (someone with the account marked it the latest, or took the newer ones down), the one in place is repaired
installed=$(cat "$SUPPORT/installed-release" 2>/dev/null || true)
if [[ $installed =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] && newer "${installed#v}" "${tag#v}"; then
    say "GitHub's newest release, $tag, is older than the one installed: $installed is kept and repaired"
    tag=$installed
fi
was=$(app_status)
FORCE=1 fetch_release "$tag"

write_agents
if [[ -f $SUPPORT/updates-off ]]; then unload_agent "$UPDATE_AGENT"; else load_agent "$UPDATE_AGENT"; fi
starts=$(app_starts)
# a copy that launchd did not start (naimer-keyboard on starts one through LaunchServices) is not stopped by load_agent, and the
# copy launchd starts would end at once beside it: every copy is stopped first
if app_running; then stop_app || die "the app did not quit; run this again"; fi
load_agent "$APP_AGENT"
if [[ $was == on ]]; then switch_on "$starts"; fi
mkdir -p "$HOME/.local/bin" 2>/dev/null || true
# the folders above the app (started at every login) and the naimer-keyboard link are not writable by another account either,
# when they were there before and are the person's own
for d in "$HOME/Applications" "$HOME/.local" "$HOME/.local/bin"; do
    if [[ -d $d && ! -L $d && -O $d ]]; then chmod go-w "$d" 2>/dev/null || true; fi
done
# a ~/.local/bin this person cannot write to (left by an installer run with sudo) leaves the command where it is
ln -sfn "$SUPPORT/rt/current/scripts/$CMD" "$HOME/.local/bin/$CMD" 2>/dev/null \
    || say "~/.local/bin cannot be written to, so the naimer-keyboard command is not there: run it as $(naimer_cmd)"

# asked once the app is up (its start is in its log): a question it is not there yet to answer would start a second copy
started_since "$starts" || say "The app has not started yet: $(naimer_cmd) logs shows its last events and any error output"
if [[ $("$EXE" --permission 2>/dev/null) != trusted ]]; then
    "$EXE" --request-access >/dev/null 2>&1 || true
    open "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility" || true
    say ""
    say "One step left: in System Settings > Privacy & Security > Accessibility (the page may be called Device Control and Data Access), turn on Naimer Keyboard."
fi
say ""
say "Installed. The keyboard switches on by itself once it has the permission (N… in the menu bar while the model loads, then N). Click the N to switch it off or on, or double-tap the right Option key."
say "The first time it is switched on after an install, a login or an update, the model takes a few seconds to load (2 to 7 on an M5 Max, longer on an older Mac)."
say "Commands: $(naimer_cmd) help lists them"
