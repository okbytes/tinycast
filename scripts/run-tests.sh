#!/bin/bash
# The test suite. There is no XCTest target: each harness compiles the shipped sources it guards,
# so a harness that stops compiling means a decision leaked out of a pure layer. See docs/testing.md.
#
# Never join a compile and its run with `&&`: `set -e` ignores a failure in a non-final AND-OR list
# member, which is how CI reported success over a harness that had not compiled since phase 10.

set -uo pipefail

# Absolute: the workers re-enter this script after the cd, where a relative $0 would not resolve.
SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
cd "$(dirname "$0")/.." || exit 1

if [ "${1:-}" = "--exec" ]; then
    BIN="${TINYCAST_TEST_BIN:?missing harness directory}"
else
    BIN=$(mktemp -d "${TMPDIR:-/tmp}/tinycast-harness.XXXXXX") || exit 1
    export TINYCAST_TEST_BIN="$BIN"
    trap 'rm -rf "$BIN"' EXIT
fi

# `--exec` is the worker half: xargs re-enters here once per queued harness.
if [ "${1:-}" = "--exec" ]; then
    shift
    name=$1 opt=$2
    shift 2
    : > "$BIN/$name.running"
    trap 'rm -f "$BIN/$name.running" "$BIN/$name.time"' EXIT
    fail() {
        printf '\033[31mFAIL\033[0m  %-25s %s\n' "$name" "$1"
        : > "$BIN/$name.failed"
        exit 0
    }
    TIMEFORMAT=%1R
    if ! compiled=$( { time swiftc -swift-version 6 "$opt" "$@" "Tests/$name.swift" -o "$BIN/$name" > "$BIN/$name.log" 2>&1; } 2>&1 ); then
        fail "did not compile"
    fi
    { time "$BIN/$name" > "$BIN/$name.log" 2>&1; } 2> "$BIN/$name.time" &
    pid=$!
    # macOS ships no `timeout`, so the worker polls; a wedged harness must fail, not stall the suite.
    ticks=0
    while kill -0 "$pid" 2>/dev/null; do
        if [ "$ticks" -ge $((TINYCAST_TEST_TIMEOUT * 5)) ]; then
            { pkill -KILL -P "$pid"; kill -KILL "$pid"; wait "$pid"; } 2>/dev/null
            printf '\n[run-tests] killed after %ss without finishing\n' "$TINYCAST_TEST_TIMEOUT" >> "$BIN/$name.log"
            fail "timed out after ${TINYCAST_TEST_TIMEOUT}s"
        fi
        ticks=$((ticks + 1))
        sleep 0.2
    done
    wait "$pid"
    status=$?
    took=$(< "$BIN/$name.time")
    if [ "$status" -gt 128 ]; then fail "crashed (signal $((status - 128))) after ${took}s"; fi
    if [ "$status" -ne 0 ]; then fail "assertion failed after ${took}s"; fi
    printf '\033[32mok\033[0m    %-25s %5ss  \033[2m(compile %ss)\033[0m\n' "$name" "$took" "$compiled"
    exit 0
fi

