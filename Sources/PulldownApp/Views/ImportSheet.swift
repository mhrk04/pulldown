import SwiftUI
import PulldownAppCore
import PulldownCore

/// The import sheet. Follows `model.importState`: plan → progress → summary.
struct ImportFlowSheet: View {
    let model: AppModel
    @Bindable var ui: UIState

    var body: some View {
        content
            .frame(width: 480)
            .interactiveDismissDisabled(model.importState.isRunning)
    }

    @ViewBuilder
    private var content: some View {
        switch model.importState {
        case .planned(let plan):
            ImportPlanView(model: model, ui: ui, plan: plan, isPlanning: false)
        case .idle, .planning:
            if let plan = ui.lastPlan {
                ImportPlanView(model: model, ui: ui, plan: plan, isPlanning: true)
            } else {
                PlanningView { ui.closeImport(model) }
            }
        case .running(let progress):
            ImportProgressView(progress: progress) { ui.stopImport(model) }
        case .finished(let result):
            ImportSummaryView(result: result, lines: model.summaryLines) { ui.closeImport(model) }
        case .failed(let message):
            ImportFailedView(message: message) { ui.closeImport(model) }
        }
    }
}

/// Counts, destination, free space and scope for the next import.
struct ImportPlanView: View {
    let model: AppModel
    @Bindable var ui: UIState
    let plan: ImportPlan
    let isPlanning: Bool

    var body: some View {
        if plan.newItems.isEmpty {
            nothingNew
        } else {
            form
        }
    }

    private var nothingNew: some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 40))
                .foregroundStyle(.green)
                .accessibilityHidden(true)
            Text("Everything on this iPhone is already in your library.")
                .multilineTextAlignment(.center)
            HStack {
                Spacer()
                Button("Done") { ui.closeImport(model) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Import from \(plan.deviceName)").font(.headline)
            Text("\(plan.newItems.count) new · \(plan.alreadyInLibrary) already in library")
                .monospacedDigit()

            LabeledContent("Destination") {
                Text(plan.destinationPath)
                    .font(.body.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(plan.destinationPath)
            }
            LabeledContent("Free space") {
                Text(formatBytes(plan.freeBytes)).monospacedDigit()
            }

            Picker("Import", selection: oldestBinding) {
                Text("Everything").tag(false)
                Text("Oldest").tag(true)
            }
            .pickerStyle(.segmented)

            if ui.importOldest {
                HStack {
                    Text("Number of items")
                    TextField("Number of items", value: countBinding, format: .number)
                        .frame(width: 80)
                        .multilineTextAlignment(.trailing)
                        .labelsHidden()
                    Stepper("Number of items", value: countBinding, in: 1...Int.max)
                        .labelsHidden()
                }
            }

            HStack(spacing: 6) {
                Text("About \(formatBytes(plan.selectedBytes)) (\(plan.selected.count) items)")
                    .monospacedDigit()
                if isPlanning {
                    ProgressView().controlSize(.small)
                }
            }

            if case .insufficient(let shortBy) = plan.spaceCheck {
                Label(
                    "Not enough space on the library drive. Free up \(formatBytes(shortBy)) or import fewer items.",
                    systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color.red)
            }

            HStack {
                Spacer()
                Button("Cancel") { ui.closeImport(model) }
                    .keyboardShortcut(.cancelAction)
                Button("Start") { Task { await ui.startImport(model) } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canStart)
            }
        }
        .padding(20)
    }

    private var canStart: Bool {
        !isPlanning && plan.spaceCheck == .ok && !plan.selected.isEmpty
    }

    private var oldestBinding: Binding<Bool> {
        Binding(get: { ui.importOldest }, set: { value in
            guard value != ui.importOldest else { return }
            ui.importOldest = value
            ui.applyScope(model)
        })
    }

    private var countBinding: Binding<Int> {
        Binding(get: { ui.oldestCount }, set: { value in
            let n = max(1, value)
            guard n != ui.oldestCount else { return }
            ui.oldestCount = n
            ui.applyScope(model)
        })
    }
}

/// Shown until the first plan for the sheet is ready.
private struct PlanningView: View {
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            ProgressView("Reading the iPhone's library…")
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
    }
}

private struct ImportFailedView: View {
    let message: String
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.red)
            HStack {
                Spacer()
                Button("Done", action: done).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
    }
}

/// Sizes as the Global Constraints require: `ByteCountFormatter`, `.file` style.
func formatBytes(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}
