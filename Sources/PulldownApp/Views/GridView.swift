import SwiftUI
import PulldownAppCore
import PulldownCore
// SwiftUI also exports a `LibraryItem` (Xcode library previews); this one wins.
import struct PulldownCore.LibraryItem

/// The library grid: day sections with pinned headers, keyboard selection, Quick Look and detail.
struct GridView: View {
    let model: AppModel
    @Bindable var ui: UIState
    @FocusState private var focused: Bool

    private static var loggedReady = false

    var body: some View {
        GeometryReader { geometry in
            let columns = GridNavigator.columns(width: geometry.size.width, cellSize: ui.cellSize)
            ScrollViewReader { proxy in
                ScrollView {
                    grid
                }
                .focusable()
                .focused($focused)
                .focusEffectDisabled()
                .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .return, .space]) { press in
                    handle(press.key, columns: columns)
                }
                .onChange(of: ui.selectedID) { _, id in
                    guard let id else { return }
                    proxy.scrollTo(id)
                    if let item = ui.selectedItem(in: model) {
                        QuickLookController.shared.show(item.fileURL)
                    }
                }
            }
        }
        .onAppear {
            focused = true
            logReady()
        }
        .sheet(item: $ui.detail) { state in
            DetailView(state: state) { ui.detail = nil }
        }
    }

    private var grid: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: ui.cellSize), spacing: 2)],
            spacing: 2,
            pinnedViews: [.sectionHeaders]
        ) {
            ForEach(model.sections) { section in
                Section {
                    ForEach(section.items) { item in
                        cell(item).id(item.id)
                    }
                } header: {
                    Text("\(section.title) · \(itemCountText(section.items.count))")
                        .font(.headline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.bar)
                }
            }
        }
    }

    private func cell(_ item: LibraryItem) -> some View {
        ThumbnailCell(
            item: item,
            box: ui.thumbnailImages.box(for: item.id),
            store: model.thumbnails,
            cache: ui.thumbnailImages,
            isSelected: ui.selectedID == item.id,
            isHovered: ui.hoveredID == item.id
        )
        .onTapGesture(count: 2) { ui.openDetail(item, model: model) }
        .onTapGesture {
            ui.selectedID = item.id
            focused = true
        }
        .onHover { inside in
            if inside {
                ui.hoveredID = item.id
            } else if ui.hoveredID == item.id {
                ui.hoveredID = nil
            }
        }
    }

    private func handle(_ key: KeyEquivalent, columns: Int) -> KeyPress.Result {
        let move: GridMove
        switch key {
        case .leftArrow: move = .left
        case .rightArrow: move = .right
        case .upArrow: move = .up
        case .downArrow: move = .down
        case .return:
            guard let item = ui.selectedItem(in: model) else { return .ignored }
            ui.openDetail(item, model: model)
            return .handled
        case .space:
            guard let item = ui.selectedItem(in: model) else { return .ignored }
            QuickLookController.shared.toggle(item.fileURL)
            return .handled
        default:
            return .ignored
        }
        ui.selectedID = GridNavigator.move(move, from: ui.selectedID, in: model.sections, columns: columns)
        return .handled
    }

    private func logReady() {
        guard !Self.loggedReady else { return }
        Self.loggedReady = true
        let total = model.sections.reduce(0) { $0 + $1.items.count }
        verifyLog("grid ready in \(millisSinceLaunch()) ms (\(total) items, \(model.sections.count) days)")
    }
}
