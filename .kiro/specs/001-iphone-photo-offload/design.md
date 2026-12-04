# Pulldown: iPhone Photo Offload - Design

Date: 2026-11-28 · Status: approved by user 2026-11-28

## Intent and why

The user's iPhone is always full, mostly from photos. Today they copy photos to an
external hard disk by hand. That is slow, they lose track of what was already copied,
and they can't find a photo on the disk later. Pulldown is a native macOS app that
connects to the iPhone over USB, copies photos and videos that are stored on the
phone to a library folder on a drive the user picks, keeps an index database inside
that library, and offers a browser for the library. After a copy is checked, the user
can free space on the iPhone with one confirmed click.

## Goals

1. **Fast, incremental copy.** Plug in, press Import. Only items not already in the
   library are copied. Re-running on an unchanged phone copies nothing.
2. **Never lose track.** The index records every item copied, from which device, when,
   and with which checksum. The app can say exactly what is new on the phone.
3. **Easy to find later.** A browser over the library with a date-grouped thumbnail grid,
   filters and search. It works with the iPhone unplugged, needing only the drive.
4. **Safe space freeing.** After an import, the app lists items that are verified on the
   drive and offers "Delete N items (X GB) from iPhone". Nothing is deleted without that
   click, and nothing unverified is ever offered.
5. **iCloud-only items are skipped.** Only originals physically on the iPhone are copied.
   Items whose original is only in iCloud are left alone and never offered for deletion.

## Non-goals

- Reading or writing the Mac's Photos.app library.
- Editing photos, albums, face or object recognition, sharing.
- Wi-Fi transfer, Windows or Linux support, App Store distribution.
- Downloading originals from iCloud.
- Syncing a library between several drives (the user can copy the folder themselves).

## Anti-goals (failure even if it "works")

- Deleting any item from the phone that is not verified on the drive at delete time.
- Deleting without an explicit confirmation that names the count and size and warns
  about iCloud.
- Locking photos in a proprietary format. Originals must stay plain files in normal
  folders that are usable in Finder without the app.
- A library that becomes useless if the database is lost. The index must be rebuildable
  from the files.
- Rescanning or rehashing the whole drive on every launch.

## Constraints

- macOS 27.2 on the user's Mac. The toolchain is Swift 6.4 Command Line Tools with **no
  Xcode**. The app must build with SwiftPM (`swift build`) and be packaged into a `.app`
  bundle by a script (Info.plist plus ad-hoc `codesign`).
- Talk to the iPhone with Apple's **ImageCaptureCore** (`ICDeviceBrowser`,
  `ICCameraDevice`, `ICCameraFile`). Call `requestContentsAuthorization` and
  `requestControlAuthorization` before reading or deleting. The bundle's Info.plist
  must carry whatever usage-description keys macOS 27 requires for these prompts,
  otherwise the request fails silently.
- The phone must be unlocked and must trust the Mac. The app must say so when the
  device shows up locked or untrusted.
- With "Optimize iPhone Storage" on, iCloud-only items usually don't appear in
  ImageCaptureCore at all. Some may still appear and then fail to download. A download
  that errors or returns zero bytes counts as "not on device (iCloud-only)" and is
  skipped. A size difference by itself is **not** an iCloud signal (see Verification).
- External drives may be APFS, HFS+ or exFAT. Don't depend on extended attributes or
  hard links. Atomic rename within the same volume is available on all three.
- The iPhone setting Settings > Apps > Photos > Transfer to Mac or PC ("Automatic" vs
  "Keep Originals") changes what files the phone exposes. The app copies whatever the
  phone exposes and shows a one-time tip recommending "Keep Originals".

## Approaches considered

1. **Native Swift Mac app on ImageCaptureCore, with a SQLite index on the drive and a
   SwiftUI browser. Chosen.** It is the only option where reading, checking and deleting
   all use Apple's supported path. It ships as one app and needs no installs.
   Trade-off: Mac only, and the app has to work around framework quirks.
2. Python tool on libimobiledevice with a web-page browser. Rejected: it needs Homebrew
   packages, often breaks after iOS updates, and can't reliably delete in a way the
   Photos app stays consistent with.
3. Swift command-line importer plus a separate web browser. Rejected: two programs for a
   benefit (browsing from another computer) the user didn't ask for.

The user picked option 1.

## Decided by the user

