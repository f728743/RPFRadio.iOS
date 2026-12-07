import SwiftUI

struct RadioTab: View {
    enum Source: Equatable {
        case library(String)
        case stream(URL)

        func tune(on radio: Player) {
            switch self {
            case let .library(id):
                radio.live = nil
                radio.selected = id
            case let .stream(url):
                radio.live = url
            }
            radio.play()
        }
    }

    struct StationRow: Identifiable {
        let id: String
        let name: String
    }

    struct StationGroup: Identifiable {
        let id: String
        let stations: [StationRow]

        static func groups(in stations: [String: Station]) -> [Self] {
            let broadcasts = stations.filter(\.value.episodes.isEmpty)
            let collections = Dictionary(grouping: broadcasts, by: { $0.value.collection })
            return collections.sorted { $0.key < $1.key }.map { name, members in
                let rows = members
                    .map { StationRow(id: $0.key, name: $0.value.name) }
                    .sorted { ($0.name, $0.id) < ($1.name, $1.id) }
                return Self(id: name, stations: rows)
            }
        }
    }

    private enum Route: Hashable {
        case schedule
    }

    let radio: Player
    let groups: [StationGroup]
    let stream: URL?
    let showSources: () -> Void

    private var currentSource: Source {
        radio.live.map(Source.stream) ?? .library(radio.selected)
    }

    var body: some View {
        NavigationStack {
            List {
                if let stream {
                    Section("Internet Radio") {
                        stationRow(stream.host ?? stream.absoluteString, source: .stream(stream))
                    }
                }
                ForEach(groups) { group in
                    Section(group.id) {
                        ForEach(group.stations) { station in
                            stationRow(station.name, source: .library(station.id))
                        }
                    }
                }
            }
            .overlay {
                if groups.isEmpty, stream == nil {
                    ContentUnavailableView("No Radio Stations", systemImage: "antenna.radiowaves.left.and.right",
                                           description: Text("Open a library or stream from Sources."))
                }
            }
            .navigationTitle("Radio")
            .navigationDestination(for: Route.self) { _ in
                GuideView(radio: radio)
            }
            .toolbar {
                if radio.live == nil, radio.stations[radio.selected]?.episodes.isEmpty == true {
                    NavigationLink("Schedule", value: Route.schedule)
                }
                Button("Sources", systemImage: "plus", action: showSources)
            }
        }
    }

    private func stationRow(_ title: String, source: Source) -> some View {
        Button {
            source.tune(on: radio)
        } label: {
            HStack {
                Text(title)
                Spacer()
                if currentSource == source {
                    Image(systemName: "waveform")
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(.rect)
        }
        .foregroundStyle(.primary)
        .accessibilityAddTraits(currentSource == source ? .isSelected : [])
    }
}
