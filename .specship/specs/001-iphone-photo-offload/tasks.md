# Pulldown Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development. Each `### Task` is dispatched to a fresh subagent and reviewed before the next starts. Steps use checkbox (`- [ ]`) syntax. TDD via superpowers:tdd: write the test, watch it fail, implement, watch it pass, commit.

**Goal:** A native macOS app that imports on-device iPhone photos/videos into a "Pulldown Library" on a chosen drive, indexes and browses them, and frees iPhone space after verified, confirmed deletion.

**Architecture:** A SwiftPM package with three library modules and one app target. `PulldownCore` holds all logic (library layout, SQLite index, manifest, planner, executor, deletion, browser queries, thumbnails). It sees the phone only through the `PhotoSource` protocol, so every rule is tested against `FakePhotoSource`. `PulldownDevice` adapts ImageCaptureCore to `PhotoSource`. `PulldownApp` is SwiftUI over an `@Observable` `AppModel`.

**Tech Stack:** Swift 6.4 (Command Line Tools, no Xcode), SwiftUI, ImageCaptureCore, ImageIO, AVFoundation/AVKit, QuickLookUI, CryptoKit, system SQLite3 (FTS5), Swift Testing.

**Spec:** `.specship/specs/001-iphone-photo-offload/design.md` (approved), `requirements.md` (contract, AC1–33, FM1–14), `artifacts/test-cases.md`, `artifacts/edge-cases.md`, `artifacts/manual-checks.md`.

## Global Constraints

- Build: `swift build`. Test: `swift test`. Every test target sets `swiftSettings: [.unsafeFlags(["-plugin-path", "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"])]`. XCTest is unavailable, so use `import Testing` only.
- Platform: `.macOS(.v14)` minimum. Swift language mode 6 (strict concurrency).
- No third-party dependencies. SQLite via `import SQLite3` plus `linkerSettings: [.linkedLibrary("sqlite3")]`.
- No network access in the app. No telemetry.
- Library folder name `Pulldown Library`. Internal dir `.pulldown/` holds `index.sqlite` (WAL), `manifest.jsonl`, `library.json` `{"id": UUID, "schemaVersion": 1}`, `incoming/`, `thumbs/<sha[0..<2]>/<sha>.jpg`.
- Originals path `Originals/YYYY/YYYY-MM/<sanitized original filename>`, collision suffix `-1`, `-2`, … before the extension.
- `device_file_key` = `"\(deviceID)|\(deviceFileName)|\(catalogSize)|\(Int(creationDate.timeIntervalSince1970))"`. Catalog values only.
- Space margin: 1_000_000_000 bytes.
- An item is "verified" when the download had no error, the file is non-empty, `MediaInspector` decodes it, and sha256 was computed from a read-back on the drive. Size equality is NOT required.
- Download error `.notOnDevice` or a zero-byte result means "not on this iPhone (iCloud-only)".
- Commit order per item: incoming file → fsync → read-back sha256 → verify → atomic rename into Originals → one DB transaction (item row + session counters) → manifest append + fsync.
- UI: system semantic colors and SF Symbols only. No `Color(red:…)` or hex in `PulldownApp`.
- Exact user copy:
  - Not-mounted: `Library drive not connected` + `Connect "<volume>" to browse your library.`
  - Locked: `Unlock your iPhone and tap Trust`
  - Interrupted: `Import stopped: iPhone disconnected. <X> of <Y> copied. Reconnect and press Import to continue.`
  - Eligible banner: `<N> items (<size>) on this iPhone are safely in your library.`
  - Delete dialog message: `Delete <N> items (<size>) from this iPhone? If iCloud Photos is on, they will also be deleted from iCloud and your other devices. They stay in Recently Deleted on the iPhone for 30 days before the space is freed.`
  - iCloud summary: `<K> items are stored only in iCloud and were skipped.`
  - Converted tip: `Your iPhone converted some photos while sending. For exact originals, set Settings > Apps > Photos > Transfer to Mac or PC to Keep Originals.`
- Sizes are formatted with `ByteCountFormatter` `.file` style (decimal, e.g. "3.2 GB").
- **Git history (user requirement: one readable, sequential trail of progress):**
  - The `commit-msg` hook (`scripts/git-hooks/commit-msg`, installed by `scripts/install-hooks.sh`) prefixes every commit with a running number `#NNN`. Never type the number yourself, and never bypass the hook (`--no-verify`).
  - Message format: `[specship] M<milestone>.<task> <type>: <summary>`, where type is one of `test` (failing test, RED), `feat` (implementation, GREEN), `fix`, `refactor`, `docs` or `chore`. Example: `#012 [specship] M3.2 feat: oldest-N planner keeps Live Photo pairs`.
  - Each task makes at least two commits in order: the RED `test` commit (tests compile and fail), then the GREEN `feat` commit (all tests pass). UI tasks without unit tests make one `feat` commit with screenshots noted in the body.
  - Commit only on `main`, one task at a time, in plan order. No amend, rebase, squash or force-push, so the numbers stay sequential and never get reused.
  - Stage files by name. Never commit `.build/`, `build/` or `.specship/artifacts/`.
  - When a milestone's gate passes, add an annotated tag: `git tag -a m<N>-<slug> -m "Milestone N complete: <name>"` (for example `m1-scaffold`, `m2-library`, `m3-import`, `m4-delete-device`, `m5-browser-data`, `m6-app-ui`, `m7-acceptance`).
  - View progress: `git log --oneline` (every step) and `git tag -n` (milestones).

## Review Focus

1. **Filenames from the device that are hostile or odd** (`../x`, `a/b`, `:`, an empty name, 300 bytes, emoji or NFD Unicode). They must become one safe path component inside Originals. Pinned in Task 2.1 (`sanitizeRejectsTraversal`, `sanitizeTruncatesLongNames`).
2. **The drive is ejected mid-import** (a write throws, not the device). Expect the session to be `.interrupted`, an empty incoming/, and no row. Pinned in Task 3.3 (`driveWriteFailureInterrupts`).
3. **Two items with the same name in one batch and month, with different bytes.** Expect `IMG_1.HEIC` and `IMG_1-1.HEIC`, deterministic across reruns. Pinned in Task 3.3 (`sameNameSameBatch`).
4. **Manifest truncated mid-line by a crash.** Rebuild skips only that line. Pinned in Task 5.4 (`rebuildSkipsCorruptLine`).
5. **A device reconnected as a "different" ICDevice instance between plan and delete.** Deletion must re-fetch the catalog and match by `device_file_key`, never by stale handles. Pinned in Task 4.2 (`deleteUsesFreshCatalog`).

