import Foundation
import Testing
@testable import PulldownCore

// Task 8.3 (SEC-3): stored relative paths and hashes are validated before use.
@Suite struct LibraryPathTests {
    private let root = URL(fileURLWithPath: "/Users/pulldown-test/lib", isDirectory: true)

    @Test func validPathResolvesUnderRoot() throws {
        let url = try #require(LibraryPath.url(for: "Originals/2024/2024-03/IMG_1.JPG", in: root))
        #expect(url.path == "/Users/pulldown-test/lib/Originals/2024/2024-03/IMG_1.JPG")
    }

    @Test(arguments: [
        "Originals/../../etc/hosts",
        "Originals/2024/../../.pulldown/index.sqlite",
        "Originals/./IMG.JPG",
        "Originals//IMG.JPG",
        "Originals/",
        "Originals",
        "/etc/hosts",
        "../outside.jpg",
        "Thumbs/IMG.JPG",
        ".pulldown/manifest.jsonl",
        "Originals/IMG\u{0}.JPG",
        "",
    ])
    func invalidPathRejected(_ path: String) {
        #expect(LibraryPath.url(for: path, in: root) == nil)
    }

    @Test func validSHA256() {
        #expect(LibraryPath.isValidSHA256(String(repeating: "0123456789abcdef", count: 4)))
    }

    @Test(arguments: [
        "",
        String(repeating: "a", count: 63),
        String(repeating: "a", count: 65),
        String(repeating: "A", count: 64),
        String(repeating: "g", count: 64),
        "../" + String(repeating: "a", count: 61),
        "ab/" + String(repeating: "a", count: 61),
    ])
    func invalidSHA256Rejected(_ sha: String) {
        #expect(!LibraryPath.isValidSHA256(sha))
    }
}
