# Android Photo Import

A Mac app that copies photos and videos from a **Samsung Galaxy S23** to your Mac over USB, quickly, and files them into folders by month.

> **Scope, stated plainly:** this is built and tested on **one phone model, the Samsung Galaxy S23 (One UI)**. Other Samsung phones will probably work. Other Android brands are untested and may not. Photo sources are `/sdcard/DCIM` and `/sdcard/Pictures`.

![Import by month](docs/images/months.png)

## Why it exists

Transfer apps built on MTP can be slow and fragile with thousands of files. This app talks to the phone with **adb** (Android Debug Bridge) instead. On an S23 over USB-C it copied at about **144 MB/s**, and listing a 6,500-file library takes 2–4 seconds. (Screenshots in this README use made-up photos.)

What it adds on top of raw speed:

- **Import by month.** The app reads dates from filenames (`20260105_101500.jpg`), falling back to the photo's EXIF date, then the file date. You tick *January 2026* and it lands in `Pictures/2026/[1] January`, creating the folder if needed. The folder pattern is configurable.
- **Look before you import.** Click *View photos* on a month to see its thumbnails. Photos already on your Mac carry a green checkmark and are skipped.
- **Safe by construction.** Files are copied to a hidden staging folder, size-checked, then moved into place atomically. Nothing is ever overwritten. Cancel or unplug mid-import and you can simply run it again.
- **Browse and drag.** Browse the phone's folders, drag photos to Finder or the Desktop (they're copied only when you drop), press Space for Quick Look.
- **Optional backup drive.** Add a second copy on an external drive, verified by checksum.
- **Free up phone storage.** After an import, remove the copied files from the phone. Every file is re-checked by SHA-256 against its Mac and backup copies *right before* it is deleted, and anything that doesn't match is kept. See below.

![Inside a month](docs/images/month-detail.png)

## Install

1. Download the `.dmg` from the [Releases](../../releases) page, open it, drag the app to Applications.
2. Open it. On first launch it downloads Google's official `platform-tools` (which contains adb) and checks it against a pinned SHA-256. Nothing else to install: no Terminal, no Homebrew.
   The only other network request the app ever makes is the optional *Check for Updates…* menu item, which reads GitHub's public "latest release" page. No telemetry.
3. Follow the on-screen steps to turn on **USB debugging** on the phone (Settings → About phone → Software information → tap *Build number* 7 times; then Settings → Developer options → *USB debugging*). Approve the "Allow USB debugging?" prompt on the phone.

Requires macOS 14 or later (Apple Silicon or Intel).

> The in-app setup guide describes these steps in words and icons. Real One UI screenshots would improve it (see Contributing).

## Safety and deleting from the phone

Deleting is the part of this app to take seriously. What it does:

- **"Free up space":** on an import's report (also kept in History), and on every month in Import that has files already on your Mac, from the month list or inside the month (all of the month's on-Mac files, or just the ones you selected). Pressing Delete with more than 50 photos selected, all already on your Mac, opens the month's version. It removes a file only if the file on the phone is byte-identical (SHA-256) to the Mac copy and, if you set one up, the backup-drive copy. If a backup drive is configured it is required, unless you turn that off in Settings. You get a pre-flight summary, one confirmation whose default button is Cancel, and a **"remove 1 photo first"** trial so you can check what Google Photos does before removing the rest.
- **Photos not worth keeping (Delete key):** select photos in the grid, press Delete, confirm. These go straight off the phone with no copy. The dialog says how many are *not copied anywhere*. Limited to 50 files per action; every deletion is logged in `~/Library/Application Support/AndroidPhotoImport/deleted-from-phone.log`.
- adb deletes **skip the phone's trash** and can't be undone.

**Google Photos:** whether a deleted-from-the-phone photo also disappears from the cloud depends on your Google Photos, Samsung Gallery and account settings, and may differ from mine. In one test on one account (Google Photos backup on), the cloud copy stayed. Don't assume that for yours. Use the one-photo trial and check photos.google.com.

