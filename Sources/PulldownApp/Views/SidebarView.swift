import SwiftUI
import PulldownAppCore
import PulldownCore

/// Library, Years → Months, Devices and Imports. Each row selects a `BrowserFilter`.
struct SidebarView: View {
    @Bindable var model: AppModel

    /// `List` single selection is optional; the model's filter is not.
    private var selection: Binding<BrowserFilter?> {
        Binding(get: { model.filter }, set: { if let new = $0 { model.filter = new } })
    }

    private var counts: SidebarCounts { model.counts ?? SidebarCounts() }

    var body: some View {
        List(selection: selection) {
            Section("Library") {
                row("All", "photo.on.rectangle", .all, counts.all)
                row("Photos", "photo", .photos, counts.photos)
                row("Videos", "video", .videos, counts.videos)
                row("Live Photos", "livephoto", .livePhotos, counts.livePhotos)
            }
            if !counts.years.isEmpty {
                Section("Years") {
                    ForEach(counts.years.keys.sorted(by: >), id: \.self) { year in
                        DisclosureGroup {
                            ForEach(months(in: year), id: \.self) { month in
                                row(Self.monthName(month), "calendar", .month(year: year, month: month),
                                    counts.months[YearMonth(year: year, month: month)] ?? 0)
                            }
                        } label: {
                            row(String(year), "calendar", .year(year), counts.years[year] ?? 0)
                        }
                    }
                }
            }
            if !counts.devices.isEmpty {
                Section("Devices") {
                    ForEach(counts.devices, id: \.id) { device in
                        row(device.name, "iphone", .device(device.id), device.count)
                    }
                }
            }
            if !counts.sessions.isEmpty {
                Section("Imports") {
                    ForEach(counts.sessions, id: \.id) { session in
                        row(session.name, "square.and.arrow.down", .session(session.id), session.count)
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func row(_ title: String, _ symbol: String, _ filter: BrowserFilter, _ count: Int) -> some View {
        Label(title, systemImage: symbol)
            .badge(count)
            .tag(Optional(filter))
    }

    private func months(in year: Int) -> [Int] {
        counts.months.keys.filter { $0.year == year }.map(\.month).sorted(by: >)
    }

    static func monthName(_ month: Int) -> String {
        let names = Calendar.current.monthSymbols
        return (1...names.count).contains(month) ? names[month - 1] : String(month)
    }
}
