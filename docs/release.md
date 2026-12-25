# Releasing Wicket

Wicket ships as a notarized DMG on GitHub Releases, updates via Sparkle, and installs via Homebrew from `pietz/homebrew-wicket`. `Scripts/release.sh` prepares the artifacts and prints the commands to publish them.

## Editions

- **Wicket** (`app.wicket.Wicket`): release app built by `Scripts/build-app.sh --release`, signed with Developer ID Application (team `34MWWCL4H2`), hardened runtime, and secure timestamps.
- **Wicket Dev** (`app.wicket.Wicket.dev`): local build via `Scripts/build-app.sh` (or `debug`) into `build/Wicket Dev.app`. DEV icon badge, ⌃⌥Space default hotkey, `~/.config/wicket-dev`, `wicket-dev://` URL scheme, and no updater—runs beside an installed Wicket. `Edition` switches all of this from the bundle ID.

## One-time setup

1. **Notarization credentials.** Create an app-specific password at account.apple.com and store it under `wicket-notary`:

   ```sh
   xcrun notarytool store-credentials wicket-notary --apple-id <apple id> --team-id 34MWWCL4H2
   ```

2. **Sparkle signing key.** Generate Wicket's EdDSA key in the login keychain under account `wicket`, commit its public key as `SUPublicEDKey` in `Resources/Info.plist`:

   ```sh
   swift package resolve
   .build/artifacts/sparkle/Sparkle/bin/generate_keys --account wicket
   ```

   Back up the private key in the owner's password manager as **Wicket Sparkle EdDSA private key** (noting account `wicket` and the public key). Wicket also uses this key to verify its extension catalog. Export via `generate_keys --account wicket -x <private path outside checkout>` with restricted permissions, confirm backup, then delete the loose file. Never commit or ship the export. Losing this key breaks updates for all existing installs.