---

## Milestone 1: Scaffolding + Verify It Runs

### Task 1.1: Package, modules, test harness, app bundle

**Files:**
- Create: `Package.swift`, `Sources/PulldownCore/PulldownCore.swift`, `Sources/PulldownDevice/PulldownDevice.swift`, `Sources/PulldownApp/PulldownApp.swift`, `Tests/PulldownCoreTests/SmokeTests.swift`, `scripts/bundle.sh`, `Resources/Info.plist`, `README.md`

**Interfaces:**
- Produces: targets `PulldownCore` (library), `PulldownDevice` (library, depends on Core), `Pulldown` (executable, path `Sources/PulldownApp`, depends on Core + Device), `PulldownCoreTests`. `PulldownCore.version: String = "0.1.0"`.

- [x] **Step 1:** Write `SmokeTests.swift`: `@Test func versionIsSet() { #expect(PulldownCore.version == "0.1.0") }`
- [x] **Step 2:** `swift test`. Expected: FAIL (no module / no symbol).
- [x] **Step 3:** Write `Package.swift` per Global Constraints, the stub modules, and a SwiftUI `@main struct PulldownApp: App` with one `WindowGroup` showing `Text("Pulldown")` at a minimum size of 900x600.
- [x] **Step 4:** `swift test`. Expected: `✔ Test run with 1 test … passed`.
- [x] **Step 5:** Write `scripts/bundle.sh`: `swift build -c release`, assemble `build/Pulldown.app/Contents/{MacOS/Pulldown,Info.plist}`, `codesign --force --sign - build/Pulldown.app`. Info.plist has `CFBundleIdentifier=com.pulldown.app`, `CFBundleName=Pulldown`, `CFBundleExecutable=Pulldown`, `LSMinimumSystemVersion=14.0`, `NSPrincipalClass=NSApplication`.
- [x] **Step 6:** Verify: `scripts/bundle.sh && open build/Pulldown.app`. A window titled Pulldown appears (take a screenshot with `screencapture -l` or report by hand), then quit it.
- [x] **Step 7:** Write `.specship/artifacts/build-status.json` `{"tests":"pass","build":"pass"}`. Commit `[specship] M1.1 feat: scaffold builds and opens window` (include `scripts/` hooks already present).

### Task 1.2: SQLite wrapper

**Files:** Create `Sources/PulldownCore/Storage/SQLiteDB.swift`. Test `Tests/PulldownCoreTests/SQLiteDBTests.swift`

**Interfaces:**
- Produces: `enum SQLValue: Sendable, Equatable { case null, int(Int64), double(Double), text(String), blob(Data) }`; `typealias Row = [String: SQLValue]`; `final class SQLiteDB: @unchecked Sendable` (serial `DispatchQueue`-guarded) with `init(path: String) throws`, `func execute(_ sql: String, _ params: [SQLValue] = []) throws`, `func query(_ sql: String, _ params: [SQLValue] = []) throws -> [Row]`, `func transaction<T>(_ body: () throws -> T) throws -> T`, `var lastInsertRowID: Int64`; `struct SQLiteError: Error { let code: Int32; let message: String }`. It opens with WAL and `foreign_keys=ON`.

- [x] **Step 1:** Tests: `roundTripsAllTypes`, `transactionRollsBackOnThrow` (insert, then throw → count 0), `walModeEnabled` (`PRAGMA journal_mode` == "wal"), `fts5Available`.
- [x] **Step 2:** `swift test --filter SQLiteDBTests` → FAIL.
- [x] **Step 3:** Implement with `sqlite3_prepare_v2` and bind/step/finalize. Use `SQLITE_TRANSIENT` for text and blob.
- [x] **Step 4:** → PASS. **Step 5:** Commit.

## Milestone 2: Library, Index, Manifest

### Task 2.1: Hashing, filenames, media inspection

**Files:** Create `Core/Files/Hashing.swift`, `Core/Files/FileNamer.swift`, `Core/Media/MediaInspector.swift`, `Tests/PulldownCoreTests/Fixtures/Fixtures.swift` (generates a tiny JPEG with EXIF date via `CGImageDestination` and a 1-second MOV via `AVAssetWriter` at test time). Tests `FileNamerTests.swift`, `MediaInspectorTests.swift`, `HashingTests.swift`

**Interfaces:**
- `func sha256(of url: URL) throws -> String` (lowercase hex, streamed in 1 MiB chunks).
- `enum FileNamer { static func sanitize(_ name: String) -> String; static func folder(for date: Date, calendar: Calendar) -> String /* "2024/2024-03" */; static func resolveDestination(fileName: String, folder: URL, sha256: String, hashOf: (URL) throws -> String) throws -> Destination }`; `enum Destination: Equatable { case new(URL), existingIdentical(URL) }`. Probe `name`, `name-1`, … The first non-existent path → `.new`. An existing path with an equal sha → `.existingIdentical`.
- `sanitize` maps `/`, `:` and control characters to `_`, strips leading dots, NFC-normalizes, keeps the extension, caps at 200 UTF-8 bytes, and turns empty into `"unnamed"`.
- `protocol MediaInspecting: Sendable { func inspect(_ url: URL) async throws -> MediaInfo }`; `struct MediaInfo: Sendable, Equatable { var kind: MediaKind; var captureDate: Date?; var width: Int?; var height: Int?; var durationSeconds: Double?; var cameraMake: String?; var cameraModel: String?; var latitude: Double?; var longitude: Double? }`; `enum MediaKind: String, Sendable, Codable { case photo, video, livePhotoStill = "live_photo_still", livePhotoVideo = "live_photo_video", other }`; `struct MediaInspector: MediaInspecting` (ImageIO `CGImageSourceCopyPropertiesAtIndex` for images; `AVURLAsset` with `try await asset.load(.duration, .tracks)` for movies). Throws `MediaError.undecodable`.

