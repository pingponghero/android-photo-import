# Design doc (draft for review)

Working title: **TBD** (see name options in chat). Samsung Galaxy S23 only for v1, stated plainly in the README and the UI. macOS 14+, Apple Silicon and Intel.

## 1. Architecture

```
Package: TransferKit (no UI imports)           App: SwiftUI + AppKit (thin)
  DeviceTransport (protocol)  <---- AdbTransport (spawns adb)   Onboarding / connection state
  FakeTransport (tests)                                         Browser (grid, sidebar, badges)
  DeviceMonitor   (none/unauthorized/offline/connected/multi)   Import flow (preview, progress, report)
  Lister          (one `find ... stat` call per source folder)  History view, Settings
  DateResolver    (filename -> EXIF -> mtime, records source)
  FolderTemplate  (renders "{YYYY}/[{M}] {MMMM}")
  Planner         (list + existing-file check -> ImportPlan: new / skipped / conflicts / unrecognized)
  Importer        (staging -> verify -> atomic rename; batch pulls; progress events; cancel)
  Verifier        (size always; optional sha256sum compare)
  HistoryStore    (JSON in Application Support)
  ThumbnailCache  (disk cache keyed by path+size+mtime)
CLI target: `transfer plan | import | devices` (M1 parity with sync_s23.py)
```

The app talks to the engine through an `AsyncStream` of progress events, so the CLI and the app share one code path. All file-system effects (staging, rename) live in the engine, so the fake-device tests cover them.

## 2. Decisions that need your call

### adb bundling and licensing (**decision needed**)
- adb source: Apache 2.0, which allows redistribution with the license text and notices.
- The prebuilt binary comes from Google's platform-tools zip, which is governed by the Android SDK License Agreement. Section 3.4 says you may not "redistribute ... the SDK or any part of the SDK" except as third-party open-source licenses require. Section 3.5 says open-source components are governed solely by their own license. Google doesn't say whether the adb binary counts. I couldn't settle this from the public pages, and this is not legal advice.

| Option | Pros | Cons |
|---|---|---|
| A. Bundle Google's binary in the .dmg | Zero setup, offline, matches spec | Unresolved 3.4 question; common practice (scrcpy does it) but not permission |
| B. Build adb from AOSP source and bundle it | Clean Apache 2.0 position | Heavy, fragile build; must track Google's changes |
| C. Download platform-tools on first launch (user clicks "Set up"), pin SHA-256, cache in Application Support | Never redistributing; user accepts Google's terms themselves | One network call to dl.google.com; breaks the "no network" line once; needs a hash bump per release |

**Recommendation: C**, with A as an easy switch if you accept the risk. C stays one click for a non-technical user. It reaches a Google URL only once, on setup, and the README documents that. The `DeviceTransport` protocol makes a later native-protocol swap cheap either way.

Signing: if bundled (A/B), sign adb with hardened runtime and your Developer ID. I expect it needs **no special entitlements**, and will verify at M5. If downloaded (C), it runs from Application Support, so it isn't signed by us, and Gatekeeper quarantine on a downloaded binary is a risk to test early (the app removes the quarantine flag it set itself, or fetches via URLSession, which doesn't set it).

### Sandboxing
**Not sandboxed**; hardened runtime and notarization only. A sandboxed app can't freely spawn a binary that opens USB devices and a local server, and it needs broad file access to the user's photo library anyway. Mac App Store distribution is **not feasible** for this reason, and I won't build for it.

### adb server sharing (changed in M1)
The first design used a private adb port. **That does not work**: only one adb server can own the phone's USB connection, so a private server sees no devices while another (Android Studio, scrcpy) holds it. Verified on the real phone. The app now uses the default port 5037 and shares any running server. It only runs `kill-server` on quit if it started the server itself (checked before the first adb command).

