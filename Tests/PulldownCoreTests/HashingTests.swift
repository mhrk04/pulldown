import CryptoKit
import Foundation
import Testing
@testable import PulldownCore

@Suite struct HashingTests {
    @Test func sha256KnownVector() throws {
        let url = try tempDir().appendingPathComponent("abc.txt")
        try Data("abc".utf8).write(to: url)
        #expect(try sha256(of: url) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    /// Larger than the 1 MiB chunk size, so streaming across chunk boundaries is exercised.
    @Test func sha256LargeFile() throws {
        let url = try tempDir().appendingPathComponent("big.bin")
        var data = Data(capacity: 3 * 1024 * 1024)
        let pattern: [UInt8] = Array(0...250)
        while data.count < 3 * 1024 * 1024 { data.append(contentsOf: pattern) }
        data = data.prefix(3 * 1024 * 1024)
        try data.write(to: url)

        let expected = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #expect(try sha256(of: url) == expected)
    }
}