- [x] **Step 1 (Task 2.1):** Tests: `sanitizeRejectsTraversal` (`"../x"` → `"_.._x"` contains no `/`, and the resolved URL's standardized path has the originals prefix), `sanitizeTruncatesLongNames`, `sanitizeEmpty`, `folderForDate`, TC-001-8 collision chain, `existingIdenticalDetected` (TC-001-15 at unit level), `inspectsJPEGDate`, `inspectsMovieDuration`, `rejectsRandomBytes`, `sha256KnownVector` ("abc" → `ba7816bf…15ad`).
- [x] **Step 2–5 (Task 2.1):** FAIL → implement → PASS → commit.

### Task 2.2: IndexStore schema and item/device/session CRUD

**Files:** Create `Core/Index/IndexStore.swift`, `Core/Index/Records.swift`. Test `IndexStoreTests.swift`

**Interfaces:**
- `struct ItemRecord: Sendable, Equatable { var id: Int64?; var relativePath: String; var originalFilename: String; var sizeBytes: Int64; var sha256: String; var mediaKind: MediaKind; var uti: String; var captureDate: Date; var width: Int?; var height: Int?; var durationSeconds: Double?; var cameraMake: String?; var cameraModel: String?; var latitude: Double?; var longitude: Double?; var livePairKey: String?; var sourceDeviceID: String?; var sourceDeviceName: String?; var deviceFileKey: String?; var importSessionID: String?; var importedAt: Date; var verifiedAt: Date; var deletedFromDeviceAt: Date? }`
- `struct DeviceRecord: Sendable, Equatable { var id: String; var name: String; var firstSeen: Date }`
- `struct SessionRecord: Sendable, Equatable { var id: String; var deviceID: String; var startedAt: Date; var finishedAt: Date?; var status: SessionStatus; var copied: Int; var deduplicated: Int; var skippedExisting: Int; var skippedICloud: Int; var failed: Int; var bytes: Int64; var convertedByDevice: Bool }`; `enum SessionStatus: String, Sendable, Codable { case running, completed, cancelled, interrupted }`
- `final class IndexStore: @unchecked Sendable { init(url: URL) throws; func upsertDevice(_ d: DeviceRecord) throws; func insertSession(_ s: SessionRecord) throws; func updateSession(_ s: SessionRecord) throws; func insertItem(_ r: ItemRecord) throws -> Int64; func knownDeviceFileKeys(deviceID: String) throws -> Set<String>; func items(deviceFileKeys: Set<String>) throws -> [ItemRecord]; func firstItem(sha256: String) throws -> ItemRecord?; func markDeleted(itemIDs: [Int64], at: Date) throws; func session(id: String) throws -> SessionRecord?; func sessions() throws -> [SessionRecord]; func devices() throws -> [DeviceRecord]; func itemCount() throws -> Int; func transaction<T>(_ body: () throws -> T) throws -> T; func resetAll() throws }`
- Schema: `items` with a UNIQUE `(device_file_key)` where not null, an index on sha256 (not unique: dedup rows share a file), and `items_fts` FTS5 (`filename, camera, device, datetext`) kept in sync by triggers. `datetext` = `"yyyy-MM-dd MMMM yyyy EEEE"` in en_US_POSIX plus the current locale.

- [x] **Step 1 (Task 2.2):** Tests: `insertAndFetchByKey`, `knownKeysPerDevice`, `dedupRowsShareSha`, `markDeletedSetsTimestamp`, `ftsTriggerIndexesFilename`, `sessionRoundTrip`.
- [x] **Step 2–5 (Task 2.2):** FAIL → implement → PASS → commit.

### Task 2.3: Manifest (AC10 manifest part, AC23 manifest part)

**Files:** Create `Core/Index/Manifest.swift`. Test `ManifestTests.swift`

**Interfaces:**
- `enum ManifestEntry: Codable, Sendable, Equatable { case session(SessionRecord), imported(ItemRecord), deleted(deviceFileKey: String, sha256: String, at: Date) }` encoded as one JSON object per line with a `"type"` discriminator and ISO-8601 dates.
- `final class Manifest: @unchecked Sendable { init(url: URL) throws; func append(_ e: ManifestEntry) throws /* write + fsync */; static func read(url: URL) throws -> (entries: [ManifestEntry], skippedLines: Int) }`

- [x] **Step 1 (Task 2.3):** Tests: `appendReadRoundTrip`, `appendIsDurable` (reopen and read), `readSkipsTruncatedLastLine` (EC-001-11).
- [x] **Step 2–5 (Task 2.3):** FAIL → implement → PASS → commit.

### Task 2.4: Library create/open + location store (AC1, AC2, AC3, AC14)

**Files:** Create `Sources/PulldownCore/Library/Library.swift`, `Library/LibraryLocationStore.swift`. Test `LibraryTests.swift`

**Interfaces:**
- Consumes: `SQLiteDB`, `IndexStore` (2.2), `Manifest` (2.3).
- Produces: `final class Library: @unchecked Sendable { static let folderName = "Pulldown Library"; static func create(inParent: URL) throws -> Library; static func open(at root: URL) throws -> Library; let root: URL; let id: UUID; var originalsURL: URL; var incomingURL: URL; var thumbsURL: URL; var manifestURL: URL; var indexURL: URL; let index: IndexStore; let manifest: Manifest }`. `open` throws `LibraryError.notALibrary` when library.json is missing, and empties `incoming/`. `create` on a parent that already contains `Pulldown Library` opens it instead.
- `struct LibraryLocationStore { init(defaults: UserDefaults); func save(_ url: URL) throws; func resolve() -> LocationResolution }`; `enum LocationResolution: Equatable { case none, available(URL), unavailable(volumeName: String, path: String) }`. Bookmark uses `.withSecurityScope`, refreshes when stale, and stores the last-known volume name (`URLResourceValues.volumeName`) alongside it.

- [x] **Step 1 (Task 2.4):** Tests TC-001-1, TC-001-1b, TC-001-2 (resolution `.unavailable(volumeName:)` for a deleted dir), TC-001-3, TC-001-14, EC-001-8 (stale bookmark refreshed; simulate with a moved dir).
- [x] **Step 2 (Task 2.4):** → FAIL. **Step 3:** Implement. **Step 4:** → PASS. **Step 5:** Commit `[specship] milestone 2 complete: library, index, manifest`.

## Milestone 3: Import Planner + Executor (Fake device)

### Task 3.1: PhotoSource protocol + FakePhotoSource

**Files:** Create `Core/Device/PhotoSource.swift`, `Tests/PulldownCoreTests/Support/FakePhotoSource.swift`. Test `FakePhotoSourceTests.swift`

**Interfaces:**
- `struct CatalogItem: Sendable, Hashable { let handle: String; let fileName: String; let catalogSize: Int64; let creationDate: Date; let uti: String; let livePairKey: String? }`
- `protocol PhotoSource: Sendable { var deviceID: String { get }; var deviceName: String { get }; func catalog() async throws -> [CatalogItem]; func download(_ item: CatalogItem, into directory: URL) async throws -> URL; func delete(_ items: [CatalogItem]) async throws -> [String: DeleteOutcome] /* keyed by handle */ }`
- `enum DeleteOutcome: Sendable, Equatable { case deleted, failed(String) }`; `enum SourceError: Error, Equatable { case notOnDevice, disconnected, other(String) }`
- `func deviceFileKey(deviceID: String, item: CatalogItem) -> String` (format in Global Constraints).
- `FakePhotoSource` (test support, `actor`): `init(deviceID:name:items:[FakeItem])`; `struct FakeItem { var catalog: CatalogItem; var bytes: Data; var behavior: FakeBehavior }`; `enum FakeBehavior { case ok, fail, zeroBytes, converted(ext: String, bytes: Data), disconnectMidWrite }`; `var disconnectAfterDownloads: Int?`; `var deleteFailures: Set<String>`; `private(set) var deletedHandles: [String]`; `func setConnected(_:)`.

- [x] **Step 1–5 (Task 3.1):** Tests `fakeBehaviorsWork` (one per behavior), then FAIL → implement → PASS → commit.

### Task 3.2: ImportPlanner (AC4, AC5, AC6, AC16)

**Files:** Create `Core/Import/ImportPlanner.swift`. Test `ImportPlannerTests.swift`

**Interfaces:**
- `enum ImportScope: Sendable, Equatable { case everything, oldest(Int) }`
- `enum SpaceCheck: Sendable, Equatable { case ok, insufficient(shortBy: Int64) }`
- `struct ImportPlan: Sendable { let deviceID: String; let deviceName: String; let newItems: [CatalogItem]; let selected: [CatalogItem]; let alreadyInLibrary: Int; let selectedBytes: Int64; let destinationPath: String; let freeBytes: Int64; let spaceCheck: SpaceCheck }`
- `enum PlanError: Error, Equatable { case invalidCount }`
- `struct ImportPlanner { static let spaceMargin: Int64 = 1_000_000_000; func plan(catalog: [CatalogItem], deviceID: String, deviceName: String, scope: ImportScope, knownKeys: Set<String>, freeBytes: Int64, libraryPath: String) throws -> ImportPlan }`
- Algorithm: new = catalog minus knownKeys. Sort by (creationDate, fileName). For `.oldest(n)`, take items in order, and when you take an item with a livePairKey, also take every new item sharing that key. Stop once count ≥ n. `n < 1` throws `.invalidCount`. `shortBy = selectedBytes + margin − freeBytes` when positive.

- [x] **Step 1 (Task 3.2):** Tests TC-001-4 (planner part), TC-001-5a, TC-001-5b, TC-001-6, TC-001-16, EC-001-5, EC-001-5b.
- [x] **Step 2–5 (Task 3.2):** FAIL → implement → PASS → commit.

### Task 3.3: ImportExecutor (AC7–AC15, AC17, AC18)

**Files:** Create `Core/Import/ImportExecutor.swift`, `Core/Import/ImportModels.swift`, `Core/Files/VolumeSpace.swift`. Test `ImportExecutorTests.swift`

**Interfaces:**
- Consumes: `Library`, `IndexStore`, `Manifest`, `FileNamer`, `sha256(of:)`, `MediaInspecting`, `PhotoSource`, `ImportPlan`.
- `protocol VolumeSpace: Sendable { func availableBytes(at url: URL) throws -> Int64 }` and `struct SystemVolumeSpace: VolumeSpace` (`volumeAvailableCapacityForImportantUsage`).
- `struct ImportProgress: Sendable, Equatable { var completedItems: Int; var totalItems: Int; var completedBytes: Int64; var totalBytes: Int64; var bytesPerSecond: Double; var estimatedSecondsRemaining: Double? }`
- `struct ImportSessionResult: Sendable { let session: SessionRecord; let notOnDevice: [CatalogItem]; let failed: [(item: CatalogItem, reason: String)]; var copied: Int { session.copied } }`
- `actor ImportExecutor { init(library: Library, source: any PhotoSource, inspector: any MediaInspecting = MediaInspector(), now: @escaping @Sendable () -> Date = Date.init); func run(_ plan: ImportPlan, progress: @escaping @Sendable (ImportProgress) -> Void) async -> ImportSessionResult; func cancel() }`
- Per-item algorithm: the commit order from Global Constraints. Capture date = `MediaInfo.captureDate ?? item.creationDate`. Folder via `FileNamer.folder`. If `firstItem(sha256:)` exists, don't write a file: insert a row pointing to that relative path and bump `deduplicated`. `.existingIdentical` → reuse. `SourceError.notOnDevice` or zero bytes → notOnDevice. `SourceError.disconnected`, or a write/rename error from the drive → stop with `.interrupted`. An undecodable file → failed. A downloaded extension different from the catalog's → `convertedByDevice = true` and the downloaded extension is kept. Media kind: still/video with a livePairKey → `livePhotoStill`/`livePhotoVideo`. Cancel is checked between items. Every exit path deletes the incoming file and writes the final session (DB + manifest). The session starts with a `.running` row and a manifest line.

- [x] **Step 1 (Task 3.3):** Tests TC-001-7, 8 (end-to-end), 9, 10, 10b, 11, 12a, 12b, 13, 15, 17, 18, EC-001-3, EC-001-4, EC-001-7, EC-001-12 `sameNameSameBatch`, `driveWriteFailureInterrupts` (inject a `Library` whose originals dir is made read-only mid-run).
- [x] **Step 2 (Task 3.3):** → FAIL. **Step 3:** Implement. **Step 4:** → PASS (whole suite).
- [x] **Step 5 (Task 3.3):** Commit `[specship] milestone 3 complete: planner + executor`.

## Milestone 4: Free Up Space + Real Device Adapter

### Task 4.1: Deletion planner, confirmation, executor (AC19–AC23)

**Files:** Create `Core/Deletion/Deletion.swift`. Test `DeletionTests.swift`

**Interfaces:**
- `struct EligibleItem: Sendable { let catalogItem: CatalogItem; let record: ItemRecord }`; `struct EligibleSet: Sendable { let items: [EligibleItem]; let totalBytes: Int64 /* sum of catalogSize */ }`
- `struct DeletionPlanner { func eligible(catalog: [CatalogItem], deviceID: String, index: IndexStore) throws -> EligibleSet }`: catalog items whose key has a row with `deletedFromDeviceAt == nil`. A Live pair is included only if both halves have rows.
- `struct DeletionConfirmation: Sendable { let count: Int; let bytes: Int64; var title: String /* "Free Up Space" */; var message: String /* exact copy in Global Constraints */; func confirm(_ set: EligibleSet) -> ConfirmedDeletion }`; `struct ConfirmedDeletion: Sendable { let set: EligibleSet; fileprivate init(set: EligibleSet) }` declared in the same file, so only `confirm` can create it (EC-001-2).
- `struct DeletionResult: Sendable { var deleted: [EligibleItem]; var mismatched: [EligibleItem]; var missing: [EligibleItem]; var failed: [(EligibleItem, String)] }`
- `struct DeletionExecutor { func run(_ c: ConfirmedDeletion, source: any PhotoSource, library: Library, now: @Sendable () -> Date) async -> DeletionResult }`: re-fetch the catalog and keep only items still present, matching by key. Re-hash each library file: a missing file → missing, a sha mismatch → mismatched. Drop whole Live pairs when either half fails. Call `source.delete`, then `markDeleted` plus a manifest `.deleted` line for each one deleted.

- [x] **Step 1 (Task 4.1):** Tests TC-001-19, 20, 21, 22, 23, EC-001-1, EC-001-6.
- [x] **Step 2–5 (Task 4.1):** FAIL → implement → PASS → commit.

### Task 4.2: ImageCaptureCore adapter + device monitor (AC31)

**Files:** Create `Sources/PulldownDevice/ICCPhotoSource.swift`, `Sources/PulldownDevice/DeviceMonitor.swift`, `Tests/PulldownDeviceTests/DeviceMappingTests.swift` (+ a test target with the plugin flag)

**Interfaces:**
- `enum DeviceState: Sendable, Equatable { case noDevice, needsUnlockAndTrust(name: String), loadingCatalog(name: String), ready(deviceID: String, name: String), accessDenied(name: String) }`
- `@MainActor final class DeviceMonitor { init(); var states: AsyncStream<DeviceState>; private(set) var source: (any PhotoSource)?; func start(); func refreshCatalogSource() async throws -> any PhotoSource }`. It wraps `ICDeviceBrowser` (mask `.camera | .local`). On add, it opens a session and calls `requestContentsAuthorization` then `requestControlAuthorization`. `ICCameraDevice.isAccessRestrictedAppleDevice == true` → `.needsUnlockAndTrust`. It waits for `deviceDidBecomeReady(withCompleteContentCatalog:)`.
- `final class ICCPhotoSource: PhotoSource, @unchecked Sendable`: `deviceID` = `ICDevice.persistentIDString ?? serialNumberString ?? name`. `catalog()` maps `ICCameraFile` → `CatalogItem` (handle = file's `ptpObjectHandle`/`fileSystemPath` or an ObjectIdentifier string stable within a session; livePairKey = `groupUUID` if non-empty, else nil). `download` uses `requestDownloadFile(_:options:[.downloadsDirectoryURL: dir, .saveAsFilename: name, .overwrite: true])` bridged to async. An `ICError` that indicates not-available/0 bytes → `.notOnDevice`, device removal → `.disconnected`. `delete` uses `requestDeleteFiles` with per-file results.
- A pure mapping function, `static func mapError(_ nsError: NSError, deviceRemoved: Bool) -> SourceError`, unit tested.
- Live pairing verification: `livePairingFromNames(_ items: [CatalogItem]) -> [CatalogItem]` fallback (same base name, HEIC/JPG + MOV, creation within 2 s) used when `groupUUID` is unavailable. Unit tested.

- [x] **Step 1 (Task 4.2):** Tests: `mapErrorDisconnected`, `mapErrorNotOnDevice`, `livePairFallback`, `deleteUsesFreshCatalog` (DeletionExecutor with a Fake whose handles changed but keys are equal → deletes by the new handles).
- [x] **Step 2–4 (Task 4.2):** FAIL → implement → PASS.
- [x] **Step 5: Device spike (needs the user). (Task 4.2):** Add a hidden `--probe` launch flag to the app that logs the device state, catalog count and the first 5 items to stdout. Run `build/Pulldown.app/Contents/MacOS/Pulldown --probe` with the iPhone connected. If authorization fails silently, add the usage-description keys that the log or console names to `Resources/Info.plist`, and record the findings in `design.md` under "Left to the builder". The output must show a catalog count > 0.
- [x] **Step 6 (Task 4.2):** Commit `[specship] milestone 4 complete: deletion + device adapter`.

## Milestone 5: Browser Data, Thumbnails, Rebuild

### Task 5.1: Browser queries + sidebar counts (AC24, AC26, AC29)

**Files:** Create `Core/Browser/BrowserQuery.swift`. Test `BrowserQueryTests.swift`

**Interfaces:**
- `enum BrowserFilter: Hashable, Sendable { case all, photos, videos, livePhotos, year(Int), month(year: Int, month: Int), device(String), session(String) }`
- `struct LibraryItem: Identifiable, Sendable, Hashable { let id: Int64; let record: ItemRecord; let pairedVideo: ItemRecord?; let fileURL: URL }`: one per file. A Live pair is collapsed to the still. Dedup rows sharing a relative path are collapsed to the first.
- `struct DaySection: Identifiable, Sendable { let id: Date /* start of day */; let title: String /* "Fri, 14 Nov 2025" */; let items: [LibraryItem] }`
- `struct SidebarCounts: Sendable, Equatable { var all, photos, videos, livePhotos: Int; var years: [Int: Int]; var months: [YearMonth: Int]; var devices: [(id: String, name: String, count: Int)]; var sessions: [(id: String, label: String, count: Int)] }` (make `Equatable` via named structs, not tuples)
- `struct BrowserQuery { let library: Library; func sections(filter: BrowserFilter, search: String?) throws -> [DaySection]; func counts() throws -> SidebarCounts; func detail(for item: LibraryItem) throws -> ItemDetail }`; `struct ItemDetail: Sendable { let dateText, sizeText, dimensionsText: String; let camera: String?; let deviceName: String?; let sessionLabel: String?; let fileURL: URL; let videoURL: URL? }`
- Search: FTS5 `MATCH` with each token quoted, plus a `*` prefix on the last token. Empty → no filter.

- [x] **Step 1 (Task 5.1):** Tests TC-001-24, 26, 27 (50k rows inserted in one transaction, `ContinuousClock` < 300 ms per query), 28, 29.
- [x] **Step 2–5 (Task 5.1):** FAIL → implement → PASS → commit.

### Task 5.2: ThumbnailStore (AC25)

**Files:** Create `Core/Browser/ThumbnailStore.swift`. Test `ThumbnailStoreTests.swift`

**Interfaces:**
- `protocol ThumbnailGenerating: Sendable { func generate(from: URL, to: URL, maxPixel: Int) throws }`; `struct SystemThumbnailGenerator` (`CGImageSourceCreateThumbnailAtIndex` with `kCGImageSourceCreateThumbnailFromImageIfAbsent`; `AVAssetImageGenerator` for video); writes JPEG at quality 0.8 and a max of 480 px.
- `actor ThumbnailStore { init(library: Library, generator: any ThumbnailGenerating = SystemThumbnailGenerator()); func thumbnail(for item: LibraryItem) async throws -> URL; func cachedURL(for item: LibraryItem) -> URL? /* nonisolated, file-exists check only */ }`. The path is `thumbs/<sha.prefix(2)>/<sha>.jpg`. Concurrent requests for the same sha coalesce.

- [x] **Step 1 (Task 5.2):** Tests TC-001-25, `coalescesConcurrentRequests`, `videoThumbnail`.
- [x] **Step 2–5 (Task 5.2):** FAIL → implement → PASS → commit.

### Task 5.3: Launch-time cost (FM10)

**Files:** Modify `Library.swift` (open path). Test `LibraryOpenCostTests.swift`

- [x] **Step 1 (Task 5.3):** Test EC-001-10: a `Library.open` with an injected hashing spy over 1,000 rows → 0 calls. Open time < 200 ms.
- [x] **Step 2–5 (Task 5.3):** FAIL (if open does any scan) → fix → PASS → commit.

### Task 5.4: IndexRebuilder (AC30)

**Files:** Create `Core/Index/IndexRebuilder.swift`. Test `IndexRebuilderTests.swift`

**Interfaces:**
- `struct RebuildReport: Sendable, Equatable { var restoredFromManifest: Int; var addedFromDisk: Int; var skippedManifestLines: Int; var missingFiles: Int }`
- `struct IndexRebuilder { func rebuild(_ library: Library, inspector: any MediaInspecting) async throws -> RebuildReport }`: `index.resetAll()`. Replay manifest entries in order (session → upsert, imported → insert if the file exists, else count as missing; deleted → markDeleted by key). Then walk `Originals/`. Any file whose relative path isn't indexed gets hashed and inspected, and inserted with nil device fields.

- [x] **Step 1 (Task 5.4):** Tests TC-001-30 (the whole flow, using executor + Fake), `rebuildSkipsCorruptLine`.
- [x] **Step 2–5 (Task 5.4):** FAIL → implement → PASS → commit `[specship] milestone 5 complete: browser data, thumbnails, rebuild`.

## Milestone 6: SwiftUI App

### Task 6.1: AppModel (state machine, no views)

**Files:** Create library target `PulldownAppCore` (`Sources/PulldownAppCore/AppModel.swift`, depends on Core + Device; the `Pulldown` executable depends on it). Test `Tests/PulldownAppCoreTests/AppModelTests.swift` (with the plugin flag). Views stay in `Sources/PulldownApp`.

**Interfaces:**
- `enum LibraryState: Equatable { case notChosen, unavailable(volumeName: String), ready }`
- `enum ImportUIState { case idle, planning, planned(ImportPlan), running(ImportProgress), finished(ImportSessionResult), failed(String) }`
- `@MainActor @Observable final class AppModel { init(locationStore: LibraryLocationStore, deviceStates: AsyncStream<DeviceState>, sourceProvider: @escaping () async throws -> any PhotoSource, volumeSpace: any VolumeSpace); var libraryState: LibraryState; var deviceState: DeviceState; var importState: ImportUIState; var scope: ImportScope; var filter: BrowserFilter; var searchText: String; var sections: [DaySection]; var counts: SidebarCounts?; var eligible: EligibleSet?; var canImport: Bool; var bannerText: String?; func load(); func chooseLibrary(_ parent: URL) throws; func preparePlan() async; func startImport() async; func cancelImport() async; func confirmation() -> DeletionConfirmation?; func freeUpSpace(_ c: ConfirmedDeletion) async -> DeletionResult; func rebuildIndex() async throws -> RebuildReport; func refreshBrowser() }`
- `canImport` is true only for `.ready` library + `.ready` device + not running. An interrupted result sets `bannerText` to the exact interrupted copy. When `notOnDevice` > 0, the summary includes the iCloud copy. `convertedByDevice` → the converted tip (shown once, remembered in UserDefaults key `shownConvertedTip`). After a finished import or a device ready event, `eligible` is recomputed. Search changes are debounced by 150 ms.

- [x] **Step 1 (Task 6.1):** Tests TC-001-2 (AppModel part), TC-001-29, TC-001-31, `interruptedBannerCopy`, `iCloudSummaryCopy`, `canImportMatrix`, `eligibleRefreshesAfterImport`.
- [x] **Step 2–5 (Task 6.1):** FAIL → implement → PASS → commit.

### Task 6.2: Window, sidebar, toolbar, empty states (AC1, AC2, AC26, AC31, AC33)

**Files:** Create `Sources/PulldownApp/Views/RootView.swift`, `SidebarView.swift`, `ToolbarItems.swift`, `EmptyStates.swift`

- `NavigationSplitView` sidebar (ideal 220, min 180) with sections Library (All, Photos, Videos, Live Photos), Years → Months (disclosure), Devices, Imports, each with a `.badge(count)`. Toolbar: a device chip (SF Symbol `iphone` + state text, orange for needs-trust), Import (Cmd+I, disabled unless `canImport`), Free Up Space (`trash`, shown when `eligible.count > 0`), `.searchable` (Cmd+F). Empty states use `ContentUnavailableView`: no library → "Choose Library Folder…" button (`NSOpenPanel`, directories only, create folders allowed); unavailable → the exact not-mounted copy; empty library → "Connect your iPhone and press Import"; no search results → `ContentUnavailableView.search`. Menu: File > Choose Library…, Library > Rebuild Index… (with a confirmation alert).
- [x] **Step 1 (Task 6.2):** Verification: `swift build`, then `scripts/bundle.sh && open build/Pulldown.app`. Walk through MC-3 (without a device: no library, choose a temp folder, empty library) and capture screenshots to `.specship/artifacts/traces/`.
- [x] **Step 2 (Task 6.2):** Commit.

### Task 6.3: Grid + detail + Quick Look + keyboard (AC24, AC25, AC28, AC32)

**Files:** Create `Views/GridView.swift`, `Views/ThumbnailCell.swift`, `Views/DetailView.swift`, `Views/QuickLook.swift`

- A `ScrollView` + `LazyVGrid(.adaptive(minimum: cellSize), spacing: 2)` with `Section` headers pinned (`pinnedViews: [.sectionHeaders]`), headers `"\(title) · \(count) items"` in `.headline`. Cell sizes are 100/160/240 (Cmd+= / Cmd+-, stored in `@AppStorage("cellSize")`). Cells load thumbnails with `.task` from `ThumbnailStore`, show a placeholder (`photo` symbol on `.quaternary`) until then, and carry badges: video duration (monospaced) and a `livephoto` symbol. Accessibility label: `"<Photo|Video|Live Photo>, <date>"`.
- Selection with arrow keys (`.focusable()` + `onKeyPress`). Return opens `DetailView` (an image via `NSImage(contentsOf:)` scaled to fit, `VideoPlayer` for video, the paired video for Live Photos on a "Play Live" button, and metadata from `ItemDetail`). Esc closes it. Space toggles a `QLPreviewPanel` for the selection. Cmd+Shift+R → `NSWorkspace.shared.activateFileViewerSelecting`.
- [x] **Step 1 (Task 6.3):** Verification: build and bundle. With a library seeded by a debug launch flag `--seed-demo <n>` (a hidden flag that imports n generated fixture photos through `FakePhotoSource`-equivalent code in `PulldownAppCore`), check MC-5 (minus the device), MC-6 and MC-7, scroll 2,000 items smoothly, and capture screenshots.
- [x] **Step 2 (Task 6.3):** Commit.

### Task 6.4: Import sheet, progress, summary, Free Up Space dialog (AC4–AC6, AC12, AC13, AC16–AC20)

**Files:** Create `Views/ImportSheet.swift`, `Views/ImportProgressView.swift`, `Views/ImportSummaryView.swift`, `Views/FreeUpSpaceBanner.swift`

- Import sheet: the line `"<new> new · <already> already in library"`, the destination path, free space, a `Picker` (Everything / Oldest) plus a `Stepper`/`TextField` for N (min 1, default 500), the estimated size for the choice, an insufficient-space error in red that disables Start, and Start/Cancel buttons. Progress: `ProgressView(value:)`, `"<i> of <n> · <bytes> of <total> · <speed>/s · about <eta> left"`, and Stop. Summary: copied / already / iCloud-only / failed (with a disclosure list), plus the converted tip if set. Banner above the grid: the exact eligible copy + "Free Up Space…". The dialog is `.confirmationDialog` with the exact title/message and a destructive "Delete from iPhone" button. Only that button calls `confirm`. The result sheet lists mismatched/missing/failed.
- [x] **Step 1 (Task 6.4):** Verification: build and bundle. Use `--seed-demo` plus a hidden `--fake-device <n>` flag (AppModel wired to an in-app fake source) to walk through the import → stop → resume → free-up flow, and capture screenshots for each sheet.
- [x] **Step 2 (Task 6.4):** Commit `[specship] milestone 6 complete: app UI`.

## Milestone 7: Real-Device Acceptance + Hardening

### Task 7.1: Manual checks with the user's iPhone

- [~] **Step 1 (Task 7.1):** Run MC-1, MC-2 and MC-4 from `artifacts/manual-checks.md` with the user. Record the results in `.specship/artifacts/traces/manual-results.md`.
- [~] **Step 2 (Task 7.1):** Any failure → a regression test first (where it can be reproduced with the Fake), then a fix. Commit each fix separately.

### Task 7.2: Static checks + README

- [x] **Step 1 (Task 7.2):** Add `Tests/PulldownCoreTests/StaticChecksTests.swift` with `noHardcodedColorsInApp` (scans `Sources/PulldownApp` for `Color(red:`, `#colorLiteral` and `NSColor(red:`, expecting none: EC-001-15).
- [x] **Step 2 (Task 7.2):** README: what it does, `scripts/bundle.sh`, first run (choose a library, trust the phone, macOS permission), the Keep Originals tip, the iCloud deletion warning, and how to rebuild the index.
- [~] **Step 3 (Task 7.2):** Full `swift test` → all pass. Update `build-status.json`. Commit `[specship] milestone 7 complete: acceptance + hardening`.

## Milestone 8: Validation Recovery (from code/security/alignment verdicts, 2026-12-02)

Each task: write a failing regression test first (RED commit `[specship] M8.N test: ...`), then the minimal fix (GREEN commit `[specship] M8.N fix: ...`). Verdicts: `.specship/artifacts/verdicts/{code,security,alignment}.json`.

### Task 8.1: Deletion safety (FM1, FM2)

- [x] **Step 1–5 (Task 8.1):** (a) `--auto-flow freeup` / `freeup-result` refuse to run unless `--fake-device` is set (print an error, no confirm). (b) Any `device_file_key` that occurs more than once in a fresh catalog is never eligible and never deleted. (c) If one half of a Live pair is missing from the fresh catalog, the other half is not deleted and is reported as skipped. Tests for (b) and (c) in DeletionTests; (a) via a pure `LaunchOptions` check testable in PulldownAppCore, or a unit-tested guard function.

### Task 8.2: Import correctness (AC4, AC9, AC14, AC17, duplicate keys)

- [x] **Step 1–5 (Task 8.2):** (a) Persist iCloud-only skips in a new `skipped_items(device_id, device_file_key, reason, last_seen)` table. The planner excludes them from new and from Oldest N, reports them as `notOnDevice` K, and the import sheet shows "N new · M already in library · K not on this iPhone". Everything runs retry them last, and they don't count toward progress totals until attempted. (b) A sha dedup reuses the existing row only if its file exists on disk, otherwise it writes the file. (c) A duplicate device_file_key within one catalog never interrupts the session and leaves no orphan file: import each twin as its own file, with a disambiguated key, and keep it ineligible for deletion per 8.1. (d) Empty `incoming/` at the start of each import. (e) Sanitize the download filename and verify the downloaded file sits inside its temp dir (SEC-2).

### Task 8.3: Library data hardening (SEC-3, rebuild atomicity)

- [x] **Step 1–5 (Task 8.3):** (a) A single validator `LibraryPath.validate(relativePath:)` requires an `Originals/` prefix, no `..`, and a resolved path inside the root. sha256 must be 64 lowercase hex characters. Apply it in IndexRebuilder (skip and count invalid entries), BrowserQuery fileURL (drop invalid rows), Deletion re-verify (invalid → mismatched), and ThumbnailStore paths. (b) IndexRebuilder reads the manifest and walks the disk BEFORE touching the index, then resets and inserts in one transaction, so a failure leaves the old index intact. (c) Add a unit test for the SQLiteDB nested-transaction join (inner throw rolls back all).

### Task 8.4: Re-validate

- [x] **Step 1 (Task 8.4):** Full `swift test` and `scripts/bundle.sh`; update build-status.json; re-run the code and alignment validators (fresh, independent) and record new verdicts.

### Task 8.5: Round-2 polish (non-blocking findings)

- [x] **Step 1–5 (Task 8.5):** (a) Twin safety (SEC-10 / code #1): a device_file_key shared by 2+ catalog items is "known" only when every twin has its own row (base key + `#handle` keys); otherwise the missing twins stay new. DeletionPlanner/Executor must never match a twin to another twin's row (match suffixed keys by handle; base-key row only for the first-imported handle). (b) Validate the dedup path with LibraryPath (SEC-8). (c) Space check excludes notOnDevice retries; plan shows their size separately. (d) Gate `--seed-demo` on `--fake-device`. (e) Pluralize "1 item" vs "N items" in day headers and banners. (f) README: K count and Everything retry behaviour.

## Milestone 9: Live Photo sidecars (from real-iPhone probe, 2026-12-03)

Findings: `.specship/artifacts/traces/m7-probe-live.txt`. Live Photo videos are `ICCameraFile.sidecarFiles` (MOV) on the still, never top-level; 99 stills also have an `.AAE` edit sidecar. groupUUID is shared between originals and `IMG_E*` edits, so it is NOT a pair key. Approved by user 2026-12-03.

### Task 9.1: Sidecars in the catalog, import, deletion and UI

- [x] **Step 1–5 (Task 9.1):** (a) `CatalogItem` gains `sidecars: [SidecarItem]` (`handle`, `fileName`, `catalogSize`, `kind: .liveVideo | .adjustment`); `PhotoSource.downloadSidecar(_:of:into:)`. ICCPhotoSource maps `sidecarFiles` (MOV → liveVideo, AAE → adjustment) and downloads each sidecar via its own `requestDownload`; livePairKey comes from the still→sidecar link (not groupUUID); remove the name-based pairing fallback. (b) Planner: selectedBytes, space check and progress include sidecar sizes. (c) Executor: an item is imported only when the still AND every sidecar download+verify succeed (MOV via AVFoundation; AAE non-empty); files go in the same month folder sharing the still's final base name (`IMG_1234.HEIC` / `.MOV` / `.AAE`), collisions resolved for the whole group together; rows: still = livePhotoStill, video = livePhotoVideo, same livePairKey; AAE recorded as mediaKind `.other` with the pair key and hidden from the browser. Any sidecar failure → whole item failed, no rows, no files left. (d) Deletion: an item with sidecars is eligible only if all its rows exist and re-hash OK; delete the still (which removes its sidecars on the phone) once; totals include sidecar sizes. (e) FakePhotoSource / DemoPhotoSource support sidecars. (f) Copy: empty-state and README say "a folder on your Mac or an external drive". Tests: sidecar import, sidecar failure rolls back group, collision keeps group names aligned, deletion requires all parts, sizes include sidecars, AAE hidden in browser, mapping from a fake ICCameraFile-like struct.

### Task 9.2: Re-validate

- [-] **Step 1 (Task 9.2):** Full `swift test`, `scripts/bundle.sh`, read-only `--probe` on the real iPhone shows sidecar totals; fresh code review of the 9.1 diff.
