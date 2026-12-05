# Tinycast

Native macOS 27+ (Apple silicon, Swift 6) menu-bar launcher. SwiftUI + AppKit, zero third-party dependencies. `Tinycast.xcodeproj` is generated from `project.yml` via `xcodegen generate`.

## Commands

- Lint: `./scripts/lint.sh`
- Tests: `./scripts/run-tests.sh` (or `./scripts/run-tests.sh <harness-name>`)
- Debug build: `xcodebuild build -project Tinycast.xcodeproj -scheme Tinycast -configuration Debug CODE_SIGNING_ALLOWED=NO`
- Regenerate project after adding files or editing `project.yml`: `xcodegen generate`

## Core rules

- Latest-only (macOS 27+): migrate APIs directly; never add backwards-compatibility shims or migrations unless asked.
- Never edit `DesignSystem/Scrolling/EdgeDissolve.swift`, `ThinScrollbar.swift`, `*.generated.swift`, or `Resources/EmojiKeywords/`.
- Key persisted state by `Bundle.main.bundleIdentifier` (Debug uses `com.tinycast.app.dev`); keep resident RAM under 100 MB.
- Comments are rare, one line, <= 100 chars, explaining *why* only — never stacked consecutive lines.
