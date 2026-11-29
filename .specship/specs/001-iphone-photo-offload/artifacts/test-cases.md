# Pre-generated Test Cases: contract 001

These are written before any code exists. Unit cases run under `swift test` against
`FakePhotoSource` and a temp-directory library. "Fake" below means FakePhotoSource
configured with catalog entries `(name, size, created, kind, behavior)`, where behavior
is one of `ok`, `fail`, `zeroBytes`, `converted(ext)` or `disconnectAfter(k)`.

### TC-001-1: create library layout
**Type:** unit · **Criterion:** AC1
**Setup:** empty temp dir · **Action:** `Library.create(at:)`
**Expected:** `Pulldown Library/Originals/`, `.pulldown/index.sqlite`, `.pulldown/manifest.jsonl`, `.pulldown/library.json` (with `id`, `schemaVersion: 1`) exist.
**Failure signal:** any path is missing, or library.json fails to decode.

### TC-001-1b: library location persists
**Type:** unit · **Criterion:** AC1
**Setup:** `LibraryLocationStore` with an in-memory defaults suite · **Action:** save, then load from a new store instance
**Expected:** the same URL is resolved from the bookmark data. **Failure signal:** nil or a different path.

### TC-001-2: missing drive state
**Type:** unit · **Criterion:** AC2
**Setup:** stored bookmark pointing to a deleted temp dir · **Action:** `AppModel.load()`
**Expected:** state `.libraryUnavailable(volumeName:)` with the expected name, and `canImport == false`.
**Failure signal:** crash, or state `.ready`.

### TC-001-3: open existing library untouched
**Type:** unit · **Criterion:** AC3
**Setup:** a library with 3 files in Originals · **Action:** `Library.open(at:)`
**Expected:** the Originals file list and mtimes are unchanged. **Failure signal:** a file moved, rewritten or added.

