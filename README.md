# Tinycast

**A tiny, fully native macOS launcher. One hotkey, everything you reach for all day, under 100 MB of
RAM.**

<p align="center">
  <img alt="Swift 6.0"
       src="https://img.shields.io/badge/Swift-6.0-F05138?style=flat&logo=swift&logoColor=white">
  <img alt="macOS 27 or later on Apple silicon"
       src="https://img.shields.io/badge/macOS-27%2B-000000?style=flat&logo=apple&logoColor=white">
  <a href="LICENSE">
    <img alt="License: AGPL-3.0"
         src="https://img.shields.io/badge/License-AGPL--3.0-3DA639?style=flat"></a>
</p>

SwiftUI and AppKit, **zero third-party dependencies**, no Electron and no telemetry. Free, open
source, and staying that way.

<p align="center">
  <img src="docs/screenshot.png" alt="Tinycast command palette" width="720">
</p>

## Features

- **App launcher** — fuzzy-search and launch anything, see what's running, quit an app
  or every app at once.
- **Global hotkey** — one shortcut summons the palette from anywhere.
- **Per-app hotkeys** — bind a key to an app; press it to focus the app, launching it if needed.
- **Dictionary** — look a word up with the Define Word command, read from the Mac's own dictionaries.
- **Clipboard history** — text, images and files, searchable, pasted back into the app you were using.
- **Calculator** — do math, unit, daily currency and crypto conversions inline, right in the palette.
- **Command folder** — scripts and link files in a folder become launcher commands, with aliases and
  global hotkeys.
- **Window management** — Rectangle-style actions: Half, which flips sides on repeat, Maximize,
  Center at a width you choose, and edge moves.
- **System actions** — lock, sleep, restart, empty trash, toggle appearance, Bluetooth, hidden files,
  and more.
- **Emoji picker** — a searchable emoji grid, one keystroke away.
- **Key overrides** — Caps Lock as Escape on tap, modifiers on hold and H J K L arrows; Right Command and
  Right Option as Hyper, Meh or any other chord.
- **One settings file** — settings, shortcuts and aliases live in `~/.config/tinycast/settings.json`; edit
  it, or import another Mac's.

## Install

Releases are notarized builds attached to this private repo's GitHub releases. On any Mac with
`gh` logged in, this installs the latest into `~/Applications`, or updates it in place:

```sh
gh api repos/okbytes/tinycast/contents/scripts/install.sh -H "Accept: application/vnd.github.raw" | bash
```

You can run this from a Tinycast command. If the installed files match the release, Tinycast
keeps running. When Tinycast updates itself, the installer sends progress and errors to
`~/Library/Logs/com.tinycast.app/install.log` before asking the app to quit.

In a checkout, `./scripts/install.sh` does the same. Cutting a release and the one-time signing setup
are in [docs/signing.md](docs/signing.md); a Dev build from the checkout is
`./scripts/install-dev.sh` ([docs/development.md](docs/development.md)).

## Permissions

Tinycast needs **Accessibility** to paste into another app or move its windows. Check
**Settings → General** to see whether macOS allows all apps or only selected ones. Keyboard
remapping has separate [driver and Input Monitoring requirements](docs/features/key-remap.md).

## Using it

1. Open **Settings → General** and record a global shortcut to summon Tinycast.
2. Press it anywhere → the palette floats in. Type to filter, **↵** to launch.
3. **Tab** switches between Apps and Clipboard; **↑/↓** move, **Esc** dismisses.
4. **Settings → Applications** or **Commands** — record a global shortcut for any row.

In Clipboard History, **⌘E** edits a text entry and **⌘Y** opens Quick Look for an image or
supported file. A copied screenshot includes a temporary file URL for terminals that accept paths.

Try `3 kg plus 500 g`, `what is 20% of 50?` or `120 split 4 ways` in the launcher.
Currency answers include the date of the rates and a refresh button.

## Building from source

See **[docs/development.md](docs/development.md)** for the toolchain, build and packaging
workflows. **[docs/](docs/README.md)** indexes everything else — architecture, engineering
standards, the design system and one document per feature.

## License

[AGPL-3.0](LICENSE)
