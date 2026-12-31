#!/bin/bash
# Exercise the standalone GitHub installer with a disposable, windowless AppKit app.
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
root=$(mktemp -d)
id="test.tinycast.installer.$(uuidgen)"
export HOME="$root/test home"
export PATH="$root/bin:$PATH"
# Never the real /Applications.
export APPLICATIONS_DIR="$HOME/Applications"
dest="$HOME/Applications/Tinycast.app"
cleanup() {
    for file in "$dest"/Contents/MacOS/Tinycast*; do
        [ -f "$file" ] || continue
        /usr/sbin/lsof -at -d txt "$file" | while read -r pid; do kill "$pid"; done || true
    done
    rm -rf "$root"
}
trap cleanup EXIT
cd "$root"
mkdir -p bin "$HOME" Tinycast.app/Contents/MacOS
sed "s/^BUNDLE_ID=.*/BUNDLE_ID=\"$id\"/" "$repo/scripts/install.sh" > install.sh
grep -Fxq "BUNDLE_ID=\"$id\"" install.sh

cat > main.swift <<'SWIFT'
import AppKit
final class Delegate: NSObject, NSApplicationDelegate {
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        let directory = Bundle.main.bundleURL.deletingLastPathComponent()
        let script = directory.appendingPathComponent("update.sh")
        guard FileManager.default.fileExists(atPath: script.path) else { return false }
        Task {
            try? await FolderCommandRunner.run(script: script, isExecutable: false, in: directory)
        }
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let flag = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("refuse")
        if FileManager.default.fileExists(atPath: flag.path) { return .terminateCancel }
        Thread.sleep(forTimeInterval: 0.4)
        return .terminateNow
    }
}
let app = NSApplication.shared
let delegate = Delegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
SWIFT
swiftc -o Tinycast.app/Contents/MacOS/Tinycast main.swift \
    "$repo/Tinycast/Platform/ToolRunner.swift" \
    "$repo/Tinycast/Features/CommandFolder/Service/FolderCommandRunner.swift"
plist=Tinycast.app/Contents/Info.plist
plutil -create xml1 "$plist"
plutil -insert CFBundleIdentifier -string "$id" "$plist"
plutil -insert CFBundleExecutable -string Tinycast "$plist"
plutil -insert CFBundlePackageType -string APPL "$plist"
plutil -insert LSUIElement -bool true "$plist"
for version in 1 2; do
    plutil -replace CFBundleVersion -string "$version" "$plist"
    plutil -replace CFBundleShortVersionString -string "1.0.$version" "$plist"
    codesign --force --sign - Tinycast.app
    ditto -c -k --keepParent Tinycast.app "Tinycast-1.0.$version.zip"
done

cat > bin/gh <<'SH'
#!/bin/bash
set -eu
if [ "$1" = api ]; then cat install.sh; exit; fi
if [ "$1 $2" = "release view" ]; then echo v1.0.2; exit; fi
[ "$1 $2" = "release download" ]
if read -r line; then echo "Installer leaked script input: $line" >&2; exit 1; fi
case "$3" in
    v1.0.1) zip=Tinycast-1.0.1.zip ;;
    v1.0.2) zip=Tinycast-1.0.2.zip ;;
    *) exit 1 ;;
esac
cp "$zip" "${!#}/"
SH
cat > bin/spctl <<'SH'
#!/bin/bash
exec codesign --verify "$4"
SH
chmod +x bin/*
cat install.sh | /bin/bash -s v1.0.1 | grep 'Tinycast 1.0.1 is running'
first=$(/usr/sbin/lsof -at -d txt "$dest/Contents/MacOS/Tinycast")
cat install.sh | /bin/bash -s v1.0.1 | grep 'Tinycast 1.0.1 is already installed'
/usr/sbin/lsof -a -p "$first" -d txt "$dest/Contents/MacOS/Tinycast" >/dev/null
if cat install.sh | APPLICATIONS_DIR="$root/other home/Applications" /bin/bash > log 2>&1; then exit 1; fi
grep 'Quit the other copy' log
kill -0 "$first"
touch "$HOME/Applications/refuse"
if cat install.sh | /bin/bash > log 2>&1; then exit 1; fi
grep 'Tinycast did not exit' log
/usr/sbin/lsof -a -p "$first" -d txt "$dest/Contents/MacOS/Tinycast" >/dev/null
rm "$HOME/Applications/refuse"

# The app itself must be the reader of the pipe that closes during the update.
cat > "$HOME/Applications/update.sh" <<'CMD'
cd "${0:h}/../.."
export HOME="$PWD/test home" PATH="$PWD/bin:$PATH"
export APPLICATIONS_DIR="$HOME/Applications"
gh api installer | /bin/bash
echo "$?" > update-status
CMD
/usr/bin/open "$dest"
for _ in {1..200}; do
    [ -s update-status ] && break
    sleep 0.1
done
rm "$HOME/Applications/update.sh"
grep -x 0 update-status
grep 'Tinycast 1.0.2 is running' "$HOME/Library/Logs/$id/install.log"
if kill -0 "$first" 2>/dev/null; then exit 1; fi
/usr/sbin/lsof -at -d txt "$dest/Contents/MacOS/Tinycast" >/dev/null
test "$(plutil -extract CFBundleShortVersionString raw "$dest/Contents/Info.plist")" = 1.0.2

# Leave a live process with the right path but a different executable on disk.
cat > bin/open <<'SH'
#!/bin/bash
set -eu
/usr/bin/open "$1"
exe="$1/Contents/MacOS/Tinycast"
for _ in {1..50}; do
    if /usr/sbin/lsof -a -d txt "$exe" >/dev/null; then
        mv "$exe" "$exe.old"
        cp "$exe.old" "$exe"
        exit 0
    fi
    sleep 0.1
done
exit 1
SH
chmod +x bin/open
if /bin/bash install.sh v1.0.1 > log 2>&1; then exit 1; fi
grep 'Could not verify the installed executable' log
echo "Installer checks passed"