### TC-001-4: plan counts
**Type:** unit · **Criterion:** AC4
**Setup:** Fake with 5 items: 2 already in the index, 1 `fail`, 2 new · **Action:** `ImportPlanner.plan()`
**Expected:** `new == 3` (the `fail` item isn't known as iCloud-only until downloaded), `alreadyInLibrary == 2`, plus `destinationPath` and `freeBytes` populated. After execution the summary shows `notOnDevice == 1`.
**Failure signal:** counts are off, or already-imported items are listed as new.

### TC-001-5a: oldest N picks oldest new
**Type:** unit · **Criterion:** AC5
**Setup:** 10 new items with created dates d1 < … < d10, plus d0 already imported · **Action:** plan with `.oldest(3)`
**Expected:** the selection is exactly {d1, d2, d3}. **Failure signal:** contains d0 or d8–d10.

### TC-001-5b: oldest N keeps Live Photo pair
**Type:** unit · **Criterion:** AC5
**Setup:** items 3 and 4 are a Live Photo pair (IMG_3.HEIC + IMG_3.MOV) · **Action:** `.oldest(3)`
**Expected:** 4 items are selected, including both halves. **Failure signal:** 3 items with one half.

### TC-001-6: everything
**Type:** unit · **Criterion:** AC6
**Setup:** 7 new, 2 known · **Action:** `.everything` · **Expected:** 7 selected. **Failure signal:** ≠ 7.

### TC-001-7: date path
**Type:** unit · **Criterion:** AC7
**Setup:** a photo with EXIF 2024-03-05 and catalog date 2025-01-01 · **Action:** import
**Expected:** `Originals/2024/2024-03/IMG_1.HEIC`. With no EXIF, the 2025-01 folder is used.
**Failure signal:** the wrong folder, or the import date is used.

### TC-001-8: name collision
**Type:** unit · **Criterion:** AC8
**Setup:** an existing `Originals/2024/2024-03/IMG_1.HEIC` with different bytes · **Action:** import IMG_1.HEIC
**Expected:** `IMG_1-1.HEIC` is written and the original's bytes are unchanged. A third item gives `-2`.
**Failure signal:** overwrite, or an error.

### TC-001-9: content dedup
**Type:** unit · **Criterion:** AC9
**Setup:** two catalog items with different names and identical bytes · **Action:** import both
**Expected:** 1 file in Originals and 2 item rows with the same `relative_path`. **Failure signal:** 2 files.

### TC-001-10: verification required
**Type:** unit · **Criterion:** AC10
**Setup:** a Fake item whose bytes are not a decodable image · **Action:** import
**Expected:** failed, no row, no manifest line, no file in Originals, incoming/ empty.
**Failure signal:** a row exists.

### TC-001-10b: row and manifest agree
**Type:** unit · **Criterion:** AC10
**Action:** import 3 valid items · **Expected:** 3 rows with `verified_at` and sha256 equal to the sha256 of the files on disk, plus 3 manifest lines with matching keys.
**Failure signal:** mismatch or missing line.

### TC-001-11: idempotent re-import
**Type:** unit · **Criterion:** AC11
**Action:** import everything twice from the same Fake · **Expected:** the second session has `copied == 0` and `alreadyInLibrary == n`.
**Failure signal:** copied > 0, or `-1` files exist.

### TC-001-12a: progress reporting
**Type:** unit · **Criterion:** AC12
**Action:** import 4 items, collecting progress events · **Expected:** monotonic `completedItems` 1…4 and `completedBytes`, with `bytesPerSecond > 0` after the first item.
**Failure signal:** non-monotonic or missing events.

### TC-001-12b: cancel is clean
**Type:** unit · **Criterion:** AC12
**Action:** cancel after the 2nd item's progress event · **Expected:** 2 rows (the item in flight may finish as the 3rd), status `.cancelled`, nothing partial in Originals or incoming.
**Failure signal:** a partial file or orphan row.

### TC-001-13: disconnect then resume
**Type:** integration · **Criterion:** AC13
**Flow:** 1. Fake `disconnectAfter(3)` with 6 items, import → status `.interrupted`, copied 3. 2. Reconnect the Fake normally, plan again → new == 3. 3. Import → copied 3, 6 rows in total, no duplicates.
**Failure signal:** a re-copy of the first 3, or a missing session record.

### TC-001-14: incoming cleanup
**Type:** unit · **Criterion:** AC14
**Setup:** junk files in `.pulldown/incoming/` · **Action:** `Library.open` · **Expected:** incoming is empty. **Failure signal:** a junk file remains.

### TC-001-15: crash-window recovery
**Type:** unit · **Criterion:** AC15
**Setup:** place the exact bytes of item A at its destination path with no row · **Action:** import A
**Expected:** 1 file (no `-1`) and a row pointing to it. **Failure signal:** an `IMG-1` duplicate.

### TC-001-16: insufficient space
**Type:** unit · **Criterion:** AC16
**Setup:** an injected `freeBytes` of 2 GB, with new items totalling 1.5 GB · **Action:** plan
**Expected:** `.insufficientSpace(shortBy: 0.5 GB)` (1.5 + 1 margin − 2), and the executor doesn't start.
**Failure signal:** the import starts.

### TC-001-17: iCloud-only skip
**Type:** unit · **Criterion:** AC17
**Setup:** one `fail` item and one `zeroBytes` item · **Action:** import · **Expected:** `notOnDevice == 2`, no rows, and both listed in the session's skipped list.
**Failure signal:** a row exists, or they're counted as failed-other.

### TC-001-18: converted transfer
**Type:** unit · **Criterion:** AC18
**Setup:** catalog `IMG_1.HEIC` size 2 MB, download `converted("JPG")` with 3 MB of valid JPEG · **Action:** import
**Expected:** imported as `IMG_1.JPG`, `session.convertedByDevice == true`, and `device_file_key` uses the catalog values. A second import copies 0.
**Failure signal:** skipped as iCloud-only, or re-copied the next time.

### TC-001-19: eligible set
**Type:** unit · **Criterion:** AC19
**Setup:** Fake with 5 items, 3 imported · **Action:** `DeletionPlanner.eligible()` · **Expected:** 3 items with total bytes equal to the sum. **Failure signal:** includes non-imported items.

### TC-001-20: confirmation text
**Type:** unit · **Criterion:** AC20
**Action:** `DeletionConfirmation(count: 3, bytes: 3_200_000_000).message`
**Expected:** contains "3 items", "3.2 GB", "iCloud" and "Recently Deleted" with "30 days". The `delete` function requires a `ConfirmedDeletion` token that can only be built by the confirm action.
**Failure signal:** missing wording, or delete is callable without confirmation.

### TC-001-21: re-verify before delete
**Type:** unit · **Criterion:** AC21
**Setup:** 3 eligible items. Modify the bytes of file #2 and remove file #3 · **Action:** confirm delete
**Expected:** the Fake receives a delete for #1 only, and the result lists #2 (mismatch) and #3 (missing).
**Failure signal:** #2 or #3 deleted.

### TC-001-22: Live pair atomic
**Type:** unit · **Criterion:** AC22
**Setup:** a pair where the MOV's library file is corrupted · **Action:** delete · **Expected:** neither half is deleted. **Failure signal:** the HEIC is deleted.

### TC-001-23: deletion recorded
**Type:** unit · **Criterion:** AC23
**Setup:** the Fake fails the delete of 1 of 3 · **Action:** delete · **Expected:** 2 rows with `deleted_from_device_at`, 2 manifest `deleted` lines, and 1 failure reported.
**Failure signal:** the failed item is marked deleted.

### TC-001-24: day grouping
**Type:** unit · **Criterion:** AC24
**Setup:** items on 2025-11-14 (2) and 2025-11-15 (1) · **Action:** `BrowserQuery.sections()`
**Expected:** [Nov 15 (1), Nov 14 (2)], newest first. **Failure signal:** wrong order or count.

### TC-001-25: thumbnail cache reuse
**Type:** unit · **Criterion:** AC25
**Action:** request a thumbnail twice with new `ThumbnailStore` instances · **Expected:** the generator is invoked once, and the file is at `.pulldown/thumbs/<sha[0..2]>/<sha>.jpg`.
**Failure signal:** generated twice.

### TC-001-26: sidebar filters and counts
**Type:** unit · **Criterion:** AC26
**Setup:** 4 photos, 2 videos, 1 Live pair, across 2 devices and 2 sessions · **Action:** query each filter
**Expected:** the counts match. A Live Photo counts as 1 item in All and in Live Photos. **Failure signal:** any mismatch.

### TC-001-27: search speed and match
**Type:** unit · **Criterion:** AC27
**Setup:** 50,000 synthetic rows · **Action:** search "IMG_42", "iPhone 15", "2024-03"
**Expected:** correct matches, each under 300 ms (measured). **Failure signal:** wrong results or too slow.

### TC-001-28: detail metadata
**Type:** unit · **Criterion:** AC28
**Action:** `ItemDetail(for:)` · **Expected:** date, size, dimensions, camera, device and session name are present, and `fileURL` resolves inside the library. **Failure signal:** missing fields. (The UI part is covered by MC-5.)

### TC-001-29: browse without device
**Type:** unit · **Criterion:** AC29
**Action:** `AppModel` with no device and a ready library · **Expected:** the grid query returns items, and the device panel state is `.noDevice`. **Failure signal:** the grid is empty or blocked.

### TC-001-30: rebuild from manifest
**Type:** integration · **Criterion:** AC30
**Flow:** 1. Import 5 items, including 1 that is later deleted from the device. 2. Delete index.sqlite. 3. Rebuild → 5 rows with device keys, sessions and the deletion timestamp restored. 4. Add a file to Originals by hand → rebuilt as a row without a device key. 5. Import the same Fake again → copied 0.
**Failure signal:** a re-copy, or lost deletion history.

### TC-001-31: locked device message
**Type:** unit · **Criterion:** AC31
**Setup:** Fake emits `.locked` · **Expected:** device state `.needsUnlockAndTrust`, with the message containing "Unlock your iPhone" and "Trust". **Failure signal:** `.ready` with 0 items.

### TC-001-32/33: keyboard, states, dark mode
**Type:** manual · **Criteria:** AC32, AC33 · Covered by MC-6 and MC-7 in `manual-checks.md`.
