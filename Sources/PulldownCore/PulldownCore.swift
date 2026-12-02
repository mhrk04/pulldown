/// Core logic for Pulldown: library layout, index, manifest, planner, executor.
public enum PulldownCore {
    public static let version = "0.1.0"
}

/// "1 item" or "N items".
public func itemCountText(_ n: Int) -> String {
    n == 1 ? "1 item" : "\(n) items"
}