QUEUE="$BIN/queue"
: > "$QUEUE"
rm -f "$BIN"/*.failed "$BIN"/*.running

failed=()
ran=0
only="${1:-}"

# `--index` merges each harness's compile command into .compile instead of running anything.
# xcodebuild never compiles the harnesses, so without this nothing in Tests/ resolves in an editor.
# The source lists below are the only copy, which is why this lives here rather than in its own script.
emit_db=0
DB="$BIN/compile-db.json"
if [ "$only" = "--index" ]; then
    emit_db=1
    only=""
    printf '[' > "$DB"
fi

# run [slow] [-O] [index] <name> <source...> — queue the harness. `slow` dispatches it in the first
# wave; `index` claims editor flags for a harness that is compiled by hand rather than by the suite.
run() {
    local opt=-Onone pri=1 index_only=0
    while :; do
        case "$1" in
            slow)  pri=0; shift;;
            -O)    opt=-O; shift;;
            index) index_only=1; shift;;
            *)     break;;
        esac
    done
    local name=$1
    shift
    if [ -n "$only" ] && [ "$name" != "$only" ]; then return 0; fi
    if [ "$index_only" -eq 1 ] && [ "$emit_db" -eq 0 ]; then return 0; fi
    ran=$((ran + 1))

    # Absolute paths throughout: sourcekit-lsp resolves the command itself and does not apply
    # `directory` to relative arguments, so a relative path there silently yields no index.
    if [ "$emit_db" -eq 1 ]; then
        local sources=()
        for source in "$@" "Tests/$name.swift"; do sources+=("$PWD/$source"); done
        [ "$ran" -gt 1 ] && printf ',' >> "$DB"
        printf '{"directory":"%s","command":"swiftc -swift-version 6 -sdk %s' \
            "$PWD" "$(xcrun --show-sdk-path --sdk macosx)" >> "$DB"
        printf ' %s' "${sources[@]}" >> "$DB"
        # Claim every file under `Tests/`: the harness and any helper compiled beside it. A shipped
        # source stays unclaimed, because it would get this short command instead of the app's full
        # one and `.compile` is last-wins — but the app never compiles anything in `Tests/`.
        local claimed=""
        for source in "${sources[@]}"; do
            case "$source" in *"/Tests/"*) claimed="$claimed${claimed:+,}\"$source\"";; esac
        done
        printf '","files":[%s]}' "$claimed" >> "$DB"
        return 0
    fi

    # xargs splits the queue on whitespace, so no harness source path may contain a space.
    printf '%s %s %s %s\n' "$pri" "$name" "$opt" "$*" >> "$QUEUE"
}

L=Tinycast/Features/Launcher/Model
run slow -O fuzz-test      $L/FuzzyMatch.swift $L/ScriptRomanization.swift \
                           $L/LauncherMatch.swift $L/EntryNaming.swift $L/LauncherOrder.swift \
                           $L/LauncherRankingStore.swift $L/LauncherSuggestions.swift
run ranking-test           $L/FuzzyMatch.swift $L/ScriptRomanization.swift \
                           $L/LauncherMatch.swift $L/LauncherRankingStore.swift
run scopes-test            $L/SearchScopes.swift
run app-name-test          Tinycast/Platform/AppDisplayName.swift \
                           Tinycast/Platform/BundleLocalization.swift \
                           $L/FuzzyMatch.swift
run launcher-file-test     $L/LauncherFileFormat.swift \
                           Tinycast/Features/Settings/Model/SettingsFileJSON.swift
run launcher-settings-file-test \
                           $L/LauncherFileFormat.swift $L/CommandID.swift $L/CommandCatalog.swift \
                           Tinycast/Features/Launcher/Service/LauncherSettingsFile.swift \
                           Tinycast/Features/Launcher/Service/AliasStore.swift \
                           Tinycast/Features/Launcher/Service/VisibilityStore.swift \
                           Tinycast/Features/Settings/SettingsTab.swift \
                           Tinycast/Features/Settings/AppSettingsKey.swift \
                           Tinycast/Features/Settings/Model/*.swift \
                           Tinycast/Features/HotKeys/Service/HotKeySettingsFile.swift \
                           Tinycast/Features/HotKeys/Service/KeyShortcut.swift \
                           Tinycast/Features/HotKeys/Model/HotKeyAction.swift \
                           Tinycast/Features/HotKeys/Model/HotKeyBinding.swift \
                           Tinycast/Features/HotKeys/Model/HotKeySpelling.swift \
                           Tinycast/Features/HotKeys/Model/DoubleTapModifier.swift \
                           Tinycast/Features/HotKeys/Model/ModifierKey.swift \
                           Tinycast/Features/HotKeys/Model/HyperKey.swift \
                           Tinycast/Platform/ASCIIKeyboardLayout.swift \
                           Tinycast/Platform/LinkDestination.swift \
                           Tinycast/Features/SystemActions/Model/SystemAction.swift \
                           Tinycast/Features/WindowManagement/Model/WindowCommand.swift
run folder-command-test    Tinycast/Features/CommandFolder/Model/*.swift
run calc-test              Tinycast/Features/Calculator/Model/*.swift
run currency-rate-test     Tinycast/Features/Calculator/Model/*.swift \
                           Tinycast/Features/Calculator/Service/CurrencyRateStore.swift \
                           Tinycast/Platform/AppPaths.swift
run index calc-performance Tinycast/Features/Calculator/Model/*.swift
run calendar-test          Tinycast/Features/Calendar/Model/*.swift
run google-tasks-test      Tinycast/Features/Calendar/Model/*.swift \
                           Tinycast/Features/Calendar/Service/GoogleKeychain.swift \
                           Tinycast/Features/Calendar/Service/GoogleLoopbackServer.swift \
                           Tinycast/Features/Calendar/Service/GoogleOAuthClient.swift \
                           Tinycast/Features/Calendar/Service/GoogleTasksClient.swift \
                           Tinycast/Features/Calendar/Service/GoogleTasksStore.swift \
                           Tinycast/Platform/NotificationToken.swift
DERIVATIVE=Tinycast/Platform/Images/ImageDerivative.swift
run clipboard-test         Tinycast/Features/Clipboard/Model/ClipboardStore.swift \
                           Tinycast/Features/Clipboard/Model/ClipboardFilter.swift \
                           Tinycast/Features/Clipboard/Model/ClipboardFileKind.swift \
                           Tinycast/Features/Clipboard/Model/ColorValue.swift \
                           Tinycast/Features/Clipboard/Model/ColorFormat.swift \
                           Tinycast/Features/Clipboard/Model/ColorSpaces.swift $DERIVATIVE
run pin-slots-test         Tinycast/Features/Clipboard/Model/PinSlots.swift
# `LINK` is the URL detector a drag payload builds its link with, rather than a second one.
LINK=Tinycast/Platform/LinkDestination.swift
run clipboard-search-test  Tinycast/Features/Clipboard/Model/*.swift $LINK $DERIVATIVE
run paste-sequence-test    Tinycast/Features/Clipboard/Model/*.swift $LINK $DERIVATIVE
run clipboard-text-test    Tinycast/Features/Clipboard/Model/*.swift $LINK $DERIVATIVE \
                           Tinycast/Features/Clipboard/Service/ClipboardTextExtractor.swift \
                           Tinycast/Features/Clipboard/Service/ClipboardTextIndexer.swift \
                           Tinycast/Features/Clipboard/Service/ClipboardTextWorker.swift \
                           Tinycast/Platform/ProcessExit.swift
run image-thumbnail-test   Tinycast/Platform/Images/ImageThumbnail.swift $DERIVATIVE \
                           Tinycast/Platform/Images/ThumbnailCache.swift Tinycast/Platform/ProcessExit.swift \
                           Tinycast/Features/Clipboard/Service/ImageThumbnailWriter.swift
run quick-look-test        Tinycast/Platform/QuickLookPolicy.swift
run pasteboard-test        Tinycast/Features/Clipboard/UI/ClipboardEditField.swift \
                           Tinycast/Platform/PasteboardFiles.swift \
                           Tinycast/Features/Clipboard/Model/ClipboardStore.swift \
                           Tinycast/Features/Clipboard/Model/ClipboardFilter.swift \
                           Tinycast/Features/Clipboard/Model/ClipboardFileKind.swift \
                           Tinycast/Features/Clipboard/Model/ColorValue.swift \
                           Tinycast/Features/Clipboard/Model/ColorFormat.swift \
                           Tinycast/Features/Clipboard/Model/ColorSpaces.swift $DERIVATIVE \
                           Tinycast/Features/Clipboard/Service/ClipboardManager.swift \
                           Tinycast/Features/Clipboard/Service/Paster.swift
run index clipboard-file-performance \
                           Tinycast/Platform/PasteboardFiles.swift \
                           Tinycast/Features/Clipboard/Model/ClipboardStore.swift \
                           Tinycast/Features/Clipboard/Model/ClipboardFilter.swift \
                           Tinycast/Features/Clipboard/Model/ClipboardFileKind.swift \
                           Tinycast/Features/Clipboard/Model/ColorValue.swift \
                           Tinycast/Features/Clipboard/Model/ColorFormat.swift \
                           Tinycast/Features/Clipboard/Model/ColorSpaces.swift $DERIVATIVE \
                           Tinycast/Features/Clipboard/Service/ClipboardManager.swift
run emoji-test             Tinycast/Features/Emoji/Model/EmojiCatalog.swift \
                           Tinycast/Features/Emoji/Model/EmojiGridGeometry.swift \
                           Tinycast/Features/Emoji/Model/EmojiData.generated.swift
run emoji-search-test      Tinycast/Features/Emoji/Model/EmojiCatalog.swift \
                           Tinycast/Features/Emoji/Model/EmojiData.generated.swift \
                           Tinycast/Features/Emoji/Service/EmojiIndex.swift \
                           Tinycast/Features/Emoji/Service/FrequentEmojiStore.swift \
                           Tinycast/Features/Emoji/Service/PinnedEmojiStore.swift \
                           Tinycast/Features/Launcher/Model/FuzzyMatch.swift \
                           Tinycast/Platform/AppPaths.swift Tinycast/Platform/Memo.swift
run index emoji-search-performance \
                           Tinycast/Features/Emoji/Model/EmojiCatalog.swift \
                           Tinycast/Features/Emoji/Model/EmojiData.generated.swift \
                           Tinycast/Features/Emoji/Service/EmojiIndex.swift \
                           Tinycast/Features/Emoji/Service/FrequentEmojiStore.swift \
                           Tinycast/Features/Launcher/Model/FuzzyMatch.swift \
                           Tinycast/Platform/AppPaths.swift Tinycast/Platform/Memo.swift
run palette-selection-test Tinycast/Features/PaletteRowIndex.swift \
                           Tinycast/Features/Emoji/Model/EmojiGridGeometry.swift
run appearance-test        Tinycast/Platform/Appearance.swift \
                           Tinycast/DesignSystem/Theme.swift
run palette-placement-test Tinycast/Platform/Appearance.swift \
                           Tinycast/DesignSystem/Theme.swift \
                           Tinycast/Palette/PalettePlacement.swift
run palette-menu-click-test Tinycast/Platform/Appearance.swift \
                           Tinycast/DesignSystem/Theme.swift \
                           Tinycast/Platform/WindowLevel.swift \
                           Tinycast/Platform/NotificationToken.swift \
                           Tinycast/DesignSystem/Interaction/KeyboardFocus.swift \
                           Tinycast/Palette/PalettePanel.swift
run scroll-reveal-test     Tinycast/DesignSystem/Scrolling/SelectionReveal.swift
run keyboard-focus-test    Tinycast/DesignSystem/Interaction/KeyboardFocus.swift
run palette-escape-test    Tinycast/Palette/PaletteMode.swift \
                           Tinycast/Palette/PaletteEscapeAction.swift \
                           Tinycast/Palette/CommandEscapeTap.swift Tinycast/Platform/KeyEventTap.swift \
                           Tinycast/Features/Settings/EscapeKeyBehavior.swift
run palette-navigation-test Tinycast/Palette/PaletteState.swift \
                           Tinycast/Palette/PaletteShortcut.swift \
                           Tinycast/DesignSystem/Scrolling/ScrollIntent.swift \
                           Tinycast/Palette/PaletteMode.swift \
                           Tinycast/Palette/HoverArming.swift \
                           Tinycast/Features/Emoji/Model/EmojiCatalog.swift \
                           Tinycast/Features/Clipboard/Model/ClipboardStore.swift \
                           Tinycast/Features/Clipboard/Model/ClipboardFilter.swift \
                           Tinycast/Features/Clipboard/Model/ClipboardFileKind.swift \
                           Tinycast/Features/Clipboard/Model/ColorValue.swift \
                           Tinycast/Features/Clipboard/Model/ColorFormat.swift \
                           Tinycast/Features/Clipboard/Model/ColorSpaces.swift $DERIVATIVE
run palette-filter-test    Tinycast/Palette/PaletteMode.swift \
                           Tinycast/Palette/PaletteFilterAction.swift
run action-menu-search-test Tinycast/Palette/ActionMenuSearchQuery.swift \
                            Tinycast/Features/Launcher/Model/FuzzyMatch.swift
run palette-shortcut-test  Tinycast/Palette/PaletteShortcut.swift
run ascii-layout-test      Tinycast/Platform/ASCIIKeyboardLayout.swift
run palette-tab-test       Tinycast/Palette/PaletteMode.swift \
                           Tinycast/Palette/PaletteTabAction.swift
run command-escape-tap-test Tinycast/Palette/CommandEscapeTap.swift Tinycast/Platform/KeyEventTap.swift
run key-remap-test         Tinycast/Features/KeyRemap/Model/*.swift \
                           Tinycast/Features/KeyRemap/Helper/HelperMailbox.swift \
                           Tinycast/Features/HotKeys/Model/HyperKey.swift
run dictionary-test        Tinycast/Features/Dictionary/Model/DictionaryEntry.swift \
                           Tinycast/Features/Dictionary/Model/DictionaryMarkup.swift
run hotkey-test            Tinycast/Features/HotKeys/Model/DoubleTapModifier.swift \
                           Tinycast/Features/HotKeys/Model/ModifierKey.swift \
                           Tinycast/Features/HotKeys/Model/ModifierKeyDetector.swift \
                           Tinycast/Features/HotKeys/Model/DoubleTapDetector.swift \
                           Tinycast/Features/HotKeys/Model/HotKeyBinding.swift \
                           Tinycast/Features/HotKeys/Model/HotKeySpelling.swift \
                           Tinycast/Features/HotKeys/Model/HyperKey.swift \
                           Tinycast/Platform/ASCIIKeyboardLayout.swift \
                           Tinycast/Features/HotKeys/Service/KeyShortcut.swift \
                           Tinycast/Features/HotKeys/Model/HotKeyAction.swift \
                           Tinycast/Features/Launcher/Model/CommandID.swift \
                           Tinycast/Features/SystemActions/Model/SystemAction.swift \
                           Tinycast/Features/WindowManagement/Model/WindowCommand.swift
run hotkey-registration-test Tinycast/Features/HotKeys/Model/*.swift \
                           Tinycast/Features/HotKeys/Service/KeyShortcut.swift \
                           Tinycast/Features/HotKeys/Service/HotKeyCenter.swift \
                           Tinycast/Features/HotKeys/Service/HotKeyManager.swift \
                           Tinycast/Features/HotKeys/Service/ShortcutCaptureSession.swift \
                           Tinycast/Features/HotKeys/Service/SystemShortcutTap.swift Tinycast/Platform/KeyEventTap.swift \
                           Tinycast/Features/HotKeys/Service/ModifierTapMonitor.swift \
                           Tinycast/Platform/ASCIIKeyboardLayout.swift Tinycast/Platform/HealthTicker.swift \
                           Tinycast/Platform/NotificationToken.swift Tinycast/Features/Launcher/Model/CommandID.swift \
                           Tinycast/Features/CommandFolder/Model/FolderCommand.swift \
                           Tinycast/Features/SystemActions/Model/SystemAction.swift \
                           Tinycast/Features/WindowManagement/Model/WindowCommand.swift
run callout-test          Tinycast/Platform/Appearance.swift \
                           Tinycast/DesignSystem/Theme.swift \
                           Tinycast/Features/HotKeys/UI/CalloutPlacement.swift
run icon-cache-test        Tinycast/Platform/Appearance.swift \
                           Tinycast/Platform/Images/IconCache.swift
run entry-icon-test        Tinycast/Platform/Appearance.swift \
                           Tinycast/Platform/Images/IconCache.swift \
                           Tinycast/Platform/Images/FileIconStamp.swift
run system-action-test     Tinycast/Features/SystemActions/Model/SystemAction.swift
run window-command-test    Tinycast/Features/WindowManagement/Model/WindowCommand.swift \
                           Tinycast/Features/WindowManagement/Model/WindowPlacementEngine.swift \
                           Tinycast/Features/WindowManagement/Model/WindowActionMemory.swift
run dock-recovery-test     Tinycast/Features/WindowManagement/Model/WindowCommand.swift \
                           Tinycast/Features/WindowManagement/Model/WindowPlacementEngine.swift \
                           Tinycast/Features/WindowManagement/Service/AXWindowAccess.swift
run window-file-test       Tinycast/Features/WindowManagement/Model/WindowCommand.swift \
                           Tinycast/Features/WindowManagement/Model/WindowManagementFileFormat.swift \
                           Tinycast/Features/Settings/Model/SettingsFileJSON.swift
run app-installation-test  Tinycast/Features/Launcher/Service/AppLauncher.swift
run uninstall-test         Tinycast/Features/Uninstall/Model/UninstallTarget.swift \
                           Tinycast/Features/Uninstall/Model/UninstallSearchRoot.swift \
                           Tinycast/Features/Uninstall/Model/UninstallRules.swift \
                           Tinycast/Features/Uninstall/Model/UninstallProtection.swift \
                           Tinycast/Features/Uninstall/Model/UninstallPlan.swift
run settings-backup-test   Tinycast/Features/Settings/AppSettingsKey.swift \
                           Tinycast/Features/Backup/Model/SettingsBackupCoverage.swift
run settings-file-test     Tinycast/Features/Settings/AppSettingsKey.swift \
                           Tinycast/Features/Settings/Model/*.swift \
                           Tinycast/Features/Settings/Service/SettingsFileMonitor.swift \
                           Tinycast/Features/Settings/Service/SettingsFileRepository.swift \
                           Tinycast/Platform/AppPaths.swift
run backup-archive-test    Tinycast/Platform/AppPaths.swift \
                           Tinycast/Features/Backup/Model/BackupArchive.swift \
                           Tinycast/Features/Backup/Model/BackupBundle.swift \
                           Tinycast/Features/Backup/Model/BackupCategory.swift \
                           Tinycast/Features/Backup/Model/BackupClipboardItem.swift \
                           Tinycast/Features/Backup/Model/BackupManifest.swift \
                           Tinycast/Features/Backup/Service/BackupStaging.swift
run settings-history-test  Tinycast/Features/Settings/SettingsTab.swift \
                           Tinycast/Features/Settings/SettingsHistory.swift \
                           Tinycast/Features/Settings/SettingsAnchor.swift \
                           Tinycast/Features/Settings/SettingsNavigationState.swift \
                           Tinycast/Features/Settings/SettingsSearchCatalog.swift \
                           $L/FuzzyMatch.swift

if [ "$emit_db" -eq 1 ]; then
    printf ']\n' >> "$DB"
    [ -f .compile ] || echo '[]' > .compile
    bun -e '
const fs = require("node:fs");
const [comp, db] = process.argv.slice(1);
const existing = JSON.parse(fs.readFileSync(comp, "utf8"));
const harnesses = JSON.parse(fs.readFileSync(db, "utf8"));
const kept = existing.filter((e) => !(e.files || []).some((f) => f.includes("/Tests/")));
fs.writeFileSync(comp, JSON.stringify([...kept, ...harnesses], null, 1));
console.log(harnesses.length + " harness entries indexed into .compile");
' .compile "$DB"
    exit 0
fi

if [ "$ran" -eq 0 ]; then
    echo "No harness named '$only'." >&2
    exit 2
fi

# `sort -s` is stable, so the slow harnesses lead and everything else keeps its declaration order.
JOBS="${TINYCAST_TEST_JOBS:-4}"
export TINYCAST_TEST_TIMEOUT="${TINYCAST_TEST_TIMEOUT:-300}"
started=$SECONDS

# Numbers each result, and names what is still running whenever the output goes quiet.
report() {
    local finished=0 line asked running file
    while :; do
        asked=$SECONDS
        if IFS= read -r -t 15 line; then
            case "$line" in "dispatch "*) return "${line#dispatch }";; esac
            finished=$((finished + 1))
            printf '[%*d/%d] %s\n' "${#ran}" "$finished" "$ran" "$line"
            continue
        fi
        # Bash 3.2 returns the same status for a timeout and EOF; only EOF comes back at once.
        if [ $((SECONDS - asked)) -lt 10 ]; then return 1; fi
        running=""
        for file in "$BIN"/*.running; do
            [ -e "$file" ] && running="$running $(basename "$file" .running)"
        done
        printf '        \033[2mstill running after %ds:%s\033[0m\n' $((SECONDS - started)) "$running"
    done
}

# Without this the suite reports "all passed" whenever dispatch itself dies and no harness ran.
if ! { sort -s -k1,1n "$QUEUE" | cut -d' ' -f2- | xargs -P "$JOBS" -L1 "$SELF" --exec; echo "dispatch $?"; } | report; then
    echo "harness dispatch failed; no result below can be trusted" >&2
    exit 1
fi
elapsed=$((SECONDS - started))

# A compiler diagnostic is far longer than PIPE_BUF, so the workers log it and it is replayed here.
while read -r _ name _; do
    if [ -f "$BIN/$name.failed" ]; then failed+=("$name"); fi
done < "$QUEUE"

if [ ${#failed[@]} -gt 0 ]; then
    for name in "${failed[@]}"; do
        printf '\n\033[31m--- %s ---\033[0m\n' "$name"
        cat "$BIN/$name.log"
    done
    printf '\n\033[31mFAILED\033[0m  %d of %d harness(es) failed in %ds: %s\n' \
        "${#failed[@]}" "$ran" "$elapsed" "${failed[*]}" >&2
    exit 1
fi
printf '\n\033[32mPASSED\033[0m  All %d harness(es) passed in %ds.\n' "$ran" "$elapsed"
