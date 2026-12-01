import Foundation
import PulldownCore

/// Arrow-key movement over a grid of day sections. Every section starts on a new row,
/// so up/down keep the column and cross section boundaries row by row.
public enum GridMove: Sendable {
    case left, right, up, down
}

public enum GridNavigator {
    /// Columns that fit in `width` for an adaptive grid of `cellSize` with `spacing` between cells.
    public static func columns(width: CGFloat, cellSize: CGFloat, spacing: CGFloat = 2) -> Int {
        guard width > 0, cellSize > 0 else { return 1 }
        return max(1, Int((width + spacing) / (cellSize + spacing)))
    }

    /// The item id after `move`, starting from `selected`. With no (or an unknown) selection,
    /// any move selects the first item. Returns `selected` when the move hits an edge.
    public static func move(
        _ move: GridMove, from selected: Int64?, in sections: [DaySection], columns: Int
    ) -> Int64? {
        self.move(move, from: selected, in: sections.map { $0.items.map(\.id) }, columns: columns)
    }

    /// Same as above over plain id rows, one array per section.
    public static func move(
        _ move: GridMove, from selected: Int64?, in sections: [[Int64]], columns: Int
    ) -> Int64? {
        let lengths = sections.map(\.count)
        guard let first = sections.first(where: { !$0.isEmpty })?.first else { return nil }
        guard let selected, let pos = position(of: selected, in: sections) else { return first }
        let cols = max(1, columns)
        var (s, i) = pos

        switch move {
        case .left:
            if i > 0 {
                i -= 1
            } else if let prev = previousNonEmpty(before: s, lengths) {
                s = prev
                i = lengths[prev] - 1
            }
        case .right:
            if i + 1 < lengths[s] {
                i += 1
            } else if let next = nextNonEmpty(after: s, lengths) {
                s = next
                i = 0
            }
        case .down:
            let col = i % cols
            let lastRowStart = ((lengths[s] - 1) / cols) * cols
            if i < lastRowStart {
                i = min(i + cols, lengths[s] - 1)
            } else if let next = nextNonEmpty(after: s, lengths) {
                s = next
                i = min(col, lengths[next] - 1)
            }
        case .up:
            let col = i % cols
            if i >= cols {
                i -= cols
            } else if let prev = previousNonEmpty(before: s, lengths) {
                s = prev
                let lastRowStart = ((lengths[prev] - 1) / cols) * cols
                i = min(lastRowStart + col, lengths[prev] - 1)
            }
        }
        return sections[s][i]
    }

    private static func position(of id: Int64, in sections: [[Int64]]) -> (Int, Int)? {
        for (s, section) in sections.enumerated() {
            if let i = section.firstIndex(of: id) { return (s, i) }
        }
        return nil
    }

    private static func nextNonEmpty(after s: Int, _ lengths: [Int]) -> Int? {
        lengths.indices.first { $0 > s && lengths[$0] > 0 }
    }

    private static func previousNonEmpty(before s: Int, _ lengths: [Int]) -> Int? {
        lengths.indices.last { $0 < s && lengths[$0] > 0 }
    }
}
