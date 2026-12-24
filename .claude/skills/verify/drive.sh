#!/bin/zsh
# Runs the real app where it can disturb nobody: behind the desktop picture, muted, with a home folder,
# a library and settings of its own in .build/verify, and with a stand-in for yt-dlp.
#
#   build          compile the normal app and the scriptable one
#   start          launch with what is in the test home (a second start tests a relaunch)
#   send WORDS     one command from Tests/InterfaceRemote.swift, e.g. send bringin /path/film.mp4
#   stats          print what the app shows right now
#   until TEXT [S] wait until stats contains TEXT, at most S seconds (20)
#   shot FILE      save a picture of the window as PNG
#   hold, release  stop the stand-in in the middle of a download, and let it go on
#   calls          what the stand-in was asked to do
#   quit, kill     end the app like a user, or like a crash
#   reset          delete everything that the test app wrote
set -euo pipefail
here="${0:A:h}"
root="${here:h:h:h}"
work="$root/.build/verify"
home="$work/home"
app="$root/.build/AV1PlayerRemote"
mkdir -p "$home" "$work/stage"

running() { [[ -f "$work/pid" && "$(ps -o comm= -p "$(<"$work/pid")")" == *AV1PlayerRemote ]] }
send() {
    running || { echo "The app is not running. Its output:" >&2; tail -5 "$work/log" >&2; exit 1; }
    osascript -l JavaScript -e 'function run(a) { ObjC.import("Foundation");
        $.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately(
            "av1.remote", a.join(" "), $(), true) }' -- "$@" >/dev/null
}
reply() {  # FILE WORDS...: send a command that writes FILE, and wait for it
    local file="$1"; shift
    rm -f "$file"
    send "$@" "$file"
    for _ in {1..100}; do [[ -s "$file" ]] && return; sleep 0.05; done
    echo "No answer. The main thread may hang: sample $(<"$work/pid") 1" >&2
    exit 1
}
gone() { for _ in {1..100}; do running || return 0; sleep 0.1; done; echo "The app did not quit." >&2; exit 1; }

case "${1:-}" in
build) zsh "$root/build.sh" remote ;;
start)
    running && { echo "Already running." >&2; exit 1; }
    [[ -x "$app" ]] || { echo "Run build first." >&2; exit 1; }
    cp "$here/yt-dlp" "$work/stage/yt-dlp"
    [[ -f "$work/stage/film.mp4" ]] || cp "$root/.build/clips/hdr10.mp4" "$work/stage/film.mp4"  # from test.sh
    # The bare program, not the bundle: it has settings of its own, and `open -a "AV1 Player"` never finds it.
    # The other home also hides the YouTube8K helper, so no login is read.
    CFFIXED_USER_HOME="$home" AV1_LIBRARY_DIR="$home/Library/Application Support/AV1 Player/Library" \
        YT_DLP="${YT_DLP:-$work/stage/yt-dlp}" "$app" -muted YES -ApplePersistenceIgnoreState YES \
        >>"$work/log" 2>&1 </dev/null &!
    echo $! > "$work/pid"
    for _ in {1..40}; do
        sleep 0.25
        running || { echo "The app ended at once:" >&2; tail -20 "$work/log" >&2; exit 1; }
        rm -f "$work/stats"; send stats "$work/stats"; sleep 0.1
        [[ -s "$work/stats" ]] && { cat "$work/stats"; echo; exit 0; }
    done
    echo "The app does not answer." >&2; exit 1
    ;;
send) shift; send "$@" ;;
stats) reply "$work/stats" stats; cat "$work/stats"; echo ;;
until)
    end=$((SECONDS + ${3:-20}))
    while reply "$work/stats" stats; [[ "$(<"$work/stats")" != *"$2"* ]]; do
        ((SECONDS < end)) || { echo "FAIL waited in vain for: $2"; cat "$work/stats"; echo; exit 1; }
        sleep 0.2
    done
    echo "ok $2"
    ;;
shot) reply "${2:a}" shot; echo "$2" ;;
hold) touch "$work/stage/hold" ;;
release) rm -f "$work/stage/hold" ;;
calls) cat "$work/stage/calls" 2>/dev/null || true ;;
quit) send quit; gone ;;
kill) running || exit 0; kill -9 "$(<"$work/pid")"; gone ;;
reset) running && { echo "Quit the app first." >&2; exit 1; }; rm -rf "${work:?}"; defaults delete AV1PlayerRemote 2>/dev/null || true ;;
*) sed -n '2,/^set /p' "$0" | sed '$d'; exit 2 ;;
esac
