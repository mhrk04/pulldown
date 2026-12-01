import SwiftUI
import PulldownCore

/// The finished import: copied / already / iCloud-only / failed, the file lists and Done.
struct ImportSummaryView: View {
    let result: ImportSessionResult
    let lines: [String]
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(title, systemImage: icon).font(.headline)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(lines, id: \.self) { line in
                    Text(line)
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !result.failed.isEmpty || !result.notOnDevice.isEmpty {
                DisclosureGroup("Show files") {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(result.failed.enumerated()), id: \.offset) { _, entry in
                                Label("\(entry.item.fileName): \(entry.reason)", systemImage: "xmark.circle")
                            }
                            ForEach(Array(result.notOnDevice.enumerated()), id: \.offset) { _, item in
                                Label("\(item.fileName) (iCloud only)", systemImage: "icloud")
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 160)
                }
            }
            HStack {
                Spacer()
                Button("Done", action: done).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
    }

    private var title: String {
        switch result.session.status {
        case .completed, .running: return "Import Complete"
        case .interrupted: return "Import Interrupted"
        case .cancelled: return "Import Stopped"
        }
    }

    private var icon: String {
        result.session.status == .completed ? "checkmark.circle" : "exclamationmark.triangle"
    }
}
