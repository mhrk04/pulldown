import AppKit
import Foundation
import PulldownCore
import PulldownDevice

/// Hidden read-only device probe, run with `--probe`. Prints only counts, extensions,
/// sizes, dates and booleans. Never deletes or modifies anything on the device.
@MainActor
enum Probe {
    static let tempRoot = URL(fileURLWithPath: "/tmp/pulldown-probe", isDirectory: true)
    static let readyTimeout: TimeInterval = 60

    /// Runs the probe on the main run loop and exits the process with its result.
    static func runAndExit() -> Never {
        NSApplication.shared.setActivationPolicy(.accessory)
        Task { @MainActor in
            let code = await run()
            exit(code)
        }
        while true { _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.25)) }
    }

    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    private static let day: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static func log(_ s: String) {
        print("[\(clock.string(from: Date()))] \(s)")
        fflush(stdout)
    }

    static func ext(_ name: String) -> String { (name as NSString).pathExtension.lowercased() }

    /// First 4 characters of the base name plus the extension.
    static func short(_ name: String) -> String {
        let base = (name as NSString).deletingPathExtension
        return String(base.prefix(4)) + "….\(ext(name))"
    }

    static func describe(_ state: DeviceState) -> String {
        switch state {
        case .noDevice: return "noDevice"
        case .needsUnlockAndTrust: return "needsUnlockAndTrust"
        case .loadingCatalog: return "loadingCatalog"
        case .ready(let id, _): return "ready(deviceID non-empty: \(!id.isEmpty))"
        case .accessDenied: return "accessDenied"
        }
    }

    static func describe(_ error: any Error) -> String {
        if let e = error as? SourceError { return "SourceError.\(e)" }
        let ns = error as NSError
        return "\(ns.domain)/\(ns.code)"
    }

    static func run() async -> Int32 {
        log("probe start (read-only)")

        let monitor = DeviceMonitor()
        monitor.start()
        let deadline = Task { @MainActor in
            try? await Task.sleep(for: .seconds(readyTimeout))
            if !Task.isCancelled {
                log("TIMEOUT: device not ready after \(Int(readyTimeout)) s; last state \(describe(monitor.state))")
                exit(1)
            }
        }
        var reminded = false
        for await state in monitor.states {
            log("state: \(describe(state))")
            if case .needsUnlockAndTrust = state, !reminded {
                reminded = true
                log("REMINDER: unlock the iPhone and tap Trust on it")
            }
            if case .ready = state { break }
        }
        deadline.cancel()

        guard let source = monitor.source else { log("ERROR: ready but no source"); return 1 }
        do {
            let t0 = Date()
            let items = try await source.catalog()
            log(String(format: "catalog count: %d (%.2f s)", items.count, Date().timeIntervalSince(t0)))
            report(items)
            try await downloadOne(items, from: source)
            monitor.stop()
            log("probe done: catalog count > 0 = \(!items.isEmpty)")
            return items.isEmpty ? 1 : 0
        } catch {
            log("ERROR: \(describe(error))")
            try? FileManager.default.removeItem(at: tempRoot)
            return 1
        }
    }

    static func report(_ items: [CatalogItem]) {
        var byExt: [String: Int] = [:]
        for item in items {
            let e = ext(item.fileName)
            let bucket: String
            switch e {
            case "heic": bucket = "HEIC"
            case "jpg", "jpeg": bucket = "JPG"
            case "png": bucket = "PNG"
            case "mov": bucket = "MOV"
            case "mp4": bucket = "MP4"
            default: bucket = "other"
            }
            byExt[bucket, default: 0] += 1
        }
        let order = ["HEIC", "JPG", "PNG", "MOV", "MP4", "other"]
        log("by extension: " + order.map { "\($0)=\(byExt[$0] ?? 0)" }.joined(separator: " "))
        let otherExts = Set(items.map { ext($0.fileName) })
            .subtracting(["heic", "jpg", "jpeg", "png", "mov", "mp4"])
        if !otherExts.isEmpty { log("other extensions: \(otherExts.sorted().joined(separator: ","))") }

        let total = items.reduce(Int64(0)) { $0 + $1.catalogSize }
        log(String(format: "total catalogSize: %.2f GB (%lld bytes)", Double(total) / 1e9, total))
        log("zero-size items: \(items.filter { $0.catalogSize == 0 }.count)")

        let realDates = items.map(\.creationDate).filter { $0 != .distantPast }
        log("items without a date: \(items.count - realDates.count)")
        if let lo = realDates.min(), let hi = realDates.max() {
            log("oldest: \(day.string(from: lo))  newest: \(day.string(from: hi))")
        }

        let keyed = items.compactMap(\.livePairKey)
        let fromName = keyed.filter { $0.hasPrefix("name:") }.count
        log("livePairKey non-nil: \(keyed.count) (groupUUID: \(keyed.count - fromName), name fallback: \(fromName))")
        log("distinct pair keys: \(Set(keyed).count)")

        let numeric = items.filter { UInt64($0.handle) != nil }.count
        let oid = items.filter { $0.handle.hasPrefix("oid:") }.count
        log("handles: numeric(ptpObjectHandle)=\(numeric) oid=\(oid) unique=\(Set(items.map(\.handle)).count)")
        log("UTIs: " + Set(items.map(\.uti)).sorted().joined(separator: ","))

        for (i, item) in items.prefix(5).enumerated() {
            log("item[\(i)]: ext=\(ext(item.fileName)) name=\(short(item.fileName)) size=\(item.catalogSize) date=\(item.creationDate == .distantPast ? "none" : day.string(from: item.creationDate)) pairKey=\(item.livePairKey != nil)")
        }
    }

    static func downloadOne(_ items: [CatalogItem], from source: any PhotoSource) async throws {
        let stills: Set<String> = ["jpg", "jpeg", "heic"]
        guard let pick = items
            .filter({ stills.contains(ext($0.fileName)) && $0.catalogSize > 0 })
            .min(by: { $0.catalogSize < $1.catalogSize })
        else { log("download: no JPG/HEIC with size > 0; skipped"); return }

        let fm = FileManager.default
        try? fm.removeItem(at: tempRoot)
        let dir = tempRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer {
            try? fm.removeItem(at: tempRoot)
            log("temp dir removed: \(!fm.fileExists(atPath: tempRoot.path))")
        }

        log("download: picked ext=\(ext(pick.fileName)) name=\(short(pick.fileName)) catalogSize=\(pick.catalogSize)")
        let t0 = Date()
        let url = try await source.download(pick, into: dir)
        let elapsed = Date().timeIntervalSince(t0)
        let exists = fm.fileExists(atPath: url.path)
        let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? -1
        let written = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        log("download: returned ext=\(ext(url.lastPathComponent)) sameNameAsCatalog=\(url.lastPathComponent == pick.fileName) exists=\(exists)")
        log("download: size=\(size) catalogSize=\(pick.catalogSize) equal=\(size == pick.catalogSize)")
        log("download: files in dir=\(written.count) exts=\(written.map(ext).sorted().joined(separator: ","))")
        log(String(format: "download: elapsed %.2f s", elapsed))
    }
}
