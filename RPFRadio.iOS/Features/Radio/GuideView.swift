import SwiftUI

struct GuideView: View {
    private struct Request: Equatable {
        let date: Date
        let station: String?
    }

    let radio: Player
    @State private var date = BroadcastClock.now()
    @State private var rows: [GuideEntry] = []

    private var scheduledStation: String? {
        guard radio.live == nil, radio.stations[radio.selected]?.episodes.isEmpty == true else { return nil }
        return radio.selected
    }

    private var text: String {
        let heading = GuideEntry.heading(station: radio.stationName, date: date)
        return ([heading] + rows.map(\.text)).joined(separator: "\n")
    }

    var body: some View {
        VStack {
            if BroadcastClock.testDay == nil {
                DatePicker("Schedule", selection: $date, displayedComponents: .date)
                    .padding(.horizontal)
            } else {
                Text(date, style: .date)
            }
            ScrollViewReader { proxy in
                TimelineView(.periodic(from: .now, by: 1)) { tick in
                    let now = BroadcastClock.now(tick.date)
                    let current = Calendar.current.isDate(date, inSameDayAs: now)
                        ? rows.last(where: { $0.id <= now })?.id : nil
                    List(rows) { row in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(row.main).monospacedDigit()
                                .foregroundStyle(row.id == current ? Color.orange : Color.primary)
                            if let overlay = row.overlay {
                                Text(overlay).font(.footnote.monospacedDigit())
                                    .foregroundStyle(.secondary).padding(.leading, 24)
                            }
                        }
                    }
                    .listStyle(.plain)
                }
                .onChange(of: Request(date: date, station: scheduledStation), initial: true) {
                    guard scheduledStation != nil else {
                        rows = []
                        return
                    }
                    rows = GuideEntry.entries(for: date, schedule: radio.schedule(day:))
                    let now = BroadcastClock.now()
                    let target = Calendar.current.isDate(date, inSameDayAs: now)
                        ? rows.last(where: { $0.id <= now }) : rows.first
                    if let target {
                        proxy.scrollTo(target.id, anchor: .top)
                    }
                }
            }
        }
        .overlay {
            if scheduledStation == nil {
                ContentUnavailableView("Schedule Unavailable", systemImage: "calendar",
                                       description: Text("Select a library station to view its schedule."))
                    .background(.background)
            }
        }
        .navigationTitle(scheduledStation == nil ? "Schedule" : radio.stationName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if scheduledStation != nil {
                ShareLink(item: text)
            }
        }
    }
}