### Thumbnails
- Options: (1) MediaStore thumbnails over adb (`content query`, `.thumbnails`); (2) pull the full image and downscale locally with ImageIO.
- Recommendation: **(2)**. `.thumbnails` is unreliable on Android 13+, and MediaStore returns metadata, not image bytes. Pulling over adb is fast, and ImageIO downsamples a 12 MP JPEG in milliseconds. Cache is keyed by path, size and mtime, populated lazily for visible cells only, and stored on disk with a size cap.
- Videos: the `moov` atom can sit at the end, so a frame may need the whole file. Plan: show a generic video tile and generate a frame on demand. A prototype in M3 will confirm whether that's acceptable.
- I'll measure both approaches on the real S23 before M3 and report it.

### Drag-out to Finder
- The grid is an AppKit `NSCollectionView` hosted in SwiftUI. Multi-selection, shift/cmd-click, Quick Look and drag are more predictable there than in SwiftUI's lazy grid.
- Each item is an `NSFilePromiseProvider`. The delegate's `writePromiseTo:` runs `adb pull -a` into a staging file, then moves it to the URL Finder gave us. Finder only receives complete files.
- Names and timestamps are kept via `pull -a`. Drops onto an in-app destination reuse the same path.

### "Already on Mac" badge
Fast rule per your answer: computed path under the folder template plus size. The UI states plainly that files you've moved or renamed won't be recognized. No library-wide scan.

## 3. Engine behavior (changes from the script)

