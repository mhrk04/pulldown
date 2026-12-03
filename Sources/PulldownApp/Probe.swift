import AppKit
import Foundation
import ImageCaptureCore
import PulldownCore
import PulldownDevice

/// Hidden read-only device probe, run with `--probe`. Prints only counts, extensions,
/// sizes, dates and booleans. Never deletes or modifies anything on the device.
@MainActor
enum Probe {
    static let tempRoot = URL(fileURLWithPath: "/tmp/pulldown-probe", isDirectory: true)
    static let readyTimeout: TimeInterval = 60

    /// Runs the probe on the main run loop and exits the process with its result.
    static func runAndExit(live: Bool = false) -> Never {
        NSApplication.shared.setActivationPolicy(.accessory)
        Task { @MainActor in
            let code = live ? await LiveProbe.run() : await run()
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
        await waitForReady(monitor)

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

    /// Starts the monitor and returns once it reports `.ready`; exits the process on timeout.
    static func waitForReady(_ monitor: DeviceMonitor) async {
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

        let sidecars = items.flatMap(\.sidecars)
        var byKind: [SidecarKind: Int] = [:]
        for s in sidecars { byKind[s.kind, default: 0] += 1 }
        let sidecarBytes = sidecars.reduce(Int64(0)) { $0 + $1.catalogSize }
        log("items with sidecars: \(items.filter { !$0.sidecars.isEmpty }.count); sidecars: \(sidecars.count) (liveVideo=\(byKind[.liveVideo] ?? 0) adjustment=\(byKind[.adjustment] ?? 0) other=\(byKind[.other] ?? 0))")
        log(String(format: "sidecar bytes: %.2f GB; total incl. sidecars: %.2f GB",
                   Double(sidecarBytes) / 1e9, Double(total + sidecarBytes) / 1e9))

        let numeric = items.filter { UInt64($0.handle) != nil }.count
        let oid = items.filter { $0.handle.hasPrefix("oid:") }.count
        log("handles: numeric(ptpObjectHandle)=\(numeric) oid=\(oid) unique=\(Set(items.map(\.handle)).count)")
        log("UTIs: " + Set(items.map(\.uti)).sorted().joined(separator: ","))

        for (i, item) in items.prefix(5).enumerated() {
            log("item[\(i)]: ext=\(ext(item.fileName)) name=\(short(item.fileName)) size=\(item.catalogSize) date=\(item.creationDate == .distantPast ? "none" : day.string(from: item.creationDate)) sidecars=\(item.sidecars.count)")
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

/// Hidden read-only Live Photo probe, run with `--probe-live`. Looks at `sidecarFiles`,
/// `groupUUID` and related identifiers on the raw `ICCameraFile`s, and test-downloads one still
/// with its sidecar into `/tmp/pulldown-probe`. Never deletes anything on the device; prints only
/// counts, extensions, sizes and the first 4 characters of names.
@MainActor
enum LiveProbe {
    static let watchdogSeconds: Double = 110

    private static func log(_ s: String) { Probe.log(s) }
    private static func ext(_ name: String?) -> String { Probe.ext(name ?? "") }

    private static func histogram(_ values: [String]) -> String {
        var counts: [String: Int] = [:]
        for v in values { counts[v, default: 0] += 1 }
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }.joined(separator: " ")
    }

    private static func nonEmpty(_ s: String?) -> Bool { !(s?.isEmpty ?? true) }

    static func run() async -> Int32 {
        log("live probe start (read-only)")
        let watchdog = Task { @MainActor in
            try? await Task.sleep(for: .seconds(watchdogSeconds))
            if !Task.isCancelled {
                log("TIMEOUT: live probe exceeded \(Int(watchdogSeconds)) s")
                try? FileManager.default.removeItem(at: Probe.tempRoot)
                exit(1)
            }
        }
        defer { watchdog.cancel() }

        let monitor = DeviceMonitor()
        await Probe.waitForReady(monitor)
        // DeviceMonitor keeps the ICCameraDevice private; read it by reflection (probe only).
        guard let device = Mirror(reflecting: monitor).children
            .first(where: { $0.label == "device" })?.value as? ICCameraDevice
        else { log("ERROR: could not reach the ICCameraDevice"); return 1 }

        let files = (device.mediaFiles ?? []).compactMap { $0 as? ICCameraFile }
        log("mediaFiles: \(device.mediaFiles?.count ?? 0), as ICCameraFile: \(files.count)")
        log("top-level extensions: " + histogram(files.map { ext($0.name) }))

        sidecars(files)
        identifiers(files)
        groups(files)
        await downloads(files)

        monitor.stop()
        log("live probe done")
        return 0
    }

    // 1-3: sidecar files
    static func sidecars(_ files: [ICCameraFile]) {
        let stills: Set<String> = ["heic", "jpg", "jpeg"]
        let withSidecars = files.filter { !($0.sidecarFiles ?? []).isEmpty }
        let all = withSidecars.flatMap { $0.sidecarFiles ?? [] }
        log("files with non-empty sidecarFiles: \(withSidecars.count) (sidecars total: \(all.count))")
        log("parent extensions with sidecars: " + histogram(withSidecars.map { ext($0.name) }))
        log("sidecar extensions: " + histogram(all.map { ext($0.name) }))
        log("sidecars per parent: " + histogram(withSidecars.map { "\(($0.sidecarFiles ?? []).count)" }))

        let movSidecar: (ICCameraFile) -> Bool = { f in
            (f.sidecarFiles ?? []).contains { ext($0.name) == "mov" }
        }
        let groupedStills = files.filter { stills.contains(ext($0.name)) && nonEmpty($0.groupUUID) }
        let withMov = groupedStills.filter(movSidecar)
        log("stills with groupUUID: \(groupedStills.count); with MOV sidecar: \(withMov.count); without: \(groupedStills.count - withMov.count)")
        let ungroupedWithMov = files.filter { stills.contains(ext($0.name)) && !nonEmpty($0.groupUUID) && movSidecar($0) }.count
        log("stills without groupUUID but with MOV sidecar: \(ungroupedWithMov)")

        // Sidecar types and attributes
        let sideFiles = all.compactMap { $0 as? ICCameraFile }
        log("sidecars that are ICCameraFile: \(sideFiles.count)/\(all.count); classes: " + histogram(all.map { String(describing: type(of: $0)) }))
        log("sidecar fileSize>0: \(sideFiles.filter { $0.fileSize > 0 }.count); fileCreationDate: \(sideFiles.filter { $0.fileCreationDate != nil }.count); creationDate: \(all.filter { $0.creationDate != nil }.count)")
        log("sidecar ptpObjectHandle!=0: \(all.filter { $0.ptpObjectHandle != 0 }.count); groupUUID set: \(sideFiles.filter { nonEmpty($0.groupUUID) }.count)")
        let sameGroup = withSidecars.reduce(0) { n, parent in
            n + (parent.sidecarFiles ?? []).compactMap { $0 as? ICCameraFile }
                .filter { nonEmpty($0.groupUUID) && $0.groupUUID == parent.groupUUID }.count
        }
        log("sidecars whose groupUUID equals the parent's: \(sameGroup)")
        let sameBase = withSidecars.reduce(0) { n, parent in
            let base = ((parent.name ?? "") as NSString).deletingPathExtension
            return n + (parent.sidecarFiles ?? []).filter { (($0.name ?? "") as NSString).deletingPathExtension == base }.count
        }
        log("sidecars with the parent's base name: \(sameBase)/\(all.count)")
        let movSizes = sideFiles.filter { ext($0.name) == "mov" }.map(\.fileSize)
        if let lo = movSizes.min(), let hi = movSizes.max() {
            let total = movSizes.reduce(Int64(0)) { $0 + Int64($1) }
            log(String(format: "MOV sidecar sizes: min %lld max %lld total %.2f GB", Int64(lo), Int64(hi), Double(total) / 1e9))
        }

        // 2: double counting with top-level mediaFiles
        let topIDs = Set(files.map(ObjectIdentifier.init))
        let topKeys = Set(files.map { "\($0.name ?? "")|\($0.fileSize)" })
        let topHandles = Set(files.map(\.ptpObjectHandle).filter { $0 != 0 })
        log("sidecars also top-level: same object \(all.filter { topIDs.contains(ObjectIdentifier($0)) }.count), same name+size \(sideFiles.filter { topKeys.contains("\($0.name ?? "")|\($0.fileSize)") }.count), same ptpObjectHandle \(all.filter { $0.ptpObjectHandle != 0 && topHandles.contains($0.ptpObjectHandle) }.count)")
        let topMovs = files.filter { ext($0.name) == "mov" }
        let sideMovNames = Set(sideFiles.filter { ext($0.name) == "mov" }.map { $0.name ?? "" })
        log("top-level MOVs: \(topMovs.count); with a name matching a MOV sidecar: \(topMovs.filter { sideMovNames.contains($0.name ?? "") }.count)")
        let base: (ICCameraFile) -> String = { (($0.name ?? "") as NSString).deletingPathExtension.lowercased() }
        let topMovBases = Set(topMovs.map(base))
        log("top-level stills sharing a base name with a top-level MOV: \(files.filter { stills.contains(ext($0.name)) && topMovBases.contains(base($0)) }.count)")
        log("top-level MOVs with groupUUID: \(topMovs.filter { nonEmpty($0.groupUUID) }.count); highFramerate: \(topMovs.filter(\.highFramerate).count); timeLapse: \(topMovs.filter(\.timeLapse).count)")
    }

    // 4: other identifiers
    static func identifiers(_ files: [ICCameraFile]) {
        log("non-empty relatedUUID: \(files.filter { nonEmpty($0.relatedUUID) }.count), distinct: \(Set(files.compactMap(\.relatedUUID)).count), equal to groupUUID: \(files.filter { nonEmpty($0.groupUUID) && $0.relatedUUID == $0.groupUUID }.count) (exts: \(histogram(files.filter { nonEmpty($0.relatedUUID) }.map { ext($0.name) })))")
        let bursts = files.filter { nonEmpty($0.burstUUID) }
        log("non-empty burstUUID: \(bursts.count), distinct: \(Set(bursts.compactMap(\.burstUUID)).count), burstPicked: \(files.filter(\.burstPicked).count), burstFavorite: \(files.filter(\.burstFavorite).count)")
        let orig = files.filter { nonEmpty($0.originatingAssetID) }
        log("non-empty originatingAssetID: \(orig.count), distinct: \(Set(orig.compactMap(\.originatingAssetID)).count) (exts: \(histogram(orig.map { ext($0.name) })))")
        log("pairedRawImage set: \(files.filter { $0.pairedRawImage != nil }.count)")
        log("groupUUID == originatingAssetID: \(files.filter { nonEmpty($0.groupUUID) && $0.groupUUID == $0.originatingAssetID }.count)")
    }

    // 4: how groupUUID is shared among top-level items
    static func groups(_ files: [ICCameraFile]) {
        var byGroup: [String: [ICCameraFile]] = [:]
        for f in files { if let g = f.groupUUID, !g.isEmpty { byGroup[g, default: []].append(f) } }
        let itemsWithGroup = byGroup.values.reduce(0) { $0 + $1.count }
        log("items with groupUUID: \(itemsWithGroup); distinct groupUUIDs: \(byGroup.count)")
        log("group sizes: " + histogram(byGroup.values.map { "\($0.count)" }))
        let shared = byGroup.values.filter { $0.count > 1 }
        log("groupUUIDs shared by >1 top-level item: \(shared.count)")
        log("shared-group ext combos: " + histogram(shared.map { $0.map { ext($0.name) }.sorted().joined(separator: "+") }))
        let sharedBurst = shared.filter { g in g.contains { nonEmpty($0.burstUUID) } }.count
        let sharedSameBurst = shared.filter { g in nonEmpty(g[0].burstUUID) && Set(g.map { $0.burstUUID ?? "" }).count == 1 }.count
        log("shared groups containing a burst item: \(sharedBurst); all in one burst: \(sharedSameBurst)")
        let sharedSameBase = shared.filter { g in Set(g.map { (($0.name ?? "") as NSString).deletingPathExtension }).count == 1 }.count
        log("shared groups whose items share one base name: \(sharedSameBase)")
        let editedNames = shared.filter { g in g.contains { ($0.name ?? "").hasPrefix("IMG_E") } }.count
        log("shared groups containing an IMG_E* (edited) name: \(editedNames)")
        let sharedWithSidecarMov = shared.filter { g in g.contains { f in (f.sidecarFiles ?? []).contains { ext($0.name) == "mov" } } }.count
        log("shared groups where an item has a MOV sidecar: \(sharedWithSidecarMov)")
        // Name prefixes in shared groups (first 4 characters only)
        log("shared-group name prefixes: " + histogram(shared.flatMap { $0.map { String(($0.name ?? "").prefix(4)) } }))
    }

    // 5: test downloads
    static func downloads(_ files: [ICCameraFile]) async {
        guard let still = files
            .filter({ f in ["heic", "jpg", "jpeg"].contains(ext(f.name))
                && (f.sidecarFiles ?? []).contains { ext($0.name) == "mov" && ($0 as? ICCameraFile) != nil } })
            .min(by: { $0.fileSize < $1.fileSize }),
            let sidecar = (still.sidecarFiles ?? []).first(where: { ext($0.name) == "mov" }) as? ICCameraFile
        else { log("download: no still with a MOV sidecar; skipped"); return }

        let fm = FileManager.default
        try? fm.removeItem(at: Probe.tempRoot)
        defer {
            try? fm.removeItem(at: Probe.tempRoot)
            log("temp dir removed: \(!fm.fileExists(atPath: Probe.tempRoot.path))")
        }
        log("download: picked still ext=\(ext(still.name)) name=\(Probe.short(still.name ?? "")) size=\(still.fileSize); sidecar ext=\(ext(sidecar.name)) name=\(Probe.short(sidecar.name ?? "")) size=\(sidecar.fileSize); sidecars on still: \((still.sidecarFiles ?? []).count)")

        // A: the still with sidecarFiles: true
        let dirA = Probe.tempRoot.appendingPathComponent("a", isDirectory: true)
        let dirB = Probe.tempRoot.appendingPathComponent("b", isDirectory: true)
        do {
            try fm.createDirectory(at: dirA, withIntermediateDirectories: true)
            try fm.createDirectory(at: dirB, withIntermediateDirectories: true)
        } catch { log("download: could not create temp dirs: \(Probe.describe(error))"); return }

        await download(still, label: "A still+sidecars", into: dirA, sidecars: true,
                       expected: [still.fileSize, sidecar.fileSize])
        // B: the sidecar ICCameraFile on its own
        await download(sidecar, label: "B sidecar alone", into: dirB, sidecars: false,
                       expected: [sidecar.fileSize])
    }

    private static func download(
        _ file: ICCameraFile, label: String, into dir: URL, sidecars: Bool, expected: [off_t]
    ) async {
        var options: [ICDownloadOption: Any] = [
            .downloadsDirectoryURL: dir,
            .saveAsFilename: FileNamer.sanitize(file.name ?? "file"),
            .overwrite: true,
        ]
        if sidecars { options[.sidecarFiles] = true }
        let t0 = Date()
        let (returned, error): (String?, String?) = await withCheckedContinuation { cont in
            // ImageCaptureCore calls this off the main thread, so it must not be main-actor isolated.
            let progress = file.requestDownload(options: options) { @Sendable filename, error in
                let ns = error.map { $0 as NSError }
                cont.resume(returning: (filename, ns.map { "\($0.domain)/\($0.code)" }))
            }
            if progress == nil { log("download \(label): requestDownload returned nil progress") }
        }
        // Sidecars may finish after the completion callback; give them a moment.
        try? await Task.sleep(for: .seconds(2))
        log(String(format: "download %@: elapsed %.2f s, error=%@, returned ext=%@",
                   label, Date().timeIntervalSince(t0), error ?? "none", returned.map { ext($0) } ?? "nil"))
        let found = listing(dir, expected: expected)
        log("download \(label): files=\(found.count) [\(found.sorted().joined(separator: ", "))] expected sizes=\(expected.map { "\($0)" }.joined(separator: ","))")
    }

    private static func listing(_ dir: URL, expected: [off_t]) -> [String] {
        var found: [String] = []
        if let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) {
            for case let url as URL in e {
                let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                guard values?.isRegularFile == true else { continue }
                let size = Int64(values?.fileSize ?? -1)
                let rel = url.path.replacingOccurrences(of: dir.path + "/", with: "")
                let depth = rel.split(separator: "/").count - 1
                found.append("\(ext(url.lastPathComponent)):\(size)\(depth > 0 ? "(subdir)" : "")\(expected.contains(off_t(size)) ? "=catalog" : "")")
            }
        }
        return found
    }
}
