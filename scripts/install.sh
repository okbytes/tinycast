#!/bin/bash
# Usage: ./scripts/install.sh [tag] or pipe this file from GitHub to bash -s [tag].
set -euo pipefail

REPO="okbytes/tinycast"
APP_NAME="Tinycast.app"
BUNDLE_ID="com.tinycast.app"
# install-user.sh sets APPLICATIONS_DIR to ~/Applications. A copy already there is updated in place.
if [ -z "${APPLICATIONS_DIR:-}" ]; then
    APPLICATIONS_DIR="/Applications"
    if [ ! -e "/Applications/$APP_NAME" ] && [ -e "$HOME/Applications/$APP_NAME" ]; then
        APPLICATIONS_DIR="$HOME/Applications"
    fi
fi
DEST="$APPLICATIONS_DIR/$APP_NAME"

fail() {
    echo "✗ $1" >&2
    exit 1
}

# Target the installed app even when Launch Services knows about another copy.
app_pid() {
    /usr/bin/osascript -l JavaScript - "$1" "$BUNDLE_ID" "$DEST" <<'JXA'
ObjC.import('AppKit')
function run([action, id, path]) {
    const apps = $.NSRunningApplication.runningApplicationsWithBundleIdentifier(id).js
    if (!apps.length) return
    const app = apps[0]
    const target = $.NSURL.fileURLWithPathIsDirectory(path, true).URLByResolvingSymlinksInPath
    if (apps.length !== 1) throw Error("Multiple copies of Tinycast are running. Quit them and retry.")
    if (!app.bundleURL.URLByResolvingSymlinksInPath.isEqual(target)) {
        throw Error("Quit the other copy at " + app.bundleURL.path.js + " and retry.")
    }
    const pid = app.processIdentifier
    if (pid <= 0) throw Error("Cannot identify the running Tinycast process.")
    if (action === 'quit' && !app.terminate && !app.terminated) {
        throw Error("Could not quit Tinycast. Quit it from the menu bar and retry.")
    }
    if (action !== 'ready' || app.finishedLaunching) return pid
}
JXA
}

# Tinycast closes the command's output pipe when it quits.
redirect_if_hosted() {
    local parent=$PPID log="$HOME/Library/Logs/$BUNDLE_ID/install.log"
    while [ "$parent" -gt 1 ]; do
        if [ "$parent" -eq "$1" ]; then
            mkdir -p "${log%/*}"
            echo "▸ Continuing the update in $log"
            exec >"$log" 2>&1
            return
        fi
        parent=$(/bin/ps -p "$parent" -o ppid=) || break
    done
}

quit_installed() {
    local pid remaining
    pid=$(app_pid check)
    [ -n "$pid" ] || return 0
    redirect_if_hosted "$pid"
    pid=$(app_pid quit)
    [ -n "$pid" ] || return 0
    echo "▸ Waiting for Tinycast (PID $pid) to quit…"
    for _ in {1..50}; do
        kill -0 "$pid" 2>/dev/null || break
        sleep 0.1
    done
    if kill -0 "$pid" 2>/dev/null; then
        fail "Tinycast did not exit. Quit it from the menu bar and retry."
    fi
    remaining=$(app_pid check)
    [ -z "$remaining" ] || fail "Tinycast reopened during the update. Quit it and retry."
}

launch_installed() {
    local pid
    pid=$(app_pid check)
    [ -n "$pid" ] || open "$DEST"
    for _ in {1..50}; do
        pid=$(app_pid ready)
        if [ -n "$pid" ]; then
            # A stale process can report the same path while still using the old executable.
            /usr/sbin/lsof -nP -a -p "$pid" -d txt "$DEST/Contents/MacOS/Tinycast" >/dev/null ||
                fail "Could not verify the installed executable for PID $pid. Quit Tinycast and retry."
            echo "✓ Tinycast $1 is running (PID $pid)"
            return
        fi
        sleep 0.2
    done
    fail "Tinycast $1 was installed but did not finish launching. Open $DEST manually."
}

main() {
    local app plist version tag
    command -v gh >/dev/null || fail "Install the GitHub CLI (brew install gh), then run: gh auth login"
    mkdir -p "$APPLICATIONS_DIR"
    [ -w "$APPLICATIONS_DIR" ] ||
        fail "Can't write to $APPLICATIONS_DIR. Use install-user.sh to install into ~/Applications."
    tag="${1:-$(gh release view --repo "$REPO" --json tagName -q .tagName)}"
    if [ "$(plutil -extract CFBundleShortVersionString raw "$DEST/Contents/Info.plist" 2>/dev/null)" = "${tag#v}" ] &&
        codesign --verify --deep --strict "$DEST" 2>/dev/null; then
        echo "✓ Tinycast ${tag#v} is already installed"
        return
    fi

    WORK="$(mktemp -d)"
    trap 'rm -rf "$WORK"' EXIT

    echo "▸ Downloading Tinycast ${tag}…"
    gh release download "$tag" --repo "$REPO" --pattern 'Tinycast-*.zip' --dir "$WORK"
    ditto -x -k "$WORK"/Tinycast-*.zip "$WORK"
    app="$WORK/Tinycast.app"
    spctl --assess --type execute "$app" || fail "The download is not a notarized build."
    plist="$app/Contents/Info.plist"
    if [ "$(plutil -extract CFBundleIdentifier raw "$plist")" != "$BUNDLE_ID" ] ||
        [ ! -x "$app/Contents/MacOS/Tinycast" ]; then
        fail "The download is missing the expected Tinycast app."
    fi
    version=$(plutil -extract CFBundleShortVersionString raw "$plist")

    quit_installed
    echo "▸ Installing $DEST"
    rm -rf "$DEST"
    ditto "$app" "$DEST"
    launch_installed "$version"
}

# With gh api | bash, children must never read the rest of the installer from stdin.
main "$@" </dev/null
