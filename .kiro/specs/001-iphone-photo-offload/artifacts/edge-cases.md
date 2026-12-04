# Edge Cases: contract 001 (from failure modes)

### EC-001-1: library file changed after import
**Failure mode:** FM1 · **Input:** truncate the library file to half its size before Free Up Space
**Expected:** item skipped and listed as "changed". **Broken impl:** deletes it based on the row alone.

### EC-001-2: delete without confirmation
**Failure mode:** FM2 · **Input:** call the deletion executor directly from a test
**Expected:** does not compile without a `ConfirmedDeletion`. **Broken impl:** a public `delete(items:)`.

### EC-001-3: unplug mid-file
**Failure mode:** FM3 · **Input:** Fake throws halfway through writing item 2
**Expected:** Originals has only item 1, incoming is empty, there's 1 row. **Broken impl:** a partial IMG_2 in Originals.

### EC-001-4: same photo, two phones
**Failure mode:** FM4 · **Input:** Fake devices A and B both have identical IMG_1 bytes
**Expected:** 1 file and 2 rows (one per device). **Broken impl:** IMG_1-1.HEIC.

### EC-001-5: Oldest N when N > new count
**Failure mode:** FM5 · **Input:** `.oldest(100)` with 4 new items · **Expected:** 4 selected, no error.
**Broken impl:** crash, or re-selecting known items.

### EC-001-5b: Oldest N with N = 0
**Failure mode:** FM5 · **Input:** `.oldest(0)` · **Expected:** the UI stepper minimum is 1, and the planner rejects 0.

### EC-001-6: iCloud item offered for deletion
**Failure mode:** FM6 · **Input:** after a session with 1 iCloud-only item, compute the eligible set
**Expected:** the item isn't present. **Broken impl:** it's offered.

### EC-001-7: all converted
**Failure mode:** FM7 · **Input:** every download size differs from the catalog (valid JPEGs)
**Expected:** all import. **Broken impl:** `notOnDevice == all`.

### EC-001-8: relaunch access
**Failure mode:** FM8 · **Input:** a stale bookmark (`bookmarkDataIsStale`) · **Expected:** it's refreshed and saved again, and access works.

### EC-001-9: no main-thread thumbnails
**Failure mode:** FM9 · **Input:** `ThumbnailStore.thumbnail` called from the main actor · **Expected:** it's an async API whose generation runs off the main actor (enforced by actor isolation).

### EC-001-10: no full rehash on launch
**Failure mode:** FM10 · **Input:** open a library of 1,000 items with a hashing spy · **Expected:** 0 hash calls.

### EC-001-11: manifest has a corrupt line
**Failure mode:** FM11 · **Input:** truncate the last manifest line (crash mid-append) · **Expected:** rebuild skips that line with a warning and restores the others.

### EC-001-12: duplicate filename within one batch
**Failure mode:** FM4/FM12 · **Input:** two catalog items both named IMG_1.HEIC with different bytes and the same month
**Expected:** IMG_1.HEIC and IMG_1-1.HEIC.

### EC-001-13: empty states
**Failure mode:** FM13 · **Input:** no library, an empty library, no device, 0 new items, a search with no hits
**Expected:** each shows a distinct message with a next action (covered by MC-3).

### EC-001-14: special characters in names
**Input:** a catalog name with a slash, a colon or "..", or a name 300 bytes long · **Expected:** sanitized to a safe single path component that stays inside Originals.
**Broken impl:** path traversal, or a write failure.

### EC-001-15: dark mode colors
**Failure mode:** FM14 · **Input:** grep the sources for `Color(red:` and hex literals · **Expected:** none in the UI module.
