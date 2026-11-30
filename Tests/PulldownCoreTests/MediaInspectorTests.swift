import Foundation
import Testing
@testable import PulldownCore

@Suite struct MediaInspectorTests {
    @Test func inspectsJPEGDate() async throws {
        let url = try tempDir().appendingPathComponent("IMG_1.JPG")
        try makeJPEG(at: url, dateTimeOriginal: "2024:03:05 10:20:30", width: 64, height: 48)

        let info = try await MediaInspector().inspect(url)

        // EXIF dates carry no zone; the inspector interprets them in the local time zone.
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone.current
        fmt.dateFormat = "yyyy:MM:dd HH:mm:ss"
        let expected = try #require(fmt.date(from: "2024:03:05 10:20:30"))

        #expect(info.kind == .photo)
        #expect(info.captureDate == expected)
        #expect(info.width == 64)
        #expect(info.height == 48)
        #expect(info.cameraModel == "iPhone 15")
    }

    @Test func inspectsMovieDuration() async throws {
        let url = try tempDir().appendingPathComponent("IMG_2.MOV")
        try await makeMovie(at: url, seconds: 1)

        let info = try await MediaInspector().inspect(url)

        #expect(info.kind == .video)
        let duration = try #require(info.durationSeconds)
        #expect(abs(duration - 1.0) <= 0.2)
    }

    @Test func rejectsRandomBytes() async throws {
        let url = try tempDir().appendingPathComponent("x.HEIC")
        var rng = SystemRandomNumberGenerator()
        let bytes = (0..<4096).map { _ in UInt8.random(in: 0...255, using: &rng) }
        try Data(bytes).write(to: url)

        await #expect(throws: MediaError.undecodable) {
            _ = try await MediaInspector().inspect(url)
        }
    }

    @Test func rejectsEmptyFile() async throws {
        let url = try tempDir().appendingPathComponent("empty.JPG")
        try Data().write(to: url)

        await #expect(throws: MediaError.undecodable) {
            _ = try await MediaInspector().inspect(url)
        }
    }
}