**"Already on your Mac" is a fast guess, not a proof.** The check looks for the same name and size at the path the folder pattern would give. If you moved or renamed files inside your photo folder, they won't be recognized and will be copied again. That is the trade for speed.

## Known limitations

- **One phone model.** Built and tested only on a Samsung Galaxy S23. Other phones may behave differently (folder names, filename patterns, adb quirks).
- **Samsung-style filenames.** Month detection works best on names like `20260105_101500.jpg`. Files without a date in the name use EXIF or the file date, and the report tells you how many did.
- **Only DCIM and Pictures** are imported by default (the browser can also open Download, Movies and Documents).
- **USB only.** No Wi-Fi or wireless adb. One phone at a time.
- **"Already on your Mac" is name + size + expected folder**, so files you moved or renamed afterwards get copied again.
- **No automatic updates.** *Android Photo Import → Check for Updates…* tells you if a newer release exists and opens its download page; you replace the app yourself.
- **Not on the Mac App Store** (not sandboxed) and **needs internet once** to download adb.
- **Deleting from the phone** can't be undone, and what happens to your Google Photos copy depends on your settings (see above).
- Tested with Apple Silicon only so far. The app is built universal, but Intel Macs are untested.
- VoiceOver support is untested.

## Command line

The same engine is available as a CLI, useful for scripting:

```
swift run transfer devices
swift run transfer months  --dest ~/Pictures/Photos
swift run transfer plan    --dest ~/Pictures/Photos
swift run transfer import  --dest ~/Pictures/Photos --month 2026-01      # repeat --month for several
swift run transfer import  --dest ~/Pictures/Photos --backup /Volumes/Backup/Photos --delete
```

`plan` shows what `import` would do and changes nothing. Add `--checksum` to hash-verify every copy (about 52 MB/s instead of about 144).

## About adb and licensing

The app **does not include adb**. It downloads Google's `platform-tools` from `dl.google.com` on first launch, so there is no redistribution of Google's binaries; they are governed by the Android SDK License Agreement. The version and hash are pinned in [`AdbInstaller.swift`](Sources/TransferKit/AdbInstaller.swift). This is not legal advice.

The app is not sandboxed (it must launch adb and write to folders you choose), so it can't be on the Mac App Store.

## Build from source

Needs Xcode (or the Swift toolchain) on macOS 14+.

```
swift build              # debug build
swift test               # unit tests, use a fake phone; no device needed
scripts/build-app.sh     # universal "Android Photo Import.app" in ./build (ad-hoc signed)
scripts/make-dmg.sh      # build/AndroidPhotoImport-<version>.dmg
scripts/integration-test.sh   # needs a real S23 on USB; copies only, never deletes
```

See [DESIGN.md](DESIGN.md) for the architecture and the reasoning behind each decision.

## Releasing

Pushing a tag like `v0.1.0` runs `.github/workflows/release.yml`: tests, builds a universal app, signs it with a Developer ID certificate (hardened runtime), notarizes and staples the `.dmg`, and publishes a GitHub Release. Add these repository secrets first:

| Secret | What |
| --- | --- |
| `DEVELOPER_ID_P12_BASE64` | your *Developer ID Application* certificate + key exported as .p12, base64-encoded (`base64 -i cert.p12 \| pbcopy`) |
| `DEVELOPER_ID_P12_PASSWORD` | the .p12 password |
| `SIGN_IDENTITY` | e.g. `Developer ID Application: Your Name (TEAMID)` |
| `NOTARY_KEY_P8_BASE64` | an App Store Connect API key (.p8), base64-encoded |
| `NOTARY_KEY_ID`, `NOTARY_ISSUER_ID` | that key's ID and issuer ID |

The bundle identifier is set in `scripts/build-app.sh` (`BUNDLE_ID`). Change it if you publish under a different identity.

## Contributing

Issues and pull requests are welcome, especially: One UI screenshots for the setup guide, reports from other Samsung models, and VoiceOver feedback. Please keep the safety rules above intact: nothing overwrites, nothing is deleted without a verified copy (or an explicit, honest confirmation).

## License

[MIT](LICENSE). Not affiliated with Samsung or Google.
