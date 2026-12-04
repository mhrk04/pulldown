# Sprint Contract: Pulldown, iPhone Photo Offload for Mac

**ID:** 001
**Created:** 2026-11-28
**Status:** active

---

## Goal

Build Pulldown, a native macOS app (SwiftPM + SwiftUI, no Xcode) that imports photos and
videos stored on a USB-connected iPhone into a "Pulldown Library" folder on a drive the
user picks. The app records every imported item in an index database and a plain-text
manifest inside that library, lets the user browse and search the library without the
phone attached, and frees iPhone storage by deleting verified items after one explicit
confirmation. It replaces the user's slow manual copying, removes the guesswork about
what was already copied, and makes old photos findable again. The approved design is
in `design.md`, and the research is in `artifacts/market-research.md`.

## Acceptance Criteria

Table-stakes items (TS-n) are from market-research.md.

**Library**
1. (TS-1) When the user picks a folder the first time, then `Pulldown Library/` is created
   there with `Originals/`, `.pulldown/index.sqlite`, `.pulldown/manifest.jsonl` and
   `.pulldown/library.json`. After an app relaunch the same library opens automatically.
2. When the library drive isn't mounted at launch, then the window shows "Library drive
   not connected" with the expected volume name, and Import is disabled.
3. When an existing `Pulldown Library` folder is chosen, then it opens without changes to
   `Originals/`.

**Import**
4. (TS-2) When a device catalog is ready, then before copying the app shows the counts
   "N new · M already in library · K not on this iPhone", the destination path and the
   drive's free space.
5. When the user chooses "Oldest N items", then exactly the N new items with the oldest
   catalog creation dates are imported, and Live Photo pairs are kept together (the batch
   may be N+1). Items already in the library don't count toward N.
6. When the user chooses "Everything", then all new items are imported.
7. (TS-5) When an item is imported, then it's stored at
   `Originals/YYYY/YYYY-MM/<original filename>`, using the capture date (EXIF, then
   the catalog creation date, then the file date).
8. (TS-6) When a file with the same name but different content already exists at the
   destination, then the new file is saved as `<name>-1.<ext>` (then -2, ...). No file
   is ever overwritten.
9. When an item's content (sha256) already exists in the library, then no second file is
   written, and a row linked to the existing file is recorded.
10. (TS-3) When an item is recorded as imported, then its file was downloaded without error,
    is non-empty, opens with ImageIO/AVFoundation, and its sha256 was computed from a
    read-back on the drive. The row and the manifest line both exist.
11. When the same unchanged iPhone is imported a second time, then 0 items are copied
    and the summary says so.
12. (TS-7) While importing, the UI shows the item count, bytes, speed and estimated time
    left. Cancel stops after the current item and leaves no partial files in `Originals/`.
13. When the device disconnects mid-import, then the session is saved as "interrupted"
    with its counts, the UI says "Import stopped: iPhone disconnected. X of Y copied", and
    on the next Import only the remaining items are copied.
14. When the app starts or an import begins, then leftover files in `.pulldown/incoming/`
    are deleted.
15. When the destination file already exists with the same sha256 as the item being
    committed (a crash between rename and commit), then the executor records the existing
    file instead of creating a `-1` duplicate.
16. When the new items need more space than the drive has free (plus a 1 GB margin),
    then Import refuses to start and states the shortfall.
17. (TS-12) When an item fails to download or downloads 0 bytes, then it's counted as
    "not on this iPhone (iCloud-only)", isn't recorded as imported, and the summary
    explains that it lives only in iCloud.
18. When the downloaded file's extension differs from the catalog's (the "Automatic"
    transfer setting), then the item still imports and a tip recommends Settings > Apps >
    Photos > Transfer to Mac or PC > Keep Originals.

**Free up space**
19. (TS-4) When a device is connected and items on it are imported, then the app shows
    "N items (X GB) on this iPhone are safely in your library" with a "Free Up Space…"
    button. The action covers all eligible items, with no subset.
20. When the user presses Free Up Space, then a confirmation dialog states the count and
    size, warns that iCloud Photos deletes the items from other devices too, and says
    they stay in Recently Deleted for 30 days. Nothing is deleted unless the user
    confirms.
21. When deletion is confirmed, then each item's library file is re-hashed just before
    deletion. Only items whose file still exists with a matching sha256 are deleted.
    Mismatches are listed and skipped.
22. When a Live Photo still or video fails verification, then neither half is deleted.
23. When deletion completes, then `deleted_from_device_at` and a manifest "deleted" line
    are written for each deleted item, and failures are listed to the user.

**Browser**
24. (TS-8) When the library opens, then a grid shows all items grouped by capture day, with
    sticky day headers showing the date and item count, newest first.
25. (TS-9) When thumbnails are shown, then they're generated once into
    `.pulldown/thumbs/` and reused on the next launch. Scrolling never waits for
    thumbnail generation, and placeholders appear instead.
26. (TS-11) When the user selects a sidebar entry (All, Photos, Videos, Live Photos, a
    year or month, a device, an import session), then the grid shows only those items,
    and each entry shows its count.
27. (TS-11) When the user types in search, then the grid filters by filename, camera,
    device name and date text within 300 ms for a library of 50,000 items.
28. (TS-10) When an item is opened, then a large preview shows. Videos and Live Photos
    play. Metadata (date, size, dimensions, camera, device, import session) is shown, and
    "Show in Finder" reveals the file. Space opens Quick Look.
