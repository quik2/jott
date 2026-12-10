# Distributing Jott

How a maintainer builds a release: a signed, notarized app published as a
GitHub release, which new users download as a disk image and installed copies
update to by themselves. Building Jott for yourself does not need any of this;
see the README.

## Releasing

One command does all of it:

```bash
Tools/release.sh 0.4.0            # or: make release VERSION=0.4.0
Tools/release.sh --dry-run 0.4.0  # everything that stays on this Mac
```

It needs Xcode signed in to the developer account (see "Through the Xcode
account instead" below for the one-time setup), an Apple Development
identity in the keychain, `gh` signed in, a clean tree, a `## 0.4.0` section
in `CHANGELOG.md`, and a version greater than the latest `v*` tag. In order,
it:

1. Builds an optimized app with the update helper nested in
   `Contents/Helpers/JotUpdater`, and checks it: arm64 only, system libraries
   only, both models present, `Tools/verify-privacy.sh`.
2. Stamps the version and the repository (`gh repo view`) into `Info.plist`
   (`CFBundleShortVersionString`, `CFBundleVersion`, `JotUpdateRepository`).
   The repository key is what turns updates on in that build.
3. Makes an `.xcarchive` and has Xcode sign it with the account's Developer
   ID and upload it for notarization, then waits for the stapled app
   (`xcodebuild -exportNotarizedApp`). Xcode re-signs the nested helper
   before the app, keeping its identifier and hardened runtime.
4. Checks the app and the helper: `codesign --verify --deep --strict`, same
   team, the helper's identifier and hardened runtime, `spctl` says
   "Notarized Developer ID", `stapler validate`.
5. Builds the release files: `Jott-<v>.dmg` for new users
   (`Tools/make-dmg.sh`), and for updates `Jott-<v>.update.zip` (the app
   without its model files, a few MB), `Jott-<v>.full.zip` (the whole app,
   used when the models change) and `Jott-<v>.update.json` (sizes and
   SHA-256s, written by `JotUpdater manifest`).
6. Runs the update checks against its own files (`JotUpdater verify-release`)
   and stops if any fails.
7. Tags `v<version>`, pushes the tag and creates the GitHub release with the
   four files and the changelog section, plus their SHA-256s, as notes.

`--dry-run` does steps 1, 2 and 4 to 6 without contacting Apple or GitHub:
Xcode re-signs the archive locally with the development identity in place of
notarizing, so the self-test fails exactly the Developer ID and
notarization checks, as it should. It does not tag, push or publish, and it
reports uncommitted changes and a missing changelog section instead of
stopping. Everything lands in `build/release-<version>/`.

Do not delete or replace a published release's files: installed copies
download them by name and check them against `update.json`. Publish a new
version instead.

The sections below are the older manual routes, kept for reference and for
building a disk image without publishing.

## What a user needs

Only the DMG: no servers, no account. The optional Polish model (4.7 GB, or
7.5 GB for Max) is downloaded by the app's update helper from Hugging Face,
and only when the user clicks Download in Settings > Polish.

- A Mac with Apple silicon. Release builds are arm64 only.
- macOS 26 or later (`LSMinimumSystemVersion` is 26.0).
- About 900 MB of disk space; the speech model is most of it.
- The Microphone and Accessibility permissions. Jott never asks for Screen
  Recording.

The app carries its licences in `Contents/Resources`: `LICENSE` (Jott's, MIT)
`LICENSE-whisper.cpp` and `LICENSE-llama.cpp` (both MIT). Polish's models
are Gemma 4, Apache-2.0, and are not in the bundle. The first launch on a Mac loads the speech
model in the background and can take about 10 seconds while Metal compiles
its shaders; later launches take well under a second.

## One-time setup

You need a paid Apple Developer account and `make setup` already run on the
building Mac.

1. **Create a Developer ID Application certificate.** In Xcode, open
   Settings > Accounts, select the team, click Manage Certificates, click +
   and choose "Developer ID Application". Only the account holder can create
   one. Check it is installed:

   ```bash
   security find-identity -v -p codesigning
   ```

   The line that starts with "Developer ID Application:" is the value for
   `SIGN_IDENTITY`.

2. **Store notarization credentials in the keychain.** Create an
   app-specific password at account.apple.com (Sign-In and Security >
   App-Specific Passwords), then run:

   ```bash
   xcrun notarytool store-credentials jot-notary \
     --apple-id <your Apple ID> --team-id <TEAMID>
   ```

   Type the app-specific password when asked. `jot-notary` is the value for
   `NOTARY_PROFILE`. The packaging script passes only this profile name to
   `notarytool`; it never reads or prints the password or the identity.

## Building a release

```bash
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
NOTARY_PROFILE=jot-notary \
Tools/package.sh 0.3.0 1
```

The two arguments become `CFBundleShortVersionString` and `CFBundleVersion`.
The version must look like `1.0` or `1.0.0`; the build number must be
numeric.

`Tools/package.sh`, in order:

1. Builds an optimized release (`-O -wmo -g`) with `make`, and checks the
   binary is arm64 only.
2. Checks the binary links only system libraries (`otool -L`) and that both
   bundled models are present.
3. Stamps the version into `Info.plist`.
4. Signs the app with the hardened runtime, a secure timestamp and
   `Jott.entitlements`, then checks it with `codesign --verify --strict --deep`
   and `spctl -a -vv`, which may report the app as not yet notarized at this
   point; that is expected.
5. Builds the disk image: the app and an Applications link in a staging
   folder, the background from `Branding/out/dmg-background.png` and
   `dmg-background@2x.png`, the window layout written by `Tools/DMGLayout`
   (no Finder scripting), then compressed with `hdiutil convert`.
6. Keeps the dSYM next to the DMG and prints both UUIDs.
7. Signs the DMG, submits it with `xcrun notarytool submit --wait`, staples
   the ticket, and checks it with `stapler validate` and `spctl`.
8. Prints the SHA-256 of the DMG.

The results are `build/release/Jott-<version>.dmg` (about 820 MB) and
`build/release/Jott-<version>.dSYM`. Keep the dSYM to read crash reports.
Never ship it.

If `SIGN_IDENTITY` or `NOTARY_PROFILE` is missing, the script stops and says
what to set up. It never falls back to ad-hoc signing for a release.

To use another bundle identifier, set `BUNDLE_ID` in the environment. To ship
a different Whisper file, set `WHISPER_MODEL` (and `MODELS_DIR` if it lives
elsewhere); the script checks that the model named in the bundle exists.

### A test run without a certificate

```bash
Tools/package.sh --adhoc-test 0.3.0 1
```

This runs every step up to signing with an ad-hoc signature, skips DMG
signing and notarization, and writes
`build/release/Jott-<version>-ADHOC-TEST-NOT-FOR-DISTRIBUTION.dmg` with a note
inside saying so. Do not give that file to anyone: Gatekeeper blocks it.

## Through the Xcode account instead

This route needs no certificate in the keychain and no notarytool profile,
only Xcode signed in to the developer account (Xcode > Settings > Accounts)
with the account's agreements accepted at developer.apple.com. It is not
scripted; these are the steps as last used.

1. Build: `make CODESIGN_IDENTITY="<Apple Development identity>"
   SWIFT_OPT_FLAGS="-O -wmo -g"`. If a debug build is already there, delete
   `build/Jott.app/Contents/MacOS/Jott` first: `make` does not rebuild when
   only the flags change.
2. Make an archive by hand: a folder `Jott.xcarchive` holding
   `Products/Applications/Jott.app` and an `Info.plist` with
   `ApplicationProperties` (`ApplicationPath` = `Applications/Jott.app`,
   `CFBundleIdentifier`, the two version strings, `SigningIdentity`, `Team`),
   `ArchiveVersion` 2, `Name`, `SchemeName` and `CreationDate`.
3. Sign and upload for notarization:
   `xcodebuild -exportArchive -archivePath Jott.xcarchive -exportOptionsPlist
   upload.plist -exportPath out -allowProvisioningUpdates`, where
   `upload.plist` has `method` = `developer-id`, `signingStyle` = `automatic`,
   `teamID` and `destination` = `upload`. The first time, Xcode creates a
   cloud-managed Developer ID Application certificate. (`destination` =
   `export` signs without uploading.)
4. When Apple is done (about a minute), fetch the stapled app:
   `xcodebuild -exportNotarizedApp -archivePath Jott.xcarchive -exportPath
   notarized`. Repeat until it succeeds.
5. Check: `spctl -a -vv notarized/Jott.app` must say `accepted` and
   `source=Notarized Developer ID`.
6. Build the disk image from `notarized/Jott.app` with the same steps as
   `Tools/package.sh` (staging folder, background TIFF, `Tools/DMGLayout`,
   `hdiutil convert`).

On this route the disk image itself is not signed, because a cloud-managed
certificate cannot sign files locally. The app inside is signed, notarized
and stapled, so it opens without a warning.

Errors met on the way: "No Accounts" (Xcode is not signed in); "PLA Update
available", and from the notary service "A required agreement is missing or
has expired" (accept the updated agreement on the developer site, then wait a
few minutes).

## Publishing on GitHub

1. Add the release to `CHANGELOG.md` and commit it.
2. Tag the commit the DMG was built from, for example `v0.3.0`, and push the
   tag.
3. Create the release and attach the DMG:

   ```bash
   gh release create v0.3.0 build/release/Jott-0.3.0.dmg \
     --title "Jott 0.3.0" --notes-file notes.md
   ```

   Put the changelog entry and the DMG's SHA-256 (printed by
   `Tools/package.sh`) in `notes.md`. Do not attach the dSYM.
4. Download the DMG from the release page on another Mac, open it and check
   that Jott opens without a security warning.
