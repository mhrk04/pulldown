import Testing
@testable import PulldownCore

@Test func versionIsSet() { #expect(PulldownCore.version == "0.1.0") }
