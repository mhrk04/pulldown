import SwiftUI
import PulldownCore

/// The running import: a progress bar, counts, speed, time left and Stop.
struct ImportProgressView: View {
    let progress: ImportProgress
    let stop: () -> Void

    private static let etaFormatter: DateComponentsFormatter = {
        let f = DateComponentsFormatter()
        f.unitsStyle = .abbreviated
        f.includesApproximationPhrase = false
        f.maximumUnitCount = 2
        f.allowedUnits = [.hour, .minute, .second]
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Importing…").font(.headline)
            ProgressView(
                value: Double(progress.completedItems),
                total: Double(max(progress.totalItems, 1)))
                .accessibilityLabel("Import progress")
                .accessibilityValue(line)
            Text(line)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(action: stop) {
                    Label("Stop", systemImage: "stop.fill")
                }
                .accessibilityLabel("Stop import")
            }
        }
        .padding(20)
    }

    /// "<i> of <n> · <bytes> of <total> · <speed>/s · about <eta> left"
    var line: String {
        var parts = [
            "\(progress.completedItems) of \(progress.totalItems)",
            "\(formatBytes(progress.completedBytes)) of \(formatBytes(progress.totalBytes))",
            "\(formatBytes(Int64(progress.bytesPerSecond.rounded())))/s",
        ]
        if let eta = progress.estimatedSecondsRemaining,
           let text = Self.etaFormatter.string(from: max(eta.rounded(.up), 1)) {
            parts.append("about \(text) left")
        }
        return parts.joined(separator: " · ")
    }
}
