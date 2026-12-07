import SwiftUI

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var radio = Player()
    @State private var address = ""
    @State private var showSource = false
    @AppStorage("stream") private var stream = ""

    private var broadcasts: [String: Station] {
        radio.stations.filter { $0.value.episodes.isEmpty }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .font(.largeTitle).foregroundStyle(.orange)
                        Text(radio.live?.host ?? radio.stationName).font(.title.bold())
                        Text(radio.message).foregroundStyle(.secondary)
                        Button {
                            if radio.active {
                                radio.stop()
                            } else {
                                radio.play()
                            }
                        } label: {
                            Label(
                                radio.active ? "Pause" : "Play",
                                systemImage: radio.active ? "pause.fill" : "play.fill",
                            )
                            .frame(maxWidth: .infinity).padding(.vertical, 6)
                        }
                        .buttonStyle(.borderedProminent).tint(.orange)
                        .disabled(radio.live == nil && broadcasts[radio.selected] == nil && radio.episodeIndex == nil)
                    }.padding(.vertical, 12)
                }
                if let url = URL(string: stream), url.host != nil {
                    Section("Internet Radio") {
                        Button(url.host ?? stream) { radio.live = url; radio.play() }
                    }
                }
                ForEach(Set(broadcasts.values.map(\.collection)).sorted(), id: \.self) { collection in
                    Section(collection) {
                        let keys = broadcasts.keys.filter { broadcasts[$0]?.collection == collection }
                        ForEach(keys.sorted { radio.stations[$0]!.name < radio.stations[$1]!.name },
                                id: \.self) { name in
                            Button {
                                radio.live = nil
                                radio.selected = name
                                radio.play()
                            } label: {
                                HStack {
                                    Text(radio.stations[name]?.name ?? "").foregroundStyle(.primary)
                                    Spacer()
                                    if radio.live == nil, radio.selected == name {
                                        Image(systemName: "waveform").foregroundStyle(.orange)
                                    }
                                }
                            }
                        }
                    }
                }
                let podcasts = radio.stations.filter { !$0.value.episodes.isEmpty }
                if !podcasts.isEmpty {
                    Section("Podcasts") {
                        ForEach(podcasts.keys.sorted(by: { (podcasts[$0]!.name, $0) < (podcasts[$1]!.name, $1) }),
                                id: \.self) { key in
                            if let podcast = podcasts[key] {
                                NavigationLink(podcast.name) { PodcastView(radio: radio, key: key) }
                            }
                        }
                    }
                }
            }
            .navigationTitle("RPF Radio")
            .toolbar {
                if radio.live == nil, radio.stations[radio.selected]?.episodes.isEmpty == true {
                    NavigationLink("Schedule") { GuideView(radio: radio) }
                }
                Button("Sources", systemImage: "plus") { showSource = true }
            }
            .sheet(isPresented: $showSource) {
                NavigationStack {
                    Form {
                        Button("Open Local Library") {
                            showSource = false
                            Task { await radio.load() }
                        }
                        Section("Stream or Library URL") {
                            TextField("https://", text: $address).keyboardType(.URL)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                            if let url = URL(string: address), url.scheme == "https", url.host != nil {
                                Button("Play Internet Radio") {
                                    stream = address
                                    radio.live = url
                                    showSource = false
                                    radio.play()
                                }
                                Button("Open Remote Library") {
                                    showSource = false
                                    Task { await radio.load(url) }
                                }
                            }
                        }
                    }.navigationTitle("Sources")
                }
            }
            .task { await radio.load() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background {
                    radio.saveEpisodePosition()
                }
            }
        }
    }
}

private struct PodcastView: View {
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

private struct GuideView: View {
    let radio: Player
    @State private var date = BroadcastClock.now()
    @State private var rows: [GuideEntry] = []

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
                .onChange(of: date, initial: true) {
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
        .navigationTitle(radio.stationName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ShareLink(item: text) }
    }
}
