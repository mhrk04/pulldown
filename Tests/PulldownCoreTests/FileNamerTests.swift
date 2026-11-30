import Foundation
import Testing
@testable import PulldownCore

@Suite struct FileNamerTests {
    @Test func sanitizeRejectsTraversal() throws {
        let result = FileNamer.sanitize("../x")
        #expect(!result.contains("/"))
        #expect(!result.hasPrefix("."))

        let originals = try tempDir().appendingPathComponent("Originals", isDirectory: true)
        let resolved = originals.appendingPathComponent(result).standardizedFileURL.path
        #expect(resolved.hasPrefix(originals.standardizedFileURL.path + "/"))

        let other = FileNamer.sanitize("a/b:c")
        #expect(!other.contains("/"))
        #expect(!other.contains(":"))
    }

    @Test func sanitizeTruncatesLongNames() {
        let stem = String(repeating: "a", count: 295)
        let name = stem + ".HEIC"
        #expect(name.utf8.count == 300)
        let result = FileNamer.sanitize(name)
        #expect(result.utf8.count <= 200)
        #expect(result.hasSuffix(".HEIC"))
    }

    @Test func sanitizeEmpty() {
        #expect(FileNamer.sanitize("") == "unnamed")
    }

    @Test func sanitizeNormalizesNFC() {
        let decomposed = "Cafe\u{0301}.HEIC"   // e + combining acute
        let precomposed = "Caf\u{00E9}.HEIC"
        let result = FileNamer.sanitize(decomposed)
        #expect(Array(result.unicodeScalars) == Array(precomposed.unicodeScalars))
    }

    @Test func folderForDate() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try #require(TimeZone(identifier: "UTC"))
        let date = try #require(cal.date(from: DateComponents(year: 2024, month: 3, day: 5, hour: 12)))
        #expect(FileNamer.folder(for: date, calendar: cal) == "2024/2024-03")
    }

    /// TC-001-8: a different file already at the name gets `-1`, then `-2`.
    @Test func collisionChain() throws {
        let folder = try tempDir()
        try Data("existing".utf8).write(to: folder.appendingPathComponent("IMG_1.HEIC"))

        let first = try FileNamer.resolveDestination(
            fileName: "IMG_1.HEIC", folder: folder, sha256: "newsha", hashOf: sha256(of:)
        )
        #expect(first == .new(folder.appendingPathComponent("IMG_1-1.HEIC")))

        try Data("existing two".utf8).write(to: folder.appendingPathComponent("IMG_1-1.HEIC"))
        let second = try FileNamer.resolveDestination(
            fileName: "IMG_1.HEIC", folder: folder, sha256: "newsha", hashOf: sha256(of:)
        )
        #expect(second == .new(folder.appendingPathComponent("IMG_1-2.HEIC")))
    }

    /// TC-001-15 (unit level): identical bytes already at the destination are reused.
    @Test func existingIdenticalDetected() throws {
        let folder = try tempDir()
        let existing = folder.appendingPathComponent("IMG_1.HEIC")
        try Data("same bytes".utf8).write(to: existing)
        let sha = try sha256(of: existing)

        let dest = try FileNamer.resolveDestination(
            fileName: "IMG_1.HEIC", folder: folder, sha256: sha, hashOf: sha256(of:)
        )
        #expect(dest == .existingIdentical(existing))
    }

    @Test func noFolderYieldsBaseName() throws {
        let folder = try tempDir()
        let dest = try FileNamer.resolveDestination(
            fileName: "IMG_1.HEIC", folder: folder, sha256: "anysha", hashOf: sha256(of:)
        )
        #expect(dest == .new(folder.appendingPathComponent("IMG_1.HEIC")))
    }
}
