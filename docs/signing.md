# Signing

Tinycast is signed with team `P4RDBS9676`, the paid Apple Developer account, and nothing else:

- **Debug builds** — Xcode's ⌘R and `scripts/install-dev.sh` — sign with **Apple Development**,
  which `project.yml` names as the default identity.
- **Release builds** sign with **Developer ID Application** and are notarized by
  `scripts/release.sh`, so they open on any Mac without a Gatekeeper warning.

A team is not optional. The keyboard helper's XPC check requires both ends to carry the same team
ID ([key-remap.md](features/key-remap.md)), and macOS keys the Accessibility and Input Monitoring
grants to the designated requirement, which a team identity keeps stable across rebuilds and
releases. A build signed some other way loses Hyper and asks for both grants again.

## Setup (once per Mac)

- **Every Mac that builds:** sign in to Xcode with the Apple ID (**Settings → Accounts**). Xcode
  makes the Apple Development certificate; `security find-identity -p codesigning -v` lists it.
- **The Mac that cuts releases**, additionally:
  1. In Xcode, **Settings → Accounts → Manage Certificates → + → Developer ID Application**.
  2. Create an App Store Connect **Team** API key (not an Individual key — Apple blocks
     Individual keys from `notarytool`) at **App Store Connect → Users and Access → Integrations →
     App Store Connect API → Team Keys**, with the **Developer** role. Download
     `AuthKey_<KEY_ID>.p8` and store it alongside its IDs outside the repo:

     ```sh
     mkdir -p -m 700 ~/.config/apple-notary
     mv ~/Downloads/AuthKey_<KEY_ID>.p8 ~/.config/apple-notary/
     cat <<'EOF' > ~/.config/apple-notary/config
     NOTARY_KEY_ID=<KEY_ID>
     NOTARY_ISSUER=<ISSUER_ID>
     EOF
     chmod 600 ~/.config/apple-notary/AuthKey_<KEY_ID>.p8 ~/.config/apple-notary/config
     ```

     Passing `--key` / `--key-id` / `--issuer` directly avoids the macOS Data Protection keychain,
     so notarization works with the lid closed or screen locked over a remote session, and the
     same directory is shared across repos. `NOTARY_KEY`, `NOTARY_KEY_ID`, `NOTARY_ISSUER`,
     `NOTARY_CONFIG`, and `NOTARY_PROFILE` override the defaults when set in the environment.

- **Macs that only install** need neither: `scripts/install.sh` needs only `gh`, logged in.

## Releasing

```sh
./scripts/release.sh          # build, verify, notarize, staple, tag, publish the next minor
./scripts/release.sh 1.0.0    # the same, under a version you name
./scripts/install.sh          # on any Mac: the latest release into ~/Applications
```

With no version, `release.sh` bumps the latest GitHub release's minor (v0.18.0 → 0.19.0), and
stops if it can't read one. It refuses a dirty tree or a version already tagged, signs Release
with Developer ID, runs `verify-signature.sh`, notarizes the zipped app with the App Store Connect
API key and staples the ticket, so the published zip opens offline. It then pushes the tag and attaches the zip to a GitHub
release on this private repo, with the commits since the last release as notes. The version it
stamps shows at the foot of the Settings sidebar; a Debug build always reads 0.1.0. `install.sh`
checks the download passes Gatekeeper before it replaces the installed copy, so a build that
skipped notarization never lands.

## Hardened runtime

**Release only**, on every target: `ENABLE_HARDENED_RUNTIME: YES`, which notarization requires.
Debug builds go without it; nothing local needs it. The flag is not part of the designated
requirement, so turning it on costs no Accessibility grant. Each entitlement in
`Tinycast/Tinycast.entitlements` earns its place:

| Entitlement | Without it |
| --- | --- |
| `com.apple.security.automation.apple-events` | Every Apple event is refused with `-1743` and no prompt — Get Info and the System Events–driven system actions die silently |
| `com.apple.security.device.camera` | The camera prompt never appears and access resolves as denied |
| `com.apple.security.personal-information.calendars` | `requestFullAccessToEvents()` returns `false` in milliseconds with no dialog, and Tinycast never appears under System Settings › Calendars |

**A usage string is not enough under the hardened runtime.** `tccd` checks the matching entitlement
*before* it prompts, and without it logs "requires entitlement … but it is missing" and denies on the
spot — no dialog, no error, status still `.notDetermined`. A grant saved before the hardened runtime
arrived keeps working, since `tccd` does not re-check it, which is why this surfaces only on fresh
installs. Adding a protected resource therefore means adding its usage string *and* its entitlement.

`RESOURCE_ENTITLEMENTS` in `scripts/verify-signature.sh` maps every protected resource's usage string
to its entitlement, including resources Tinycast does not use. That grants nothing — only
`Tinycast.entitlements` does, and a row whose usage string `Info.plist` doesn't declare is skipped. It
is there so a future feature that adds the usage string but forgets the entitlement fails the release
instead of shipping a prompt that can never appear.

Nothing else is needed: the only `dlopen` is Apple's own IOBluetooth, so library validation is left
on, and `node`, `ray` and shell commands are separate processes it never reaches. Bluetooth has no
hardened-runtime entitlement.

`./scripts/verify-signature.sh <path-to-.app>` asserts all of this — the runtime flag on the app *and*
on every binary in `Contents/Helpers`, an intact nested seal, no `get-task-allow`, and an
entitlement for every usage string `Info.plist` declares. `release.sh` runs it before notarizing:
a nested binary missing the runtime flag is the most common notarization rejection, and a usage string
missing its entitlement ships a permission that can never be granted.

## Moving from an older build

The first team-signed build replaces one signed without a team, so macOS treats it as a new app for
TCC: grant Accessibility and Input Monitoring once more. Every release after that keeps them.