- Listing: one `find ... -exec stat` call per source folder, NUL-delimited output (`%s %Y %n`, newline-safe), returning size and mtime.
- Per-source staging subfolders (the script's flat staging folder could collide on `1.jpg` from two folders). Staging lives on the destination volume at `<root>/.staging`, and is wiped at start.
- Batches limited by file count and total bytes. If a batch fails, retry its files one by one, so one bad file doesn't stall the rest. A file deleted mid-run is reported as "vanished", not as an error.
- Date source order: filename prefix, then EXIF, then mtime. The source is recorded per file and shown in the report. Burst suffixes (`_001`) and `.trashed-*` handled per spec.
- Never overwrites. Nothing is deleted from the phone during import.
- **Delete from phone after import (added by request, replaces "no deletes in v1")**: only offered for files verified in the import that just finished. The engine re-checks right before deleting (Mac copy exists, size matches, phone file unchanged, and SHA-256 on phone == SHA-256 on Mac, even if the import itself used size-only), then deletes, then triggers a media rescan. One explicit confirmation with count and size, default button Cancel. Per-file results are saved in history. Risks documented in README and dialog: adb deletes are permanent and bypass Samsung's trash; Samsung Cloud / Google Photos sync may propagate the delete; the Mac copy becomes the only copy. Engine in M1, UI in M4. Scope for v1 is the last import; a "Free up space" screen for older imports comes later.
- Checksum mode: `sha256sum` on the device, CryptoKit on the Mac. Off by default, documented as slower.

## 4. Risks

1. adb redistribution terms (above). Needs your decision before M2.
2. (Measured, M1) Throughput on the S23 over USB: ~145 MB/s without checksums, ~52 MB/s with checksum mode. Far above the 30-40 MB/s the spec expected. Listing 6,459 files takes 2-4 s.
3. S23 USB behavior: "Allow USB debugging" prompts, authorization re-prompts and cable/mode quirks. Mitigation: explicit connection states, tested on your phone.
3. Throughput: the script's speed depends on batching, so I'll measure early. The spec's 30-40 MB/s is a ceiling, not a promise.
4. Drag-out via file promises is the fiddliest AppKit piece. Prototype it first in M3.
5. Release pipeline (secrets, notarization) can only be verified with your Apple account and a clean Mac.
6. Swift and Xcode here are 6.4 and 27.3, newer than most CI images. I'll check what the GitHub macOS runners provide when I write the workflow.

## 5. Milestones
M1 engine, CLI and tests (parity with the script). M2 app shell, connection states and onboarding. M3 browser, thumbnails, badges and drag-out. M4 import flow, report and history. M5 polish, README, CI and signed release.

## 6. Open items
- Pick the app/repo name.
- Choose the adb option (A, B or C).
- Screenshots for the One UI guide, whenever you have them (needed by M2).

## 7. Backup safety and the pre-flight screen (added after M1)

Goal: the user keeps **two local copies** (Mac + a connected backup drive) plus the **Google Photos cloud copy**, and the app never offers to free phone space until those are in place.

**Pre-flight ("Here's what will happen") screen, shown before every import.** Plain-language expected outcomes, so the user can spot a surprise before anything runs:
1. Copy: "2,341 new photos (8.2 GB) -> Mac: ~/Pictures/Photos, into 14 folders. Free space on Mac: 310 GB OK."
2. Drive backup (if configured): "Then copied to <Drive name>: <path>. Free space: 1.2 TB OK." If configured but not connected: a clear "Connect <Drive name>" state, not a silent skip.
3. Phone: "Nothing is deleted from the phone yet." After the import: "Free up space on phone" appears only when the safety checks below pass.
4. Google Photos: a checklist the user confirms (the app cannot read backup status over adb): "Google Photos shows Backup complete" with how to check it on One UI.

**Safety policy for the delete button** (all must hold, re-checked at delete time):
- Mac copy exists and SHA-256 matches the phone's.
- If a backup drive is configured: its copy exists and SHA-256 matches too. The drive must be a different volume from the Mac library (compared by volume UUID); the same disk is refused. Configurable, default = required when a drive is set up.
- The user has ticked the Google Photos confirmation for this import.
- One explicit confirmation showing count and size; default button Cancel.

**Drive copy mechanics (proposed):** pull from the phone once into Mac staging, move into the Mac library, then copy the verified Mac file to the drive (local copy: fast, and the phone is read only once). Drive copies use the same staging + verify + atomic rename approach, and the same folder template.

**Open question to verify on the real phone, not assume:** what Google Photos does when a backed-up file disappears from the device via adb (vs. deleting inside the Gallery app, which can propagate). Plan: test with one sacrificial photo and document the result.

**Decisions (confirmed):** backup drive is required for delete whenever one is configured (user can turn this off). First-run setup asks "Connect a backup hard drive?" and allows skipping. Google Photos behavior will be tested with one sacrificial new photo before the delete UI is built.

**M1 status of this section:** engine pieces done and tested: `BackupCopier` (verified second copy, refuses same-disk and unplugged-drive), `PhoneCleaner` (per-file SHA-256 re-verification of every copy, refuses without approval, skips on any doubt), batched `sha256s`, `delete`, `rescanMedia`. Verified on the real S23 with throwaway files (names with spaces/apostrophes). Not yet verified: whether `rescanMedia` actually clears Gallery entries for MediaStore-indexed Camera photos, and the Google Photos behavior.

**Google Photos test result (2026-12-19, S23, one photo):** a Camera photo already backed up to Google Photos was deleted over adb (`rm`) after checksum verification. Shortly afterwards it was still present in the Google Photos app on the phone and on photos.google.com. The phone's MediaStore entry disappeared within 2 seconds of the delete (unclear whether our rescan broadcast or Android itself did it). Limits of this evidence: one file, a short time window, Google Photos only (Samsung Cloud / OneDrive sync not tested), and the photo had already finished backing up. The confirmation checklist and README must still say: confirm "Backup complete" first; adb deletes are permanent on the phone. Follow-up: re-check that the cloud copy is still present a day later.

**Samsung Gallery result (same test):** the deleted photo is gone from Samsung Gallery with no blank/ghost thumbnail. Combined with the MediaStore check, the adb delete + rescan flow leaves the phone's UI consistent for this case (one file; bulk deletes still to be spot-checked in M4).

**Generalizing the Google Photos result (important):** the test above shows what happened for ONE account with ONE set of settings. Other users may have different Google Photos settings (and Samsung Gallery / Samsung Cloud / OneDrive sync), and deleting a backed-up file from the device may remove the cloud copy for them. So the app and README must never say "your cloud copy is safe". Required wording and behavior:
- The Google Photos checklist says: "Google Photos shows Backup complete", and warns "Depending on your Google Photos and Samsung settings, deleting from the phone can also delete the cloud copy. Not sure? Try one photo first."
- **Trial delete:** the first time a user frees up space, the app offers "Delete just 1 photo first", then tells them to check Google Photos (app and photos.google.com) before continuing with the rest. The choice is remembered once they confirm the cloud copy survived.
- The README documents the one-account test as an example, not a guarantee.

## 8. M2 status (app shell, connection states, onboarding)

- **App structure:** SwiftUI app as a SwiftPM executable target (`AndroidPhotoImport`), wrapped into a real universal `.app` by `scripts/build-app.sh` (Info.plist, hardened runtime, ad-hoc signature locally; a Developer ID identity is passed in for releases). No .xcodeproj: fewer moving parts and CI-friendly. All non-UI logic lives in TransferKit and is unit tested (53 tests): `AdbInstaller`, `AdbSession`, `ConnectionMonitor`, `AppSettings`, plain-language text for every connection state.
- **adb: option C implemented.** First run offers "Download and set up": pinned to platform-tools r37.0.3 and SHA-256 `df21339b...01d6`, downloaded from dl.google.com, hash verified before unpacking, unpacked with `ditto`, installed to `~/Library/Application Support/AndroidPhotoImport/platform-tools`. Measured: 0.9 s; binary is Google-signed (Team ID EQHXZ8M8AV), universal, no quarantine flag. If an adb already exists on the Mac (Android Studio, Homebrew) it is used instead and nothing is downloaded. The pinned version needs a bump (URL + hash) when we adopt a newer platform-tools.
- **Server lifecycle:** shares adb's default server; on quit stops it only if the app started it (verified by launch + graceful quit).
- **Onboarding:** tools -> connect phone (live state, Samsung USB debugging guide with screenshot placeholders) -> library folder -> "Connect a backup hard drive?" (skippable; refuses a folder on the same disk as the library).
- **Main window:** connection status, plain-language help for none / unauthorized ("look at your phone") / offline / multiple / adb error, and a read-only dry-run preview ("N new photos, X GB, into K folders"). The Import button is present but disabled until M4.
- **UI review without a screen:** `AndroidPhotoImport --render-previews DIR` renders every screen state to PNG through an offscreen window.
- **Not done / known gaps:** guide screenshots (waiting on user), app icon, VoiceOver pass beyond the basic labels, localization (English only), real-device click-through by the user.

## 9. M3 status (browser, thumbnails, badges, drag-out)

**Thumbnail decision (measured on the S23, replaces the plan in section 2):**

| Method | Result |
|---|---|
| Android MediaStore thumbnail via `content read` | ~1.0 s **each** (50 took 51 s): Android starts a Java process per call. Works for videos. |
| Pull the full JPEG and shrink with ImageIO (chosen for photos) | 100 photos cold: 4.8 s (48 ms each, 4 at a time); warm disk cache: 10 ms for all 100 |
| Videos | MediaStore thumbnail only (pulling a whole video is too heavy): ~0.7-0.9 s each, lazily, cached |

Thumbnails are 360 px JPEGs cached in `~/Library/Caches/AndroidPhotoImport/thumbnails`, keyed by path+size+mtime, trimmed to 500 MB (least recently used first). Requests for cells that scrolled off screen are cancelled before any phone work happens.

**Built:** Finder-style window (sidebar of phone folders + "On this Mac" places; grid with a zoom slider); AppKit `NSCollectionView` grid (click / shift / cmd selection, arrow keys, Cmd-A); drag-out through `NSFilePromiseProvider` (file pulled only when dropped, original name and timestamp kept, never overwrites, no partial file at the destination); Quick Look on Space (pulls the file to a temp folder first); right-click "Quick Look / Copy to Mac... / Show Copy in Finder"; "Copy to Mac..." button; green checkmark on files already in the library with the footer note that moved/renamed files are not recognized; dropping phone files onto "Photo library" / "Backup drive" in the sidebar copies them there.

**Verified by automation:** 67 unit tests (thumbnail cache/service incl. scroll-away cancellation, file fetcher, library index, media kinds); on the real S23: 100 thumbnails benchmark, and the exact file-promise code Finder calls on a drop (`--selftest-promise`) writes the right file with size and timestamp; offscreen renders of the whole window (`--render-browser`, synthetic photos so no real pictures are shown); integration script 13/13.

**NOT verified by automation (needs a person with a mouse):** an actual drag from the grid to Finder/Desktop; multi-item drags; Quick Look panel; right-click menu; sidebar drop-to-copy (relies on SwiftUI receiving the fulfilled file promise as a file URL, the least certain part); keyboard navigation feel; VoiceOver.

**Known gaps:** list view (grid only so far); sorting options (newest first only); no folder navigation inside the phone folders (flat listing, which matches how the camera folders are laid out); the window opens on "Import new photos" and shows a folder only after a click in the sidebar.

## 10. M4 status (import by month, report, free-up, direct delete)

**Built**
- **Import by month.** `Months.swift` groups the plan by the month in each file's resolved date (filename first, then EXIF, then mtime). The UI lists months newest first, with a checkbox per month and the folder it goes to (for example "Goes to 2026/[1] January"). Months that are already fully on the Mac are shown as done and can't be ticked. The folder is created if missing; existing files are never overwritten.
- **Pre-flight sheet** ("Here's what will happen") shows counts, size, destination, free space, backup-drive status and the fact that nothing is deleted yet.
- **Progress screen** with ETA and cancel (safe at any time: staging dir, resume).
- **Report + history.** Every import is stored as JSON in `~/Library/Application Support/AndroidPhotoImport/history`. The report shows copied, already on Mac, needs attention, backup verified, and lists of the files.
- **Free up space.** Per-import record only. Requires the backup drive if one is configured. Every file is SHA-256 checked on the phone against each copy right before deleting. Google Photos checklist, plus a "remove 1 photo first" trial that asks the user to look in Google Photos before the rest are offered.
- **Direct delete (Delete key / right-click → Delete from Phone…) for photos not worth importing.** No copy needed. The dialog says how many selected files are already on the Mac and how many are **not copied anywhere**. Cancel is the default button. Capped at 50 files per action (`DirectDeleter.maxFilesPerAction`); bigger clean-ups should go through Import → Free up space, which verifies copies. Each deletion is appended to `~/Library/Application Support/AndroidPhotoImport/deleted-from-phone.log`.

**Verified**: 79 unit tests; real-phone month import via CLI (`--month 2026-01` created only `2026/[1] January`; a second run skipped it); offscreen renders of the month picker, pre-flight, progress, report and one-photo-trial states with synthetic data.

**Not verified (needs a person at the keyboard)**: the Delete key and NSAlert dialogs, clicking through the month picker, the live progress screen, the free-up flow on the real phone, VoiceOver.

**Known cosmetic**: the CLI `months` column alignment; progress bar looks grey in offscreen renders only (inactive window).

## 11. M5 status (packaging and docs)

- **README** with scope, install, safety/deleting, Google Photos caveats, CLI, licensing, release setup. Screenshots in `docs/images` are offscreen renders of synthetic data (regenerate with `AndroidPhotoImport --render-import DIR` and `--render-browser DIR`).
- **MIT LICENSE**, copyright "Android Photo Import contributors" (change if you prefer a name).
- **Icon**: generated by `scripts/make-icon.swift` into `Resources/AppIcon.icns` (placeholder-quality; replace freely).
- **CI** (`.github/workflows/ci.yml`): build, test, build universal app, verify signature, on `macos-latest`.
- **Release** (`.github/workflows/release.yml`): on tag `v*`, import the Developer ID cert into a temp keychain, build and sign (hardened runtime + timestamp), build the .dmg, notarize with an App Store Connect API key, staple, validate, publish a GitHub Release with a SHA-256 file. Required secrets are listed in the README.
- **Accessibility**: labels added for icon-only controls; the rest of the app uses labelled SwiftUI controls and combined elements. Not tested with VoiceOver.

**Not verified:** both workflows have never run (no GitHub repo yet; the YAML parses). The runner's Swift version is unknown: Package.swift uses tools 5.9, but the code was built on Swift 6.4.4 and might use newer APIs. The signed/notarized path needs your Developer ID certificate and an API key. `hdiutil create` prints a deprecation warning on this macOS but works.