29. The browser works with no iPhone connected.
30. When "Rebuild Index" is run, then the index is recreated from `manifest.jsonl` plus
    a walk of `Originals/`, and a following import of the same phone copies 0 items.

**App shell**
31. When the phone is locked or hasn't trusted the Mac, then the app says "Unlock your
    iPhone and tap Trust" instead of showing an empty device.
32. Keyboard: Space, Return, Cmd+F, Cmd+= / Cmd+-, Cmd+I, Cmd+Shift+R, arrow keys and Esc
    work as listed in market-research.md.
33. Every button has visible enabled, disabled, hover and focus states, and the app
    supports light and dark mode.

## Failure Modes

1. A file is deleted from the iPhone whose library copy is missing, truncated or changed.
2. Delete runs without the confirmation dialog, or is triggered by a preset checkbox.
3. An interrupted import leaves a partial file in `Originals/` or a row without a file.
4. Re-importing creates `IMG_1234-1.HEIC` copies of identical content.
5. "Oldest N" imports newest items, counts already-imported items, or splits a Live Photo.
6. An iCloud-only item is recorded as imported or offered for deletion.
7. Size inequality alone (the "Automatic" setting) makes every item count as iCloud-only.
8. The library path is hard-coded or not remembered, or a security-scoped bookmark is
   not used, so access fails after relaunch.
9. Thumbnail generation runs on the main thread and the grid stutters, or all thumbnails
   are regenerated on every launch.
10. A full-drive rehash runs on every launch.
11. Index loss means the next import re-copies everything (the manifest is ignored).
12. Only happy paths are tested. There are no tests for disconnect, iCloud-only items,
    collisions, a full drive or a verification mismatch.
13. Empty states are missing: no library chosen, an empty library, no device, a device
    with 0 new items, and a search with no results.
14. Hard-coded colors break dark mode.

## Scope

**IN scope:** everything in the acceptance criteria above. Building with SwiftPM, a
bundle script producing `Pulldown.app` (ad-hoc signed), a FakePhotoSource test double,
and a manual test script for a real iPhone.

**OUT of scope:** the Mac Photos.app library, editing, albums, ratings, faces, a map,
Wi-Fi transfer, auto-import on plug-in, a menu-bar agent, downloading from iCloud,
multi-drive sync, Windows/Linux, App Store or notarized distribution, and subset
deletion.

## Design Spec

- **Design system:** native SwiftUI with macOS conventions (`NavigationSplitView`,
  `Table`/`LazyVGrid`, `.toolbar`, `.confirmationDialog`/`.alert`).
- **Color palette:** system semantic colors only. Accent = system accent (follows the
  user). Success = `Color.green`, Error = `Color.red`, Warning = `Color.orange`.
  Neutrals = `.primary`, `.secondary` and the window background. No hex literals.
- **Typography:** SF Pro via system text styles. The day header is `.headline`, metadata
  is `.callout`/`.caption`, and numbers use `.monospacedDigit()`.
- **Layout:** sidebar 220 pt (min 180) + grid + optional detail. Toolbar: device status
  chip, Import (Cmd+I), Free Up Space, search. Grid cell presets are 100/160/240 pt
  with 2 pt spacing. Minimum window size 900x600.
- **Component library:** SwiftUI built-ins. QuickLook (`QLPreviewPanel`) and AVKit
  `VideoPlayer`.
- **Icon set:** SF Symbols.
- **Dark mode:** yes, following the system.
- **Key interactions:** import sheet with an Everything / Oldest N stepper and an
  estimate, progress sheet with cancel, Free Up Space confirmation, Quick Look on Space.

## Market Research Reference

See: `.specship/specs/001-iphone-photo-offload/artifacts/market-research.md`

**Target quality:** Match Image Capture's direct import and Apple Photos' day-grouped
grid, plus Photo Mechanic's incremental tracking. Implement all 12 table-stakes items.

## Non-Functional Requirements

- **Performance:** for a 50,000-item library, launch to first grid in under 2 s and
  search in under 300 ms. The importer is bound by USB and drive throughput, not CPU.
- **Reliability:** all writes are crash-safe (temp file, then fsync, then atomic rename,
  then a DB transaction). SQLite runs in WAL mode.
- **Security:** the app runs locally with no network access. The library is reached only
  through a user-granted security-scoped bookmark. No telemetry.
- **Testing:** `swift test` covers PulldownCore, including every failure mode above,
  against FakePhotoSource and temp directories.
- **Accessibility:** VoiceOver labels on grid cells (date and type), and full keyboard
  navigation.

## Risks & Unknowns

- The ImageCaptureCore authorization keys and entitlements needed on macOS 27 without
  Xcode signing (ad-hoc). Mitigation: verify early with a real device in M4.
- How ImageCaptureCore exposes Live Photo pairs and iCloud-only placeholders on the
  user's iOS version.
- Whether `swift test` under Command Line Tools supports XCTest and/or Swift Testing.
  Check in M1.
- GRDB.swift via SwiftPM requires network access to fetch the package once.

## Execution Config

```yaml
model_routing:
  planner: opus
  worker: sonnet
  validator: sonnet
  alignment: opus
autonomy: guided
```

## Pre-Generated Test Cases

See: `.specship/specs/001-iphone-photo-offload/artifacts/test-cases.md`

## Validation Results

| Validator | Result | Details |
|-----------|--------|---------|
| Code Review | pending | |
| Security | pending | |
| Integration | pending | |
| Design | pending | |
| Alignment | pending | |

**Aggregate Verdict:** pending
