import SwiftUI

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var radio = Player()
    @State private var showSources = false
    @AppStorage("stream") private var stream = ""

    var body: some View {
        let groups = RadioTab.StationGroup.groups(in: radio.stations)
        let streamURL = URL(string: stream).flatMap { $0.host == nil ? nil : $0 }
        let stations = (streamURL.map { [RadioTab.Source.stream($0)] } ?? [])
            + groups.flatMap { $0.stations.map { RadioTab.Source.library($0.id) } }

        TabView {
            Tab("Radio", systemImage: "antenna.radiowaves.left.and.right") {
                RadioTab(radio: radio, groups: groups, stream: streamURL, showSources: openSources)
            }
            Tab("Podcasts", systemImage: "mic.fill") {
                PodcastsTab(radio: radio, showSources: openSources)
            }
        }
        .tabBarMinimizeBehavior(.never)
        .tabViewBottomAccessory {
            PlaybackBar(radio: radio, stations: stations)
        }
        .sheet(isPresented: $showSources) {
            SourcesView(radio: radio, stream: $stream)
        }
        .task { await radio.load() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                radio.saveEpisodePosition()
            }
        }
    }

    private func openSources() {
        showSources = true
    }
}
