import Foundation
import PulldownAppCore
import PulldownCore
import Testing

@MainActor
@Suite struct SeedDemoTests {
    @Test func seedImportsThenIsIdempotent() async throws {
        let h = Harness(source: TestPhotoSource(items: []))
        try h.chooseFreshLibrary()

        let first = await h.model.seedDemo(count: 6)
        #expect(first?.copied == 6)
        #expect(itemCount(h.model.sections) == 6)

        let again = await h.model.seedDemo(count: 6)
        #expect(again == nil)  // nothing new, and no empty session recorded
        #expect(itemCount(h.model.sections) == 6)
        #expect(h.model.counts?.sessions.count == 1)
    }

    @Test func seedNeedsReadyLibrary() async {
        let h = Harness(source: TestPhotoSource(items: []))
        #expect(await h.model.seedDemo(count: 3) == nil)
    }

    @Test func thumbnailsAndDetailFollowLibrary() async throws {
        let h = Harness(source: TestPhotoSource(items: []))
        #expect(h.model.thumbnails == nil)
        try h.chooseFreshLibrary()
        await h.model.seedDemo(count: 1)
        let item = try #require(h.model.sections.first?.items.first)
        let store = try #require(h.model.thumbnails)
        #expect(store.cachedURL(for: item) == nil)
        let url = try await store.thumbnail(for: item)
        #expect(store.cachedURL(for: item) == url)
        #expect(h.model.detail(for: item)?.camera == "Pulldown Demo iPhone")
    }
}

@Suite struct GridNavigatorTests {
    // Two sections at 3 columns:  [1 2 3 / 4 5]  and  [6 7 8 / 9]
    let grid: [[Int64]] = [[1, 2, 3, 4, 5], [6, 7, 8, 9]]

    @Test func columnsFromWidth() {
        #expect(GridNavigator.columns(width: 484, cellSize: 160) == 3)
        #expect(GridNavigator.columns(width: 100, cellSize: 160) == 1)
        #expect(GridNavigator.columns(width: 0, cellSize: 160) == 1)
    }

    @Test func leftRightCrossSections() {
        #expect(GridNavigator.move(.right, from: 5, in: grid, columns: 3) == 6)
        #expect(GridNavigator.move(.left, from: 6, in: grid, columns: 3) == 5)
        #expect(GridNavigator.move(.left, from: 1, in: grid, columns: 3) == 1)
        #expect(GridNavigator.move(.right, from: 9, in: grid, columns: 3) == 9)
    }

    @Test func upDownKeepColumnAcrossSections() {
        #expect(GridNavigator.move(.down, from: 2, in: grid, columns: 3) == 5)
        #expect(GridNavigator.move(.down, from: 3, in: grid, columns: 3) == 5)  // short last row
        #expect(GridNavigator.move(.down, from: 5, in: grid, columns: 3) == 7)  // next section, col 1
        #expect(GridNavigator.move(.up, from: 7, in: grid, columns: 3) == 5)
        #expect(GridNavigator.move(.up, from: 8, in: grid, columns: 3) == 5)    // col 2 clamps
        #expect(GridNavigator.move(.up, from: 9, in: grid, columns: 3) == 6)
        #expect(GridNavigator.move(.up, from: 2, in: grid, columns: 3) == 2)
        #expect(GridNavigator.move(.down, from: 9, in: grid, columns: 3) == 9)
    }

    @Test func noSelectionSelectsFirst() {
        #expect(GridNavigator.move(.down, from: nil, in: grid, columns: 3) == 1)
        #expect(GridNavigator.move(.down, from: 42, in: grid, columns: 3) == 1)
        #expect(GridNavigator.move(.down, from: nil, in: [[], []], columns: 3) == nil)
    }
}
