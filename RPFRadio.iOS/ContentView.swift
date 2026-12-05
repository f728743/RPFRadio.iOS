import SwiftUI

struct ContentView: View {
    @State private var radio = Player()
    @State private var address = ""
    @State private var showSource = false
    @AppStorage("stream") private var stream = ""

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
                                radio.active ? "Пауза" : "Слушать",
                                systemImage: radio.active ? "pause.fill" : "play.fill",
                            )
                            .frame(maxWidth: .infinity).padding(.vertical, 6)
                        }
                        .buttonStyle(.borderedProminent).tint(.orange)
                        .disabled(radio.live == nil && radio.stations[radio.selected] == nil)
                    }.padding(.vertical, 12)
                }
                if let url = URL(string: stream), url.host != nil {
                    Section("Интернет-радио") {
                        Button(url.host ?? stream) { radio.live = url; radio.play() }
                    }
                }
                ForEach(Set(radio.stations.values.map(\.collection)).sorted(), id: \.self) { collection in
                    Section(collection) {
                        let keys = radio.stations.keys.filter { radio.stations[$0]?.collection == collection }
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
            }
            .navigationTitle("RPF Radio")
            .toolbar {
                if radio.live == nil, radio.stations[radio.selected] != nil {
                    NavigationLink("Эфир") { GuideView(radio: radio) }
                }
                Button("Источники", systemImage: "plus") { showSource = true }
            }
            .sheet(isPresented: $showSource) {
                NavigationStack {
                    Form {
                        Button("Открыть локальную медиатеку") {
                            showSource = false
                            Task { await radio.load() }
                        }
                        Section("Адрес потока или папки с rpf_radio.json") {
                            TextField("https://", text: $address).keyboardType(.URL)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                            if let url = URL(string: address), url.scheme == "https", url.host != nil {
                                Button("Слушать интернет-радио") {
                                    stream = address
                                    radio.live = url
                                    showSource = false
                                    radio.play()
                                }
                                Button("Открыть сетевую медиатеку") {
                                    showSource = false
                                    Task { await radio.load(url) }
                                }
                            }
                        }
                    }.navigationTitle("Источники")
                }
            }
            .task { await radio.load() }
        }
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
                DatePicker("Эфир", selection: $date, displayedComponents: .date)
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
