---
inclusion: always
---
# Tech

- SwiftPM only, no Xcode. Swift 6 language mode (strict concurrency), macOS 14+.
- No third-party dependencies. SQLite through system `sqlite3` (FTS5). ImageCaptureCore for the device.
- Tests use Swift Testing (`import Testing`), not XCTest. Run `swift test`.
- UI uses system semantic colors and SF Symbols only. No hex or `Color(red:)` in `Sources/PulldownApp`.
- All logic lives in `PulldownCore` and is tested against `FakePhotoSource`. `PulldownDevice` is a thin ImageCaptureCore adapter behind the `PhotoSource` protocol.
- Per-item commit order on import: incoming file, fsync, read-back SHA-256, verify, atomic rename into `Originals/`, one DB transaction, manifest append with fsync.
