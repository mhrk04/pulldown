import Foundation
import Testing

/// Walks up from this source file until a directory containing `Package.swift` is found.
private func repoRoot(from filePath: String = #filePath) -> URL? {
    var dir = URL(fileURLWithPath: filePath).deletingLastPathComponent()
    let fm = FileManager.default
    while dir.path != "/" {
        if fm.fileExists(atPath: dir.appendingPathComponent("Package.swift").path) {
            return dir
        }
        dir = dir.deletingLastPathComponent()
    }
    return nil
}

/// EC-001-15: the app UI must use system semantic colours only.
@Test func noHardcodedColorsInApp() throws {
    let root = try #require(repoRoot(), "Could not locate Package.swift above \(#filePath)")
    let appDir = root.appendingPathComponent("Sources/PulldownApp")

    let enumerator = try #require(
        FileManager.default.enumerator(at: appDir, includingPropertiesForKeys: nil),
        "Could not enumerate \(appDir.path)"
    )
    var swiftFiles: [URL] = []
    for case let url as URL in enumerator where url.pathExtension == "swift" {
        swiftFiles.append(url)
    }

    #expect(swiftFiles.count >= 5, "Expected at least 5 .swift files in \(appDir.path), found \(swiftFiles.count)")

    let forbidden = [
        "Color(red:",
        "#colorLiteral",
        "NSColor(red:",
        "NSColor(calibratedRed:",
        "NSColor(srgbRed:",
        "Color(hex",
    ]

    var hits: [String] = []
    for file in swiftFiles.sorted(by: { $0.path < $1.path }) {
        let text = try String(contentsOf: file, encoding: .utf8)
        let relative = file.path.replacingOccurrences(of: root.path + "/", with: "")
        for (index, line) in text.components(separatedBy: .newlines).enumerated() {
            for pattern in forbidden where line.contains(pattern) {
                hits.append("\(relative):\(index + 1): \(pattern)")
            }
        }
    }

    #expect(hits.isEmpty, "Hard-coded colours found:\n\(hits.joined(separator: "\n"))")
}
