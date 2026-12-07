import SwiftUI

struct PlaybackBar: View {
    let radio: Player
    let stations: [RadioTab.Source]

    private var title: String {
        radio.live?.host ?? radio.stationName
    }

    private var hasPodcast: Bool {
        radio.live == nil && radio.stations[radio.selected]?.episodes.isEmpty == false
    }

    private var canPlay: Bool {
        radio.live != nil || (hasPodcast ? radio.episodeIndex != nil : radio.stations[radio.selected] != nil)
    }

    var body: some View {
        let previous = adjacentStation(offset: -1)
        let next = adjacentStation(offset: 1)

        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1, reservesSpace: true)
                Text(radio.message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1, reservesSpace: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)

            HStack(spacing: 0) {
                Button("Previous Station", systemImage: "backward.end.fill") {
                    previous?.tune(on: radio)
                }
                .buttonStyle(PlaybackControlStyle())
                .disabled(previous == nil)

                Button(radio.active ? "Pause" : "Play", systemImage: radio.active ? "pause.fill" : "play.fill",
                       action: togglePlayback)
                    .buttonStyle(PlaybackControlStyle(prominent: true))
                    .disabled(!canPlay)

                Button("Next Station", systemImage: "forward.end.fill") {
                    next?.tune(on: radio)
                }
                .buttonStyle(PlaybackControlStyle())
                .disabled(next == nil)
            }
            .labelStyle(.iconOnly)
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .padding(.vertical, 4)
    }

    private func togglePlayback() {
        if radio.active {
            radio.stop()
        } else {
            radio.play()
        }
    }

    private func adjacentStation(offset: Int) -> RadioTab.Source? {
        guard !hasPodcast, !stations.isEmpty else { return nil }
        let source = radio.live.map(RadioTab.Source.stream) ?? .library(radio.selected)
        guard let index = stations.firstIndex(of: source) else {
            return offset < 0 ? stations.last : stations.first
        }
        guard stations.count > 1 else { return nil }
        return stations[(index + offset + stations.count) % stations.count]
    }
}
