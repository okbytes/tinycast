#!/bin/bash
# Exercise the standalone GitHub installer with a disposable, windowless AppKit app.
set -euo pipefail

installer="$(cd "$(dirname "$0")/.." && pwd)/scripts/install.sh"
root=$(mktemp -d)
id="test.tinycast.installer.$(uuidgen)"
export HOME="$root/test home"
export PATH="$root/bin:$PATH"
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
sed "s/^BUNDLE_ID=.*/BUNDLE_ID=\"$id\"/" "$installer" > install.sh
grep -Fxq "BUNDLE_ID=\"$id\"" install.sh

swiftc -o Tinycast.app/Contents/MacOS/Tinycast - <<'SWIFT'
import AppKit
final class Delegate: NSObject, NSApplicationDelegate {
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
[ "$1 $2" = "release download" ]
if read -r line; then echo "Installer leaked script input: $line" >&2; exit 1; fi
case "$3" in
    v1.0.1) zip=Tinycast-1.0.1.zip ;;
    --repo) zip=Tinycast-1.0.2.zip ;;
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
if cat install.sh | HOME="$root/other home" /bin/bash > log 2>&1; then exit 1; fi
grep 'Quit the other copy' log
kill -0 "$first"
touch "$HOME/Applications/refuse"
if cat install.sh | /bin/bash > log 2>&1; then exit 1; fi
grep 'Tinycast did not exit' log
/usr/sbin/lsof -a -p "$first" -d txt "$dest/Contents/MacOS/Tinycast" >/dev/null
rm "$HOME/Applications/refuse"
cat install.sh | /bin/bash | grep 'Tinycast 1.0.2 is running'
if kill -0 "$first" 2>/dev/null; then exit 1; fi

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
if /bin/bash install.sh > log 2>&1; then exit 1; fi
grep 'Could not verify the installed executable' log
echo "Installer checks passed"