- Native Mac app (option 1).
- Deletion flow: copy, verify, then the user confirms deletion. Never automatic.
- Skip items that are only in iCloud. Copy only what is stored on the iPhone.
- Fix all three problems (slow copying, lost track, can't find later).
- Free up space deletes **everything** eligible in one action. No subset selection,
  no "keep recent" rule.
- Partial import: before each import the user picks **Everything** or **Oldest N items**.
  Oldest is by the catalog creation date. Items already in the library are skipped and
  don't count toward N. Size and time limits and date ranges were considered and not chosen.

## Design (builder's calls marked "proposed")

### Library on the drive (proposed)

The user picks a folder once (for example `/Volumes/PhotoDrive`). The app creates:

```
Pulldown Library/
  Originals/2026/2026-11/IMG_1234.HEIC
  Originals/2026/2026-11/IMG_1234.MOV        (Live Photo video, same base name)
  Originals/2026/2026-11/IMG_1234-1.HEIC     (name collision, different content)
  .pulldown/index.sqlite                     (index database, WAL mode)
  .pulldown/thumbs/ab/abcdef....jpg          (thumbnail cache keyed by sha256)
  .pulldown/library.json                     (library id, schema version)
```

Folders are by capture date, falling back to the file date when there is no EXIF date.
Original filenames are kept, and a `-N` suffix is added only on a real collision. The
app remembers the last library via a security-scoped bookmark, and can open any other
`Pulldown Library` folder.

### Index (proposed)

`items`: id, relative_path, original_filename, size_bytes, sha256, media_kind
(photo / video / live_photo_still / live_photo_video / other), uti, capture_date,
width, height, duration_s, camera_make, camera_model, latitude, longitude,
live_pair_key, source_device_id, source_device_name, device_file_key, import_session_id,
imported_at, verified_at, deleted_from_device_at.

- `devices` (id, name, serial or persistent ID from ImageCaptureCore, first_seen).
- `import_sessions` (id, device_id, started_at, finished_at, copied, skipped_existing,
  skipped_icloud, failed, bytes).
- `device_file_key` = device id + device filename + size + device creation date. It is
  used for the fast "already copied?" check without downloading anything.
- `sha256` is unique per library. A file with the same content from another device or
  after a rename isn't stored twice. A second item row is linked to the existing file.
- A full-text index over filename, camera, device name and a formatted date, for search.
- Rebuild index: walk `Originals/`, hash, read metadata with ImageIO/AVFoundation, and
  recreate rows. History comes from the manifest (see Manifest).

### Import pipeline

1. Detect the device, request authorization, and wait for the catalog
   (`deviceDidBecomeReady(withCompleteContentCatalog:)`).
2. Diff the catalog against `device_file_key` to get the new items. Show the counts
   (new / already in library) before copying, and the choice **Everything / Oldest N
   items** with the estimated size and time for the choice. Sort new items by catalog
   creation date, oldest first, and take the first N (keeping Live Photo halves
   together, so a batch may be N+1).
3. Check free space on the drive against the total size of new items plus a margin.
   Refuse to start if it's short, and say by how much.
4. For each new item: download into `.pulldown/incoming/` on the same volume, fsync,
   read it back from disk computing sha256, confirm it passes **Verification** (below),
   atomically rename it into `Originals/...`, write the item row with `verified_at` in
   one transaction, then append a line to the manifest. Any failure removes the temp file and records the
   item as failed or iCloud-skipped. A row exists only for a fully verified file.
5. **Resume after interruption** (cable unplugged, drive ejected, app quit, Mac crash).
   The index is the only record of progress. There is no separate "position" to lose.
   Items are copied one at a time, and an item counts as done only once its row is
   committed. On the next run:
   - Any partial file left in `.pulldown/incoming/` is deleted.
   - The catalog diff from step 2 skips every item that already has a row, so the run
     continues with the remaining items. At most the one item in flight is copied again.
   - Crash window between rename and row commit: before renaming, if the destination
     path already holds a file with the same sha256, the executor reuses it and writes
     the row instead of creating a `-1` duplicate.
   - A disconnect mid-run ends the session as "interrupted" with its counts saved, and
     the UI says "Import stopped: iPhone disconnected. X of Y copied. Reconnect and
     press Import to continue."
6. Show progress: item N of M, bytes, speed, time left. Cancel is safe at any point.
7. Generate thumbnails after the copy (in the background), never blocking the copy.

### Verification (builder's call, made during design review)

The iPhone's "Automatic" transfer setting converts HEIC/HEVC to JPEG/H.264 while
sending, so the downloaded size can differ from the catalog size. That means size
equality can't be the check. A file is **verified** when all of these hold:
the download completed without error, the file is non-empty, ImageIO (photos) or
AVFoundation (videos) opens it as a valid asset, and its sha256 was computed from a
read-back of the file on the drive. If the downloaded extension differs from the catalog
extension, the session is flagged "converted by iPhone" and the one-time "Keep
Originals" tip is shown again, but the file still imports. `device_file_key` uses only
catalog-reported values (device id, filename, catalog size, creation date), so it stays
stable whatever the transfer setting.

### Manifest (builder's call, made during design review)

`.pulldown/manifest.jsonl` is append-only, with one JSON line per verified item:
`device_file_key`, device id and name, relative_path, sha256, import_session_id,
imported_at, and a separate line type for deletions. It's plain text, so it survives
database loss. **Rebuild index** reads the manifest first to restore device keys,
sessions and deletion history, then walks `Originals/` for files missing from the
manifest. So after a rebuild, the next import still recognizes items already copied.

### Free up space (confirm deletion)

- After an import, or any time a device is connected, the app shows
  "N items (X GB) on this iPhone are safely in your library."
- One action covers **all** eligible items. There is no subset selection or
  "keep recent" rule (user decision).
- Eligible items: present on the device now, with a matching row whose file exists,
  where the file's size and sha256 are re-checked **right before** deletion.
- The confirmation dialog states the count and size, that deleting from the iPhone also
  deletes from iCloud Photos and other devices if iCloud Photos is on, and that items go
  to Recently Deleted for 30 days before space is actually freed.
- Delete uses `ICCameraDevice.requestDeleteFiles`. Live Photo halves are deleted
  together or not at all. Results are recorded in `deleted_from_device_at`, and
  failures are listed.

### Browser

- Sidebar: All Items, Photos, Videos, Live Photos, Years and Months (with counts),
  Devices, Import Sessions.
- Main: a thumbnail grid grouped by day with sticky date headers, and adjustable
  thumbnail size.
- A search field (filename, camera, device, date text) and filters (type, date range).
- Detail: a large preview, playback for video and Live Photo, metadata, "Show in
  Finder" and "Open with default app" (Quick Look on Space).
- Works with no iPhone attached. If the drive is missing, it shows "Library drive not
  connected" with the expected volume name.

### Code structure (proposed)

The SwiftPM package has the modules below.

- `PulldownCore`: library layout, index (system SQLite3 via a thin wrapper; GRDB dropped so the build needs no network), hashing, metadata
  reading, import planner (diff), import executor, deletion planner. It has no
  ImageCaptureCore dependency.
- `PulldownDevice`: an ImageCaptureCore adapter behind a `PhotoSource` protocol
  (list files, download file to URL, delete files, device events).
- `PulldownApp`: the SwiftUI app (windows, view models).
- `FakePhotoSource` for tests: it simulates catalogs, iCloud-only items, size
  mismatches, mid-transfer unplug, and deletion failures.

## Left to the builder

- Exact Info.plist keys and entitlements that ImageCaptureCore authorization needs on
  macOS 27 (verify empirically with a real device).
  - Device spike (2026-12-03, real iPhone over USB, read-only `Pulldown --probe`): it
    worked with the current Info.plist, so no usage key or entitlement was needed. ImageCapture
    logged `device | authorized`. `ptpcamerad` checked `kTCCServiceSystemPolicyRemovableVolumes`,
    attributed to the launching host process. The authorization APIs are `IC_UNAVAILABLE(macos)`,
    so gating happens at session open / Trust. States went noDevice → needsUnlockAndTrust (transient,
    under 30 ms on a trusted phone) → loadingCatalog → ready in about 6 s. Catalog: 9454 items
    (HEIC 6070, JPG 3027, PNG 187, MOV 164, MP4 6), 17.14 GB, no zero sizes, no missing dates.
    UTIs are only `public.image`/`public.movie`, so the type comes from the extension. Every handle
    is `oid:` (`ptpObjectHandle` not used). The live-pair key always came from `groupUUID`
    (no name fallback), but most stills with a groupUUID have no MOV partner in the catalog.
    A 7.8 KB JPG downloaded with the same name and a size equal to catalogSize. HEIC names
    in the catalog suggest "Keep Originals", but HEIC→JPG conversion is unconfirmed. Still
    unverified: iCloud-only and unplug error codes, and the delete result shape. Details are in
    `.specship/artifacts/traces/manual-results.md` (MC-1 step 0).
- Test framework (resolved 2026-11-28): XCTest is unavailable without Xcode. Swift Testing works
  when the test target passes `-plugin-path /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing`.
  System SQLite 3.54 has FTS5.
- Visual design details within normal macOS conventions (SF Symbols, system colors,
  light and dark mode).
- Thumbnail size and cache eviction policy.
- How live_pair_key is derived (base name plus capture date is the expected approach;
  confirm against what the device exposes).

## Testing note

Most behavior is tested against `FakePhotoSource` and temp-directory libraries. Device
behavior (authorization, real catalog, deletion) needs a manual check with the user's
iPhone, and the plan must include a short manual test script for it.
