# Paths and functions shared by install.sh, update.sh, uninstall.sh and naimer-keyboard. Sourced, never run on its own.
# a CDPATH from the person's shell would make the cd below print its folder too (two lines), or go elsewhere
unset CDPATH
SCRIPTS=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO="jackn11/naimer-keyboard"
APP_NAME="Naimer Keyboard"
BUNDLE_ID="com.jacknaimer.naimer-keyboard"
# the command, in ~/.local/bin
CMD="naimer-keyboard"
APP="$HOME/Applications/$APP_NAME.app"
# (tests only: a stand-in for the app's program, so that a test install starts nothing)
EXE="${NAIMER_TEST_APP:-$APP/Contents/MacOS/$APP_NAME}"
# EXE as pgrep and pkill read it, an extended regular expression: a home folder's + ( ) [ ] stand for themselves
EXE_RE=$(printf '%s' "$EXE" | sed 's/[][\.*^$+?(){}|]/\\&/g')
SUPPORT="$HOME/Library/Application Support/$APP_NAME"
LOGS="$HOME/Library/Logs/$APP_NAME"
LAUNCH_AGENTS="$HOME/Library/LaunchAgents"
APP_AGENT="$BUNDLE_ID"
UPDATE_AGENT="$BUNDLE_ID.update"
BIN="$SUPPORT/bin"
PY="$SUPPORT/venv/bin/python"
PY_VERSION="3.12"
# (tests only: another address for GitHub, serving the same release files)
GITHUB="${NAIMER_TEST_GITHUB:-https://github.com}"
# the release key: SHA256SUMS of every release is signed with it (ssh-keygen -Y sign)
SIGNERS="$SCRIPTS/release-key.pub"
# other copies of this keyboard, which must not take keys at the same time: Naimer Keyboard Beta, this one's releases
# before 1.0.3 (com.jacknaimer.naimer), and the author's own build (an earlier beta had this one's id: install.sh tells
# it by its folder and its app, other_install)
OTHERS="com.jacknaimer.naimer-keyboard-beta com.jacknaimer.naimer com.jacknaimer.homerow"
# the person's own PATH, before the line below replaces it (for naimer_cmd); a script started by one of ours keeps it
NAIMER_PERSON_PATH=${NAIMER_PERSON_PATH-$PATH}
export NAIMER_PERSON_PATH
export PATH="$BIN:/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"
# what the scripts make is never writable by another account of the Mac (all are in the group staff), whatever the
# umask of the shell they are run from (002 would leave ~/Applications, ~/.local/bin and the LaunchAgents open); a
# stricter umask (077) stays as it is
umask go-w
# uv's downloads and the Python it installs stay in the support folder, so that uninstall removes them too
# the person's own uv and Python settings (UV_PYTHON_DOWNLOADS=never, another index, UV_LINK_MODE=symlink, PYTHONHOME,
# PYTHONPATH) are not the keyboard's: with them uv failed with "check the connection", or made an environment that breaks
for v in $(env | sed -n 's/^\(UV_[A-Za-z0-9_]*\)=.*/\1/p'); do unset "$v"; done
# nor are grep's and Perl's: macOS's grep applies GREP_OPTIONS (--color=always kept every old runtime, and with it every
# model and Python environment), and shasum is a Perl script that a PERL5OPT or PERL5LIB meant for another Perl stops
# ("does not match its checksum")
unset PYTHONHOME PYTHONPATH GREP_OPTIONS PERL5OPT PERL5LIB PERLLIB
# uv's version and checksum, set after that loop: a person's own UV_VERSION or UV_SHA256, exported, was taken for ours
# and removed with the rest ("UV_VERSION: unbound variable" once the model was downloaded)
UV_VERSION="0.13.14"
UV_SHA256="698daab0890891db80485b6f400c1952b322c651f0a2a0213ce933da91e6a368"
export UV_CACHE_DIR="$SUPPORT/uv-cache" UV_PYTHON_INSTALL_DIR="$SUPPORT/uv-python" UV_NO_CONFIG=1

