import SwiftUI

struct PodcastView: View {
    let radio: Player
    let key: String

    var body: some View {
        if let podcast = radio.stations[key] {
            List {
                ForEach(podcast.episodes.indices, id: \.self) { index in
                    let clip = podcast.episodes[index]
                    let current = radio.live == nil && radio.selected == key && radio.episodeIndex == index
                    let playing = current && radio.active
                    let position = radio.episodePosition(station: key, index: index, clip: clip)
                    Button {
                        radio.selectEpisode(station: key, index: index)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: playing ? "pause.fill" : "play.fill")
                                .foregroundStyle(.orange)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(clip.title).foregroundStyle(.primary)
                                Text(position > 0 ? "\(formatted(position)) / \(formatted(clip.duration))" :
                                    formatted(clip.duration))
                                    .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                                if current, radio.message != clip.title {
                                    Text(radio.message).font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .accessibilityHint(playing ? "Pauses the episode" : "Plays the episode")
                }
            }
            .navigationTitle(podcast.name)
        }
    }

    private func formatted(_ seconds: Double) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }
}