3. **Repositories.** Keep `pietz/wicket` public (release assets and `main`'s `appcast.xml`). Keep `pietz/homebrew-wicket` (containing `Casks/`) checked out at `../homebrew-wicket`.

## Cutting a release

Run `Scripts/check.sh` on a clean working tree (`release.sh` refuses tracked or untracked changes). Keep the macOS session and login keychain unlocked for signing and notarization. If `sign_update` prompts for access to an imported Sparkle key, click **Always Allow**. To supply the Sparkle key from a file, export it to a private file outside the checkout, run `SPARKLE_KEY_FILE=<file> Scripts/release.sh <version> <notes.md>`, and delete the file afterward. `WICKET_SIGN_IDENTITY` overrides the app and catalog binary signing identity. The DMG uses the team's Developer ID.

```sh
Scripts/release.sh <version> build/notes.md
```

Write the release notes first, in Markdown, outside the tracked tree (`build/` is ignored): what changed for users, in plain words.

The app release uses the same catalog build as an extension-only release. It packages changed extensions for the app’s GitHub release and keeps the existing pins for unchanged extensions.

The release script then runs these steps.

1. Sets `CFBundleShortVersionString` to `<version>` and increments `CFBundleVersion` past the newest build in `appcast.xml` in `Resources/Info.plist`.
2. Runs `Scripts/build-app.sh --release`, verifies a headless query with `.build` unreadable, and checks that the bundle lists catalog entries.
3. Creates and signs `build/Wicket-<version>.dmg` (app + `/Applications` symlink).
4. Notarizes (`notarytool` profile `wicket-notary`), staples, and assesses with `spctl`.
5. Signs for Sparkle (`wicket` key) and prepends the item to `appcast.xml`, with the notes as its Markdown `<description>` (what Sparkle's update window shows).
6. Updates the version and SHA-256 in `Casks/wicket.rb`, points the site's download links at the new DMG, and copies the signed catalog to the site.
7. Prints commands to commit the version, push the tag, publish the GitHub prerelease with the DMG, new extension zips and notes, push `main` to publish the appcast and catalog, and publish the cask from `../homebrew-wicket`.

If notarization fails, `appcast.xml` and `Casks/wicket.rb` stay untouched; revert `Resources/Info.plist` with `git checkout Resources/Info.plist`. Sparkle shows the notes embedded in `appcast.xml`; editing the GitHub release later does not change them.

## Publishing extensions without an app release

Commit the extension changes and start from current `main` with its release tags fetched. Give each changed extension a `version` in `wicket.json` with higher SemVer precedence than the published version. The catalog build checks the shipped manifest, README, Swift sources and license against the tag that supplied the currently pinned zip, including shared Swift sources.

When an extension needs a newer host feature, put the earliest compatible Wicket version on one line in `Sources/Extensions/<id>/.minimum-app-version`. The published catalog records it as `minimumApp`. The local dev catalog builds from the same checkout as the host and omits the version gate. Without this file, the entry has no minimum app version. A change to this file alone updates the signed index and keeps the existing zip.

```sh
Scripts/build-catalog.sh
```

The script uses the Developer ID and Sparkle key configured above. It writes the changed zips to `build/catalog-extensions/`, increments the catalog serial, and stages `site/extensions/extensions.json` and its detached `.sig` file. Entries whose packages are unchanged keep their existing GitHub Releases URLs and hashes.

Commit the staged index. If the build produced new zips, follow the printed commands to tag that commit and upload them to an `extensions-<serial>` GitHub prerelease before pushing `main`. Keep the published assets available at their original URLs. GitHub Pages publishes the index and signature together from `main`.

## After publishing

The cask sets `auto_updates true`, so Homebrew hands updates to Sparkle; push `Casks/wicket.rb` to the tap for new installs. Verify on an existing install and a fresh macOS account:

1. **Check for Updates…** installs the update and relaunches with settings, microphone grant, and login item intact.
2. Install with `brew install --cask pietz/wicket/wicket` and open Wicket. In Setup, turn on an extension and verify that it installs from the published catalog.
3. Under hardened runtime: agent answers render, voice listens, Sparkle's update window opens, and Launch at login survives logout/login.

## What a build contains

`build-app.sh` packages these files in the app bundle.

- `Contents/MacOS/Wicket` and `Contents/MacOS/wicket-js`
- `Contents/Resources/Wicket_WicketApp.bundle` (instructions, contract and examples)
- `Contents/Resources/extensions.json`, its detached `extensions.json.sig` in the release edition, and the edition's `Contents/Resources/AppIcon.icns`
- `Contents/Resources/LICENSE` and `Contents/Resources/THIRD_PARTY_LICENSES.md` (each catalog zip also includes `LICENSE`)
- `Contents/Frameworks/Sparkle.framework`
- `Contents/Info.plist` (microphone and Calendar usage strings, edition URL scheme, and Sparkle keys in the release edition)

Each catalog zip contains the extension's signed `main`, `wicket.json`, Swift source files and its extension doc as `README.md`. The signed index records each zip's URL, SHA-256 and manifest. The release app bundles the same signed index published on the site. Dev uses a local bundle index and zips in `build/catalog-dev/`.

The build replaces absolute `LC_RPATH` entries in `Wicket` with `@executable_path/../Frameworks`. It signs `wicket-js`, then Sparkle's `Installer.xpc`, `Downloader.xpc` (preserving entitlements), `Autoupdate`, `Updater.app` and framework. It signs the app last with `Resources/Wicket.entitlements` (audio input and calendars).

### Headless bundle checks

- `codesign --verify --deep --strict --verbose=2 build/Wicket.app`
- `otool -l build/Wicket.app/Contents/MacOS/Wicket` (no absolute `LC_RPATH`)
- `WICKET_CONFIG_DIR=$(mktemp -d) build/Wicket.app/Contents/MacOS/Wicket --catalog` (lists catalog entries)

Build Wicket Dev, then run its packaged Calculator from a scratch config and check that its first item is `2`:

```sh
wicket_check_config=$(mktemp -d)
mkdir -p "$wicket_check_config/extensions/calculator"
ditto -x -k build/catalog-dev/calculator.zip "$wicket_check_config/extensions/calculator"
WICKET_CONFIG_DIR="$wicket_check_config" "build/Wicket Dev.app/Contents/MacOS/Wicket" --extension calculator --input '1+1'
```

Never change the bundle ID, team ID, feed URL, or Sparkle key—existing installs back to 0.0.x rely on them to update.