say() { printf '%s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }
# the command as the person can type it: naimer-keyboard where their own PATH finds this install's link, else its path
naimer_cmd() {
    if [[ $(PATH=$NAIMER_PERSON_PATH; type -P "$CMD" 2>/dev/null) -ef $HOME/.local/bin/$CMD ]]; then printf '%s' "$CMD"
    elif [[ -e $HOME/.local/bin/$CMD ]]; then printf '%s' "~/.local/bin/$CMD"
    else printf '"%s"' "$SUPPORT/rt/current/scripts/$CMD"; fi
}
# TEXT made safe inside a property list's <string> (a home folder's name may hold & or <)
xml() { printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }

sha256_of() { shasum -a 256 "$1" | awk '{print $1}'; }

# whether FILE matches the line for its name in SUMS (a SHA256SUMS file)
sum_ok() {
    local want
    want=$(awk -v n="$(basename "$1")" '$2 == n || $2 == "*"n {print $1}' "$2")
    [[ -n $want && $(sha256_of "$1") == "$want" ]]
}

check_sum() { sum_ok "$1" "$2" || die "$(basename "$1") does not match its checksum: nothing was installed"; }

# SUMS checked against its signature SUMS.sig with the release key that came with this copy of the keyboard
check_signature() {
    local sums=$1
    [[ -f $SIGNERS ]] || die "the release key is missing: $SIGNERS"
    /usr/bin/ssh-keygen -Y verify -f "$SIGNERS" -I naimer -n naimer-release -s "$sums.sig" < "$sums" >/dev/null 2>&1 \
        || die "$(basename "$sums") of this release is not signed with the keyboard's release key: nothing was installed"
}

# a value of the release's manifest.json
manifest() { plutil -extract "$1" raw -o - "$2" 2>/dev/null; }


# the newest release's tag (vX.Y.Z), from the address github.com/OWNER/REPO/releases/latest leads to
latest_release() {
    local url tag=""
    url=$(curl -fsS --no-location --max-time 30 -o /dev/null -w '%{redirect_url}' "$GITHUB/$REPO/releases/latest" 2>/dev/null) || url=""
    if [[ $url == */releases/tag/v* ]]; then tag=${url##*/releases/tag/}; fi
    if [[ $tag =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then printf '%s\n' "$tag"; fi
}

# (--no-include and --no-location: a ~/.curlrc that adds response headers to what curl saves, or follows redirects
# where the address itself is wanted, changes nothing here)
# release TAG's files NAME... into DIR, by curl from the release's public address. PROGRESS=1 shows curl's progress
# bar and keeps what came of a file when the download breaks off; RESUME=1 goes on from there.
download() {
    local tag=$1 dir=$2 name url
    shift 2
    for name in "$@"; do
        [[ $name =~ ^[A-Za-z0-9._-]+$ ]] || die "a release file has a name that is not allowed: $name"
        url="$GITHUB/$REPO/releases/download/$tag/$name"
        if [[ -n ${RESUME:-} && -s $dir/$name ]]; then
            curl -fL --no-include --retry 3 -C - --progress-bar -o "$dir/$name" "$url" && continue
        elif [[ -n ${PROGRESS:-} ]] && curl -fsSIL --max-time 30 -o /dev/null "$url" 2>/dev/null; then
            curl -fL --no-include --retry 3 --progress-bar -o "$dir/$name" "$url" && continue
            return 1
        else
            curl -fsSL --no-include --retry 3 -o "$dir/$name" "$url" 2>/dev/null && continue
            rm -f "$dir/$name"
        fi
        return 1
    done
}

# one install or update at a time (the installer, the update job and naimer-keyboard update share the download and runtime
# folders): a folder only one run can make, with that run's process id. A lock whose run is gone (the Mac shut down in
# the middle) is taken over; one without a process id, as an older updater makes, after 3 hours
take_lock() {
    local lock="$SUPPORT/.update.lock" pid
    mkdir -p "$SUPPORT"
    if ! mkdir "$lock" 2>/dev/null; then
        pid=$(cat "$lock/pid" 2>/dev/null || true)
        if [[ -n $pid ]]; then
            [[ $pid =~ ^[0-9]+$ ]] && ps -p "$pid" -o command= 2>/dev/null | grep -qE '(install|update)\.sh' && return 1
        elif [[ -z $(find "$lock" -maxdepth 0 -mmin +180 2>/dev/null) ]]; then
            return 1
        fi
        rm -rf "$lock"
        mkdir "$lock" 2>/dev/null || return 1
    fi
    printf '%s\n' "$$" > "$lock/pid"
    trap 'rm -rf "$SUPPORT/.update.lock" "$SUPPORT/.staging"' EXIT
}

# whether GitHub answers (at login the network may not be up yet)
online() {
    [[ $GITHUB == https://* ]] || return 0
    curl -fsSI --max-time 10 -o /dev/null "$GITHUB"
}

# uv (Astral's Python installer), the version above, from its release on GitHub, checked against its pinned checksum
ensure_uv() {
    if [[ -x $BIN/uv ]] && [[ $("$BIN/uv" --version 2>/dev/null) == "uv $UV_VERSION"* ]]; then return; fi
    say "Installing uv $UV_VERSION into $BIN"
    mkdir -p "$BIN"
    local tmp
    tmp=$(mktemp -d)
    curl -fsSL --no-include --retry 3 -o "$tmp/uv.tar.gz" \
        "https://github.com/astral-sh/uv/releases/download/$UV_VERSION/uv-aarch64-apple-darwin.tar.gz" \
        || { rm -rf "$tmp"; die "could not download uv; check the connection and run the command again"; }
    [[ $(sha256_of "$tmp/uv.tar.gz") == "$UV_SHA256" ]] || { rm -rf "$tmp"; die "the uv download did not match its checksum"; }
    tar -xzf "$tmp/uv.tar.gz" -C "$tmp"
    install -m 755 "$tmp/uv-aarch64-apple-darwin/uv" "$BIN/uv"
    rm -rf "$tmp"
}

# the requirements' checksum, which names the Python environment made for them
req_hash() { sha256_of "$1" | cut -c1-16; }

# the Python environment for REQUIREMENTS: venvs/HASH, made once and never changed after (new requirements get a new
# one, so that a step that fails halfway never touches the environment the installed keyboard runs on); Python
# $PY_VERSION from uv, the packages pinned by their hashes
ensure_python() {
    local req=$1 dir
    dir="$SUPPORT/venvs/$(req_hash "$req")"
    # an environment whose Python is gone (uv links it by its whole path: a home folder renamed or moved to another
    # Mac under another name) is made again
    [[ -f $dir/.complete && -x $dir/bin/python ]] && return 0
    ensure_uv
    say "Setting up Python $PY_VERSION and the model runtime (MLX)"
    rm -rf "$dir"
    "$BIN/uv" venv --quiet --python "$PY_VERSION" --python-preference only-managed "$dir" \
        || { rm -rf "$dir"; die "could not make the Python environment; check the connection and run the command again"; }
    "$BIN/uv" pip install --quiet --python "$dir/bin/python" --require-hashes --no-deps --only-binary :all: -r "$req" \
        || { rm -rf "$dir"; die "could not install the Python packages; check the connection and run the command again"; }
    cp "$req" "$dir/requirements.txt"
    touch "$dir/.complete"
    # uv's cache is not needed once the environment is made (its files are clones or copies there): kept, it would
    # hold the packages of every environment ever made, about 290 MB each, after prune has removed the environment
    "$BIN/uv" cache clean --quiet >/dev/null 2>&1 || true
}

# the language model of release TAG into $SUPPORT/models/TAG: its signed SHA256SUMS first, then every file it lists,
# the model's parts joined and checked
ensure_model() {
    local tag=$1 dir tmp name part had
    [[ $tag =~ ^[A-Za-z0-9._-]+$ ]] || die "the release names a model that is not allowed: $tag"
    dir="$SUPPORT/models/$tag"
    [[ -f $dir/.complete ]] && return 0
    say "Downloading the model $tag. This takes a few minutes."
    tmp="$SUPPORT/models/.$tag.download"
    mkdir -p "$tmp"
    download "$tag" "$tmp" SHA256SUMS SHA256SUMS.sig \
        || die "could not download the model's checksums; check the connection and run the command again"
    check_signature "$tmp/SHA256SUMS"
    # a file too big for one release file comes in parts, listed in SHA256SUMS.parts
    if download "$tag" "$tmp" SHA256SUMS.parts SHA256SUMS.parts.sig 2>/dev/null; then
        check_signature "$tmp/SHA256SUMS.parts"
    else
        rm -f "$tmp/SHA256SUMS.parts" "$tmp/SHA256SUMS.parts.sig"
    fi
    if ! (cd "$tmp" && shasum -a 256 -c --status SHA256SUMS 2>/dev/null); then
        if [[ -f $tmp/SHA256SUMS.parts ]] && ! { [[ -f $tmp/model.safetensors ]] && sum_ok "$tmp/model.safetensors" "$tmp/SHA256SUMS"; }; then
            # what a join that broke off (Ctrl+C, a full disk) left is not the model: it is joined again from the start
            rm -f "$tmp/model.safetensors" "$tmp/model.safetensors.joining"
            for part in $(awk '{print $2}' "$tmp/SHA256SUMS.parts"); do
                [[ $part =~ ^model\.safetensors\.part-[a-z]+$ ]] || die "the model lists a part that is not allowed: $part"
                if [[ -f $tmp/$part ]] && sum_ok "$tmp/$part" "$tmp/SHA256SUMS.parts"; then continue; fi
                if [[ -s $tmp/$part ]]; then
                    say "Going on with the model's download where it stopped"
                    had=$(wc -c < "$tmp/$part")
                    # broken off again after it got more: that is kept for the next run (a connection that drops every
                    # so often still finishes the model run by run); one that got nothing more starts the part afresh
                    if ! RESUME=1 download "$tag" "$tmp" "$part" && [[ -s $tmp/$part ]] && (( $(wc -c < "$tmp/$part") > had )); then
                        die "could not download the model; run the command again to go on where it stopped"
                    fi
                    sum_ok "$tmp/$part" "$tmp/SHA256SUMS.parts" && continue
                    rm -f "$tmp/$part"
                fi
                PROGRESS=1 download "$tag" "$tmp" "$part" || die "could not download the model; run the command again to go on where it stopped"
                sum_ok "$tmp/$part" "$tmp/SHA256SUMS.parts" || { rm -f "$tmp/$part"; die "part of the model was damaged in the download; run the command again"; }
            done
            if [[ $(awk 'END {print NR}' "$tmp/SHA256SUMS.parts") == 1 ]]; then
                # one part is the model itself: renamed, not copied (a copy needs the model's size again on the disk)
                mv "$tmp/$(awk '{print $2}' "$tmp/SHA256SUMS.parts")" "$tmp/model.safetensors"
            else
                for part in $(awk '{print $2}' "$tmp/SHA256SUMS.parts"); do
                    cat "$tmp/$part" >> "$tmp/model.safetensors.joining" \
                        || { rm -f "$tmp/model.safetensors.joining"; die "could not put the model together (is the disk full?); free some space and run the command again"; }
                done
                mv "$tmp/model.safetensors.joining" "$tmp/model.safetensors"
            fi
            for part in $(awk '{print $2}' "$tmp/SHA256SUMS.parts"); do rm -f "$tmp/$part"; done
        fi
        for name in $(awk '{print $2}' "$tmp/SHA256SUMS"); do
            [[ $name =~ ^[A-Za-z0-9._-]+$ ]] || die "the model lists a file that is not allowed: $name"
            [[ -f $tmp/$name ]] && sum_ok "$tmp/$name" "$tmp/SHA256SUMS" && continue
            PROGRESS=1 download "$tag" "$tmp" "$name" || die "could not download the model's $name; run the command again"
        done
        (cd "$tmp" && shasum -a 256 -c --status SHA256SUMS) || { rm -rf "$tmp"; die "the model did not match its checksums; run the command again"; }
    fi
    touch "$tmp/.complete"
    rm -rf "$dir"
    mv "$tmp" "$dir"
}

# every model and Python environment that no kept runtime uses, removed
prune() {
    local used old
    used=$(for l in "$SUPPORT"/rt/*/models/*; do readlink "$l" 2>/dev/null || true; done)
    for old in "$SUPPORT"/models/*; do
        [[ -e $old ]] || continue
        grep -qxF "$old" <<<"$used" || rm -rf "$old"
    done
    # a model download that a release which never went in left halfway (up to 1.3 GB); prune runs at a switch, under
    # the lock, when every model in use is complete
    rm -rf "$SUPPORT"/models/.*.download
    used=$(cat "$SUPPORT"/rt/*/.venv 2>/dev/null || true)
    for old in "$SUPPORT"/venvs/*; do
        [[ -e $old ]] || continue
        grep -qxF "$(basename "$old")" <<<"$used" || rm -rf "$old"
    done
}

# whether version A (X.Y.Z) is higher than version B
newer() {
    local IFS=. i a b
    read -r -a a <<<"$1"
    read -r -a b <<<"$2"
    for i in 0 1 2; do
        (( ${a[i]:-0} > ${b[i]:-0} )) && return 0
        (( ${a[i]:-0} < ${b[i]:-0} )) && return 1
    done
    return 1
}

# release TAG made ready beside the one in use: its files checked against its signed SHA256SUMS, its models, its
# runtime in rt/VERSION with its Python environment, its app unpacked in app-staged/. Nothing in use is changed.
stage_release() {
    local tag=$1 tmp models pair ver
    [[ $tag =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "not a release tag: $tag"
    ver=${tag#v}
    # the release's files: in the support folder, removed when the run ends however it ends (take_lock's trap)
    tmp="$SUPPORT/.staging"
    rm -rf "$tmp"
    mkdir -p "$tmp"
    # the signed list and the manifest first: nothing more is downloaded for a release that is not the keyboard's
    download "$tag" "$tmp" SHA256SUMS SHA256SUMS.sig manifest.json \
        || die "could not download release $tag; check the connection and run the command again"
    check_signature "$tmp/SHA256SUMS"
    check_sum "$tmp/manifest.json" "$tmp/SHA256SUMS"
    [[ $(manifest version "$tmp/manifest.json") == "$ver" ]] || die "release $tag is not version $ver"
    download "$tag" "$tmp" "naimer-keyboard-runtime-$ver.tar.gz" naimer-keyboard-app.zip \
        || die "could not download release $tag; check the connection and run the command again"
    for f in "naimer-keyboard-runtime-$ver.tar.gz" naimer-keyboard-app.zip; do check_sum "$tmp/$f" "$tmp/SHA256SUMS"; done
    # "models": NAME=MODEL_RELEASE ..., each linked as models/NAME in the runtime
    models=$(manifest models "$tmp/manifest.json")
    [[ -n $models ]] || die "release $tag names no model"
    for pair in $models; do
        [[ $pair =~ ^[a-z]+=[A-Za-z0-9._-]+$ ]] || die "release $tag names a model in a way that is not allowed: $pair"
        ensure_model "${pair#*=}"
    done
    rm -rf "$SUPPORT/rt/$ver.new"
    mkdir -p "$SUPPORT/rt/$ver.new/models"
    tar -xzf "$tmp/naimer-keyboard-runtime-$ver.tar.gz" -C "$SUPPORT/rt/$ver.new"
    for pair in $models; do ln -sfn "$SUPPORT/models/${pair#*=}" "$SUPPORT/rt/$ver.new/models/${pair%%=*}"; done
    ensure_python "$SUPPORT/rt/$ver.new/requirements.txt"
    req_hash "$SUPPORT/rt/$ver.new/requirements.txt" > "$SUPPORT/rt/$ver.new/.venv"
    rm -rf "$SUPPORT/rt/$ver"
    mv "$SUPPORT/rt/$ver.new" "$SUPPORT/rt/$ver"
    # a release that waited is staged no more from here on: its app goes now, and should this one stop while its app is
    # unpacked (a full disk), part of a newer app would be put in place with the older decoder
    rm -f "$SUPPORT/staged-release"
    rm -rf "$SUPPORT/app-staged"
    mkdir -p "$SUPPORT/app-staged"
    ditto -x -k "$tmp/naimer-keyboard-app.zip" "$SUPPORT/app-staged"
    # ditto keeps each file's mode from the zip: nothing of the app may be writable by another account of this Mac
    # (all are in the group staff, and the home folder and ~/Applications are open to them), who could put a program
    # of theirs in Contents/MacOS that the app's LaunchAgent then starts as this person
    chmod -R go-w "$SUPPORT/app-staged"
    [[ -x $SUPPORT/app-staged/$APP_NAME.app/Contents/MacOS/$APP_NAME ]] || die "the release's app is not complete"
    printf '%s\n' "$tag" > "$SUPPORT/staged-release"
    rm -rf "$tmp"
}

# whether the staged app differs from the one installed
app_changes() {
    ! { [[ -d $APP ]] && cmp -s "$SUPPORT/app-staged/$APP_NAME.app/Contents/MacOS/$APP_NAME" "$APP/Contents/MacOS/$APP_NAME"; }
}

# the runtime folder VERSION, the environment VENV (venvs/HASH) and TAG made ready to be put in use (the only steps
# that need room on the disk: a full disk stops here, before anything in use changes), then put in use, by renames
prepare_current() {
    { ln -sfn "$2" "$SUPPORT/venv.new" && ln -sfn "$1" "$SUPPORT/rt/current.new" \
        && printf '%s\n' "$3" > "$SUPPORT/installed-release.new"; } 2>/dev/null \
        || { rm -f "$SUPPORT/venv.new" "$SUPPORT/rt/current.new" "$SUPPORT/installed-release.new"
             die "could not write to the disk (is it full?); nothing was changed: free some space, then run the command again"; }
}
commit_current() {
    mv -fh "$SUPPORT/venv.new" "$SUPPORT/venv"
    mv -fh "$SUPPORT/rt/current.new" "$SUPPORT/rt/current"
    mv -f "$SUPPORT/installed-release.new" "$SUPPORT/installed-release"
}

# whether the app has started since STARTS (app_starts from before), waiting up to 30 s
started_since() {
    local i
    for i in {1..120}; do
        started_after "$1" && return 0
        sleep 0.25
    done
    return 1
}

# the decoder of runtime folder RT (with the Python PY) started once as the app starts it, on an invented line of keys
# (RT's scripts/check_decoder.py; in tests, NAIMER_TEST_CHECK: a program run in its place). Its one line is put in
# CHECK_LINE; the status is 0 when the keys were read, 1 when the check failed, 3 when it could not be made (too
# little free memory, no GPU), 4 when it failed for a passing cause (too slow this time, ended by macOS)
check_decoder() {
    local rt=$1 py=$2 rc=0
    if [[ -n ${NAIMER_TEST_CHECK:-} ]]; then
        CHECK_LINE=$("$NAIMER_TEST_CHECK" "$rt" 2>/dev/null | tail -1) || rc=$?
    elif [[ -f $rt/scripts/check_decoder.py && -x $py ]]; then
        CHECK_LINE=$("$py" -I "$rt/scripts/check_decoder.py" "$rt" 2>/dev/null | tail -1) || rc=$?
    else
        CHECK_LINE="could not check: this release has no decoder check"
        return 3
    fi
    case $rc in
        0) return 0 ;;
        1) [[ $CHECK_LINE == failed:* ]] || CHECK_LINE="failed: ${CHECK_LINE:-no message}"; return 1 ;;
        4) return 4 ;;
        *) [[ $CHECK_LINE == "could not check"* ]] || CHECK_LINE="could not check: the check ended with status $rc"; return 3 ;;
    esac
}

# the staged release put in use, all at once: the app, the runtime and its Python environment. First its decoder is
# started once on an invented line (check_decoder): when that fails, nothing in use changes, and the release is
# written to bad-release, which the updater does not install again (a newer release is); when it cannot be checked,
# the release goes in unchecked. A running app quits and starts again after, switched on again if it was on, so that
# app and decoder are always of one release. When the new app does not start, the release before is put back (its app
# is kept in app-previous/ for that) and the new one goes to bad-release too. Then what no kept runtime uses goes
switch_release() {
    local tag ver venv was="not running" starts=0 old new_app=0 prev_ver prev_venv prev_tag crc=0
    tag=$(cat "$SUPPORT/staged-release")
    ver=${tag#v}
    if [[ ! -f $SUPPORT/rt/$ver/.venv || ! -x $SUPPORT/app-staged/$APP_NAME.app/Contents/MacOS/$APP_NAME ]]; then
        rm -f "$SUPPORT/staged-release"
        die "release $tag was not staged completely; it is downloaded again at the next update"
    fi
    venv="venvs/$(cat "$SUPPORT/rt/$ver/.venv")"
    prev_ver=$(readlink "$SUPPORT/rt/current" 2>/dev/null || true)
    prev_venv=$(readlink "$SUPPORT/venv" 2>/dev/null || true)
    prev_tag=$(cat "$SUPPORT/installed-release" 2>/dev/null || true)
    say "Checking Naimer Keyboard $ver: its model loads and reads one invented line"
    check_decoder "$SUPPORT/rt/$ver" "$SUPPORT/$venv/bin/python" || crc=$?
    say "  $CHECK_LINE"
    if (( crc == 4 )); then
        # a passing cause: the release waits and is checked again at the next run; the third time it counts as failed
        local tries
        tries=$(( $(awk -v t="$tag" '$1 == t {print $2}' "$SUPPORT/check-failures" 2>/dev/null || true) + 1 ))
        if (( tries < 3 )); then
            printf '%s %s\n' "$tag" "$tries" > "$SUPPORT/check-failures" 2>/dev/null || true
            [[ -n $prev_tag ]] || die "Naimer Keyboard $ver could not be checked this time, so it was not put in place yet; run the installer again"
            die "Naimer Keyboard $ver could not be checked this time, so it was not put in place yet; it is checked again at the next update"
        fi
        CHECK_LINE="failed: three times: ${CHECK_LINE#not this time: }"
        crc=1
    fi
    if (( crc == 1 )); then
        rm -f "$SUPPORT/check-failures"
        rm -rf "$SUPPORT/app-staged" "$SUPPORT/staged-release"
        # a repair whose release in use fails its own check: nothing new failed to go in, so nothing goes to bad-release
        # (naimer-keyboard status would say the release in use "was not installed"), and the running keyboard is left as it is.
        # Its model or its Python can be damaged, and a repair downloads neither again while they are there
        [[ $tag == "$prev_tag" ]] && die "Naimer Keyboard $ver, the release in use, fails its check, so its model or its Python may be damaged. Remove them, then run install.sh again, which downloads them anew (about 1.4 GB; what it learned stays):
$(printf 'rm -rf %q %q %q' "$SUPPORT/models" "$SUPPORT/venvs" "$SUPPORT/uv-python")
If it fails again after that, please report it as an issue in the repository, with the check's line above."
        printf '%s %s\n' "$tag" "its check failed: ${CHECK_LINE#failed: }" > "$SUPPORT/bad-release" 2>/dev/null || true
        [[ -n $prev_tag ]] || die "Naimer Keyboard $ver does not work on this Mac, so it was not put in place. Please report it as an issue in the repository, with the line above."
        die "Naimer Keyboard $ver was not put in place: its check failed. $prev_tag stays in use. The update job skips $tag and waits for a newer release; $(naimer_cmd) update tries $tag again"
    fi
    (( crc == 0 )) || say "  so Naimer Keyboard $ver goes in without its check"
    # the check took up to two minutes: someone who typed again meanwhile would have their next keys let through as
    # home-row letters while the keyboard restarts, so the release waits for the next run
    if [[ -z ${FORCE:-} ]] && ! may_switch; then
        say "The keyboard is in use again: release $tag is put in place once it is off or the Mac has had no key press, click or mouse move for 5 minutes (checked every hour)"
        return 0
    fi
    app_changes && new_app=1
    prepare_current "$ver" "$venv" "$tag"
    if (( new_app )) || [[ $prev_ver != "$ver" ]]; then
        if app_running; then
            was=$(app_status)
            starts=$(app_starts)
            stop_app || die "the app did not quit, so the update was not put in place; run the command again"
        fi
    fi
    if (( new_app )); then
        mkdir -p "$HOME/Applications"
        rm -rf "$SUPPORT/app-previous" "$APP.old"
        if [[ -d $APP ]]; then mkdir -p "$SUPPORT/app-previous" && mv "$APP" "$SUPPORT/app-previous/"; fi
        mv "$SUPPORT/app-staged/$APP_NAME.app" "$APP"
        xattr -dr com.apple.quarantine "$APP" 2>/dev/null || true
    fi
    commit_current
    rm -rf "$SUPPORT/app-staged" "$SUPPORT/staged-release"
    if [[ $was != "not running" ]]; then
        start_app
        if ! started_since "$starts"; then
            [[ -n $prev_ver && -d $SUPPORT/rt/$prev_ver && -n $prev_venv ]] \
                || die "Naimer Keyboard $ver did not start, and there is no release before it to go back to; see $(naimer_cmd) logs"
            stop_app || true
            if (( new_app )) && [[ -d $SUPPORT/app-previous/$APP_NAME.app ]]; then
                rm -rf "$APP"
                mv "$SUPPORT/app-previous/$APP_NAME.app" "$APP"
            fi
            prepare_current "$prev_ver" "$prev_venv" "$prev_tag"
            commit_current
            printf '%s %s\n' "$tag" "its app did not start" > "$SUPPORT/bad-release" 2>/dev/null || true
            starts=$(app_starts)
            start_app
            started_since "$starts" \
                || die "Naimer Keyboard $ver did not start on this Mac, and $prev_tag, put back, did not start either; $(naimer_cmd) logs shows its last events and any error output, $(naimer_cmd) on starts it"
            if [[ $was == on ]]; then switch_on "$starts"; fi
            die "Naimer Keyboard $ver did not start on this Mac, so $prev_tag was put back. The update job skips $tag and waits for a newer release; $(naimer_cmd) update tries $tag again"
        fi
        if [[ $was == on ]]; then switch_on "$starts"; fi
    fi
    rm -f "$SUPPORT/bad-release" "$SUPPORT/check-failures"
    # the runtime that was in use before this one is kept, the others go
    for old in $(ls -1 "$SUPPORT/rt" | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' | grep -vxF -e "$ver" -e "${prev_ver:-none}"); do
        rm -rf "${SUPPORT:?}/rt/$old"
    done
    prune
    say "Installed Naimer Keyboard $ver"
}

# seconds since the last key press, click or mouse move on this Mac
idle_seconds() {
    ioreg -c IOHIDSystem -d 4 2>/dev/null | awk '/HIDIdleTime/ { printf "%d\n", $NF / 1000000000; exit }'
}

# whether the keyboard may be restarted now: it is off, or nobody has typed for 5 minutes (a laptop most often sleeps
# about 10 minutes after the last input, and launchd runs nothing while it sleeps); an app too busy to answer for a
# second ("unknown") may be on and in use
may_switch() {
    case $(app_status) in off|"not running") return 0 ;; esac
    local idle
    idle=$(idle_seconds)
    (( ${idle:-0} >= 300 ))
}

# release TAG staged, then put in use; while the keyboard is on and in use it waits (staged-release), app and decoder
# together, unless FORCE is set (the installer, naimer-keyboard update)
fetch_release() {
    stage_release "$1"
    if [[ -z ${FORCE:-} ]] && ! may_switch; then
        say "The keyboard is in use: release $1 is put in place once it is off or the Mac has had no key press, click or mouse move for 5 minutes (checked every hour)"
        return 0
    fi
    switch_release
}

# a release staged while the keyboard was in use, put in place now if it may be (the update job runs every hour)
finish_pending() {
    [[ -f $SUPPORT/staged-release ]] || return 0
    [[ -n ${FORCE:-} ]] || may_switch || return 0
    switch_release
}

app_running() { pgrep -f "$EXE_RE" >/dev/null 2>&1; }

app_status() {
    if [[ -x $EXE ]] && app_running; then "$EXE" --status 2>/dev/null || echo unknown; else echo "not running"; fi
}

# the other copies of this keyboard that are running now, by bundle id
other_copies() {
    local id
    for id in $OTHERS; do
        if [[ -n $(lsappinfo find "bundleid=$id" 2>/dev/null) ]]; then printf '%s\n' "$id"; fi
    done
}

# stops when another copy of this keyboard is running: two copies must never take the same keys
refuse_other_copies() {
    local running
    running=$(other_copies)
    [[ -z $running ]] && return 0
    if grep -qx com.jacknaimer.naimer-keyboard-beta <<<"$running"; then
        die "Naimer Keyboard Beta is running. Remove it first with its own command, ~/.local/bin/naimer-keyboard-beta uninstall, then run this again."
    fi
    die "another copy of this keyboard ($running) is running. Quit it first, then run this again."
}

# what of the keyboard's other installs is on this Mac, which this one must never touch, and what to do: the beta,
# Naimer Keyboard Beta; an earlier beta under this release's names (up to 0.1.20 the beta was called Naimer Keyboard,
# with this release's id, folders and app: its folder holds what only the beta keeps, its app's program is
# NaimerKeyboard, signed with an Apple Development certificate); a release before 1.0.3, whose folders and app had
# another name. Prints the message and succeeds when one is there
other_install() {
    local f old=0
    if [[ -e "$HOME/Library/Application Support/Naimer Keyboard Beta" || -e "$HOME/Applications/Naimer Keyboard Beta.app" ]]; then
        printf '%s' "Naimer Keyboard Beta is installed on this Mac. Remove it first with its own command, ~/.local/bin/naimer-keyboard-beta uninstall, then run this again"
        return 0
    fi
    for f in "$SUPPORT"/record-off "$SUPPORT"/update-off "$SUPPORT"/context-*.jsonl "$SUPPORT"/app-pending \
             "$SUPPORT"/models/model-[0-9]* "$SUPPORT"/models/.model-[0-9]*.download "$APP/Contents/MacOS/NaimerKeyboard"; do
        if [[ -e $f || -L $f ]]; then old=1; break; fi
    done
    if (( ! old )) && grep -qE '^v0\.1\.[0-9]+$' "$SUPPORT/installed-release" 2>/dev/null; then old=1; fi
    if (( ! old )) && [[ -d $APP ]] && codesign -dvv "$APP" 2>&1 | grep -q '^Authority=Apple Development'; then old=1; fi
    if (( old )); then
        printf '%s' "an earlier beta of the keyboard is installed on this Mac, under the names this release uses. Move it to Naimer Keyboard Beta with that beta's installer, or remove it with its own command, ~/.local/bin/naimer uninstall (which deletes what it recorded); then run this again"
        return 0
    fi
    if [[ -d "$HOME/Library/Application Support/Naimer/rt" || -d "$HOME/Applications/Naimer.app" ]]; then
        printf '%s' "an earlier release of the keyboard (1.0.2 or before) is installed on this Mac. Remove it first with its own command, ~/.local/bin/naimer uninstall, then run this again"
        return 0
    fi
    return 1
}

# the two LaunchAgents: the app at login, and the update check (at login, and once a day). AssociatedBundleIdentifiers
# names the app they belong to, for System Settings' list of login items (launchd.plist(5))
write_agents() {
    mkdir -p "$LAUNCH_AGENTS" "$LOGS"
    cat > "$LAUNCH_AGENTS/$APP_AGENT.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key><string>$APP_AGENT</string>
	<key>AssociatedBundleIdentifiers</key><string>$BUNDLE_ID</string>
	<key>ProgramArguments</key><array><string>$(xml "$APP/Contents/MacOS/$APP_NAME")</string></array>
	<key>RunAtLoad</key><true/>
	<key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
	<key>ProcessType</key><string>Interactive</string>
	<key>StandardErrorPath</key><string>$(xml "$LOGS/app-errors.log")</string>
</dict>
</plist>
PLIST
    write_update_agent
    plutil -lint "$LAUNCH_AGENTS/$APP_AGENT.plist" >/dev/null || die "could not write the LaunchAgent $LAUNCH_AGENTS/$APP_AGENT.plist"
}

write_update_agent() {
    mkdir -p "$LAUNCH_AGENTS" "$LOGS"
    cat > "$LAUNCH_AGENTS/$UPDATE_AGENT.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key><string>$UPDATE_AGENT</string>
	<key>AssociatedBundleIdentifiers</key><string>$BUNDLE_ID</string>
	<key>ProgramArguments</key><array><string>/bin/bash</string><string>$(xml "$SUPPORT/rt/current/scripts/update.sh")</string></array>
	<key>StartInterval</key><integer>3600</integer>
	<key>RunAtLoad</key><true/>
	<key>ProcessType</key><string>Background</string>
	<key>LowPriorityIO</key><true/>
	<key>StandardOutPath</key><string>$(xml "$LOGS/update.log")</string>
	<key>StandardErrorPath</key><string>$(xml "$LOGS/update.log")</string>
</dict>
</plist>
PLIST
    plutil -lint "$LAUNCH_AGENTS/$UPDATE_AGENT.plist" >/dev/null || die "could not write the LaunchAgent $LAUNCH_AGENTS/$UPDATE_AGENT.plist"
}

# whether this user is logged in on the Mac's screen: the app, its LaunchAgents and the GPU belong to that session (ssh
# reaches it too, while the person is logged in)
has_gui_session() { launchctl print "gui/$(id -u)" >/dev/null 2>&1; }

# bootout returns before the job has quit, and until it has, bootstrap fails with "5: Input/output error"
load_agent() {
    local i
    launchctl bootout "gui/$(id -u)/$1" >/dev/null 2>&1 || true
    for i in {1..80}; do
        launchctl print "gui/$(id -u)/$1" >/dev/null 2>&1 || break
        sleep 0.25
    done
    launchctl bootstrap "gui/$(id -u)" "$LAUNCH_AGENTS/$1.plist" || die "could not load the LaunchAgent $1"
}

unload_agent() {
    launchctl bootout "gui/$(id -u)/$1" >/dev/null 2>&1 || true
    rm -f "$LAUNCH_AGENTS/$1.plist"
}

# quits the app and waits until it and its decoder are gone (the decoder is the app's child and adds the line being
# typed to what it learns as it ends, so nothing may be deleted before then). An app that has not quit after 15 s
# hangs and is ended: a copy started after it while it still held the commands' port would end at once
# (Control.serve). Fails only if one is still there after that
stop_app() {
    local app kids p i
    app=$(pgrep -f "$EXE_RE" 2>/dev/null || true)
    if [[ -n $app ]]; then
        kids=$(for p in $app; do pgrep -P "$p" 2>/dev/null || true; done)
        "$EXE" --quit >/dev/null 2>&1 || true
        for i in {1..68}; do
            if (( i == 61 )); then
                ENDED=1
                for p in $app; do ps -p "$p" -o command= 2>/dev/null | grep -qF "$EXE" && kill -9 "$p" 2>/dev/null; done
            fi
            for p in $app $kids; do alive "$p" && { sleep 0.25; continue 2; }; done
            break
        done
        for p in $app; do alive "$p" && return 1; done
    fi
    stop_lone_decoders
}

# whether process PID is there and has not ended (one that ended and was not yet collected by its parent has)
alive() { local s; s=$(ps -p "$1" -o stat= 2>/dev/null) && [[ -n $s && $s != Z* ]]; }

# a decoder of this install whose app is gone (it crashed) ends by itself when it sees its input close, and may write
# what it learned as it ends: it is given 5 s, then ended, so that nothing is written after a delete or an uninstall
stop_lone_decoders() {
    local lone p i
    # this install's Python by its whole path (pgrep takes a regular expression: the path's own . + ( [ are escaped)
    lone=$(pgrep -U "$(id -u)" -f "$(printf '%s' "$SUPPORT" | sed 's/[][\.*^$+?(){}|]/\\&/g')/venv/bin/python -c import ctypes" 2>/dev/null || true)
    [[ -n $lone ]] || return 0
    for i in {1..20}; do
        for p in $lone; do kill -0 "$p" 2>/dev/null && { sleep 0.25; continue 2; }; done
        return 0
    done
    kill $lone 2>/dev/null || true
    sleep 1
    kill -9 $lone 2>/dev/null || true
    return 0
}

start_app() {
    launchctl kickstart -k "gui/$(id -u)/$APP_AGENT" >/dev/null 2>&1 || open -g "$APP"
}

# the app quit and started again, switched on again if it was on
restart_app() {
    [[ -d $APP ]] || return 0
    local was starts
    was=$(app_status)
    [[ $was == "not running" ]] && return 0
    starts=$(app_starts)
    stop_app || true
    start_app
    started_since "$starts" || { say "The app did not start again: $(naimer_cmd) logs shows its last events and any error output, $(naimer_cmd) on starts it"; return 0; }
    if [[ $was == on ]]; then switch_on "$starts"; fi
}

# what the keyboard learned from this Mac's typing, deleted, with the app stopped while it is done
delete_learning() {
    local was starts
    was=$(app_status)
    starts=$(app_starts)
    stop_app || die "the app did not quit, so nothing was deleted; run the command again"
    rm -f "$SUPPORT"/typed.jsonl "$SUPPORT"/typed.jsonl.tmp "$SUPPORT"/typed-*.txt "$SUPPORT"/typed-*.txt.tmp \
        "$SUPPORT"/slips.json "$SUPPORT"/slips.json.tmp
    if [[ $was != "not running" ]]; then
        start_app
        if ! started_since "$starts"; then
            say "The app did not start again: $(naimer_cmd) logs shows its last events and any error output, $(naimer_cmd) on starts it"
        elif [[ $was == on ]]; then
            switch_on "$starts"
        fi
    fi
    if [[ -f $SUPPORT/learning-off ]]; then
        say "Deleted everything the keyboard had kept of your typing. Learning is off."
    else
        say "Deleted everything the keyboard had kept of your typing. Learning is still on: it keeps the next line you finish."
        say "To keep nothing from now on: $(naimer_cmd) learning off"
    fi
}

# the keyboard switched on again after naimer-keyboard update: once the app has started again when it was replaced (its program
# file is another one than INODE), else at once
on_again() {
    local inode=$1 starts=$2
    if [[ $(stat -f %i "$APP/Contents/MacOS/$APP_NAME" 2>/dev/null) != "$inode" ]]; then switch_on "$starts"; else
        "$EXE" --on >/dev/null 2>&1 || say "Switch the keyboard on again with: $(naimer_cmd) on"
    fi
}

# how many times the app has started, from its log
app_starts() {
    # the app's newest start, as "TIME COUNT" (its time, and how many starts the log holds at that time): the app moves
    # app.log to app.log.1 when it passes 1 MB, at any line, its start's included, so a count of lines can drop
    { cat "$LOGS/app.log.1" "$LOGS/app.log" 2>/dev/null || true; } \
        | awk '$2 == "app-started" { if ($1 > t) { t = $1; n = 0 } if ($1 == t) n++ } END { print (t == "" ? "0" : t) " " n + 0 }'
}

# whether the app has started since MARK (app_starts from before)
started_after() {
    local now
    now=$(app_starts)
    [[ ${now% *} > ${1% *} ]] || { [[ ${now% *} == "${1% *}" ]] && (( ${now#* } > ${1#* } )); }
}

# switches the keyboard on once the app has started again; STARTS is app_starts from before the restart. Nothing may
# be asked of the app earlier: a command it is not yet there to answer would start a second copy
switch_on() {
    local starts=$1 i
    for i in {1..80}; do
        started_after "$starts" && break
        sleep 0.25
    done
    "$EXE" --on >/dev/null 2>&1 || say "The keyboard was on before the restart; switch it back on with: $(naimer_cmd) on"
}
