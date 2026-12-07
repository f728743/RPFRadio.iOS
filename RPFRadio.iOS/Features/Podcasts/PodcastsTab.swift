import SwiftUI

struct PodcastsTab: View {
    let radio: Player
    let showSources: () -> Void

    var body: some View {
        let podcasts = radio.stations
            .filter { !$0.value.episodes.isEmpty }
            .sorted { ($0.value.name, $0.key) < ($1.value.name, $1.key) }

        NavigationStack {
            List(podcasts, id: \.key) { key, podcast in
                NavigationLink(podcast.name, value: key)
            }
            .overlay {
                if podcasts.isEmpty {
                    ContentUnavailableView("No Podcasts", systemImage: "mic",
                                           description: Text("Open a library with podcasts from Sources."))
                }
            }
            .navigationTitle("Podcasts")
            .navigationDestination(for: String.self) { key in
                PodcastView(radio: radio, key: key)
            }
            .toolbar {
                Button("Sources", systemImage: "plus", action: showSources)
            }
        }
    }
}
