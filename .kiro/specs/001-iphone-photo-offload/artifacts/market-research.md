# Market Research: iPhone photo offload + library browser (Mac)

Date: 2026-11-28. Content from sources was rephrased for compliance with licensing restrictions.

## Research Sources

1. How-to round-ups for moving iPhone photos to an external drive on a Mac. They all
   land on Image Capture or Photos, and advise verifying before deleting:
   [positioniseverything](https://www.positioniseverything.net/how-to-transfer-photos-from-an-iphone-to-an-external-hard-drive-using-a-mac/),
   [itechguides](https://www.itechguides.com/how-to-transfer-iphone-photos-to-an-external-drive-using-a-mac/)
2. Apple Community threads on Image Capture: "Delete after import" doing nothing, the
   import folder not being remembered, and advice not to trust delete-after-import:
   [thread 252648589](https://discussions.apple.com/thread/252648589),
   [thread 251033850](https://discussions.apple.com/thread/251033850)
3. Apple Community and other sources on "Optimize iPhone Storage" hiding originals from
   Image Capture: [fonepaw](https://blog.fonepaw.com/image-capture-not-showing-photos-all-photos.html),
   [thread 252358606](https://discussions.apple.com/thread/252358606)
4. Photo Mechanic ingest, with incremental "copy new photos only" tracking and
   duplicate-suffix behavior: [Camera Bits wiki](http://wiki.camerabits.com/en/index.php/Ingesting_Images),
   [Scenarios](http://wiki.camerabits.com/en/index.php?title=Scenarios)
5. Magic Ingest (Raycast), with background import, date filtering and SHA-256
   verification: [raycast.com](https://www.raycast.com/dustintchambers/magic-ingest)
6. iMazing photo export over USB without iCloud: [imazing.com](https://imazing.com/guide_category/photos)
7. Lightroom Classic grid conventions (G for grid, Space for a single image, +/- for
   thumbnail size): [Adobe quick tips](https://helpx.adobe.com/lightroom-classic/how-to/quick-tips-lightroom-classic.html)
8. Folder-first Mac viewers (MPViewer, PeekView, FFFFinder, ApolloOne reviews), covering
   fast thumbnails from embedded previews, one continuous grid across subfolders, and
   complaints about slow HEIC folders: [MPViewer](https://apps.apple.com/us/app/mpviewer-raw-photo-viewer/id6794488651),
   [PeekView](https://apps.apple.com/qa/app/peekview-fast-photo-browser/id6758218844),
   [ApolloOne reviews](https://apps.apple.com/us/app/apolloone-photo-video-viewer/id1044484672?mt=12&platform=mac&see-all=reviews)

## Reference Products

Image Capture (built in), Apple Photos (Mac), Photo Mechanic, iMazing, Magic Ingest,
and folder-first viewers (MPViewer, PeekView, FFFFinder).

## What's Good / What's Bad

- **Image Capture.** Good: direct USB import to any folder, and it shows the device's
  thumbnails. Bad: no memory of what was imported, "delete after import" is unreliable
  and the community advises against it, the import folder is sometimes forgotten, and
  there's no browsing afterwards. (Sources 2, 3)
- **Apple Photos.** Good: a polished day/month/year grid. Bad: it locks originals into
  a library package, which is the reason this user's Mac and phone fill up.
- **Photo Mechanic.** Good: incremental ingest that remembers downloaded files, and
  structured folder naming. Bad: duplicate suffixes (A, B) when incremental mode is off,
  and it's an expensive pro tool. (Source 4)
- **Magic Ingest.** Good: background import, date filter, SHA-256 verification. (Source 5)
- **iMazing.** Good: USB export without iCloud. Bad: paid, and a general device manager
  rather than an offload workflow. (Source 6)
- **Folder viewers.** Good: no import step, fast thumbnails from embedded previews, a
  continuous grid across subfolders. Bad: slow on HEIC-heavy folders (ApolloOne
  reviews), and no device awareness. (Source 8)

## Table Stakes Features

1. Direct USB import to a user-chosen folder, remembered between runs (sources 1, 2, 6).
2. Incremental import: "new items only" (sources 4, 5).
3. Copy verification before any deletion (sources 1, 2, 5).
4. Deletion only after verification, with explicit confirmation (sources 1, 2).
5. Date-based folder structure (sources 4, 5).
6. Collision-safe filenames without silent overwrite (source 4).
7. Progress with count, speed and cancel (sources 4, 5).
8. Thumbnail grid browsing grouped by date (Apple Photos, source 8).
9. Fast thumbnails from embedded previews and a cache (source 8).
10. Full-size preview, video playback, Show in Finder (sources 7, 8).
11. Filter by type and date, plus search (sources 5, 8).
12. Clear explanation when iCloud-only items can't be imported (source 3).

## Professional UX Patterns

- Before importing, show "N new, M already imported", like Photo Mechanic's incremental mode.
- Show the destination path and free space before you press Import.
- Delete only through a separate, explicit step, never as a checkbox set beforehand
  (the Image Capture lesson).
- Grid: sticky day headers ("Fri, 14 Nov 2025 · 42 items"), 2 pt cell spacing,
  thumbnail size presets around 100/160/240 pt, and badges for video duration and Live
  Photo.
- Keyboard: Space for Quick Look, Return to open the detail view, Cmd +/- for thumbnail
  size, Cmd F for search, arrow keys to move the selection.
- Progress: "251 of 500 · 3.4 GB of 7.1 GB · 38 MB/s · about 2 min left".

## Design Reference

Standard macOS three-area window: sidebar about 220 pt using
`NavigationSplitView`, a grid in the content area, and a toolbar with the device
status, the Import button and search. System font (SF Pro), system colors, light and
dark mode, and SF Symbols (`iphone`, `externaldrive`, `photo`, `video`, `livephoto`,
`trash`).

## Keyboard Shortcuts

Space (Quick Look), Return (open), Cmd+F (search), Cmd+= / Cmd+- (thumbnail size),
Cmd+I (import), Cmd+Shift+R (reveal in Finder), arrow keys (move selection), Esc
(close detail).

## Common Complaints (these become quality requirements)

- Photos missing from the import because they were iCloud-only, with no explanation.
- Delete-after-import silently not deleting, or deleting before the copy was safe.
- The destination folder forgotten between sessions.
- Duplicate copies on re-import.
- Slow thumbnail loading for HEIC on external drives.

## Our Target

- **Must-have:** table stakes 1 to 12, partial import (Oldest N), resume after
  disconnect, and an index rebuildable from the manifest.
- **Nice-to-have (not in this mission):** a map view, a menu-bar agent, auto-import
  when plugged in.
- **Explicitly skip:** ratings and labels, editing, cloud upload, face search.
- **Quality bar:** behaves like a native Mac app, never loses or duplicates a photo,
  and never deletes something unverified.
