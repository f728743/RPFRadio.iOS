import Foundation
import CryptoKit

nonisolated struct Clip: Sendable {
    let url: URL
    let title: String
    let duration: Double
    let intro: Range<Double>?
    let alias: String
}

nonisolated struct Station: Sendable {
    var pools: [String: [Clip]] = [:]
    var voices: [String: [Clip]] = [:]
}

nonisolated struct Slot: Sendable {
    let start: Double
    let clip: Clip
    let voice: Clip?
}

nonisolated struct RandomStream {
    var state: UInt64
    mutating func draw(_ count: Int) -> Int {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return Int((z ^ (z >> 31)) % UInt64(count))
    }
}

nonisolated extension Station {
    func schedule(name: String, day: Int) -> [Slot] {
        let seed = SHA256.hash(data: Data("\(name)|\(day)".utf8)).prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        var random = RandomStream(state: seed)
        var dj = RandomStream(state: seed ^ 12345)
        var bags: [String: [Clip]] = [:]
        var result: [Slot] = []
        var time = 0.0
        var songs = 0
        var nextNews = 3600.0
        var nextAd = 900.0
        while time < 86400 {
            var kind = "music"
            if songs >= 2 {
                if time >= nextNews && pools["news"] != nil {
                    kind = "news"
                    nextNews = time + 3600
                } else if time >= nextAd && pools["advert"] != nil {
                    kind = "advert"
                    nextAd = time + 900
                } else if pools["ident"] != nil && random.draw(2) == 0 {
                    kind = "ident"
                }
            }
            guard let pool = pools[kind], !pool.isEmpty else { break }
            if bags[kind]?.isEmpty != false { bags[kind] = pool }
            var index = random.draw(bags[kind]!.count)
            if bags[kind]!.count > 1 && bags[kind]![index].url == result.last?.clip.url {
                index = (index + 1) % bags[kind]!.count
            }
            let clip = bags[kind]!.remove(at: index)
            var voice: Clip?
            if kind == "music", let window = clip.intro, dj.draw(2) == 0 {
                for key in ["dj_intro_" + clip.alias, "dj_intro"] {
                    let options = (voices[key] ?? []).filter { $0.duration <= window.upperBound - window.lowerBound }
                    if !options.isEmpty {
                        voice = options[dj.draw(options.count)]
                        break
                    }
                }
            }
            result.append(Slot(start: time, clip: clip, voice: voice))
            time += clip.duration
            songs = kind == "music" ? songs + 1 : 0
        }
        return result
    }
}

nonisolated enum Library {
    struct Manifest: Decodable {
        struct File: Decodable {
            let status: String
            let relative_file: String?
            let packet_seconds: Double?
            let wave_name: String?
        }
        let items: [String: File]
    }
    struct Catalog: Decodable {
        struct Member: Decodable {
            let station: String
            let category: String
            let title_identifier: String?
        }
        struct Marker: Decodable {
            let value_u32: UInt32?
            let seconds: Double
        }
        struct Stream: Decodable {
            let title: String?
            let artist: String?
            let memberships: [Member]
            let markers: [Marker]
            let global_categories: [String]?
        }
        struct News: Decodable { let eligible_stations: [String] }
        let streams: [String: Stream]
        let global_pools: [String: News]
    }
    static func load(_ root: URL) async throws -> [String: Station] {
        func bytes(_ path: String) async throws -> Data {
            let url = root.appendingPathComponent(path)
            if url.isFileURL { return try Data(contentsOf: url) }
            let (data, response) = try await URLSession.shared.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            return data
        }
        let decoder = JSONDecoder()
        let manifest = try decoder.decode(Manifest.self, from: await bytes("export_manifest.json"))
        let catalog = try decoder.decode(Catalog.self, from: await bytes("metadata/catalog.json"))
        var stations: [String: Station] = [:]
        var news: [Clip] = []
        for id in manifest.items.keys.sorted() {
            guard let file = manifest.items[id], file.status == "exported",
                  let path = file.relative_file, !path.split(separator: "/").contains(".."),
                  let seconds = file.packet_seconds, seconds > 0.01,
                  let stream = catalog.streams[id] else { continue }
            let url = root.appendingPathComponent(path)
            let name = file.wave_name ?? url.deletingPathExtension().lastPathComponent
            let label = [stream.artist, stream.title].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " — ")
            let starts = stream.markers.filter { $0.value_u32 == 0x449687ba }
            let ends = stream.markers.filter { $0.value_u32 == 0x2cc6e05e }
            var window: Range<Double>?
            if starts.count == 1, ends.count == 1, starts[0].seconds >= 0,
               starts[0].seconds < ends[0].seconds, ends[0].seconds <= seconds {
                window = starts[0].seconds..<ends[0].seconds
            }
            // The named Opus export accounts for 312 pre-skip samples at 48 kHz.
            let duration = seconds - 312.0 / 48000
            func clip(_ alias: String) -> Clip {
                Clip(url: url, title: label.isEmpty ? name : label, duration: duration, intro: window, alias: alias)
            }
            if stream.global_categories?.contains("news") == true { news.append(clip("")) }
            for member in stream.memberships {
                let station = member.station
                if name.hasPrefix("dj_intro_"), let split = name.lastIndex(of: "_") {
                    stations[station, default: Station()].voices[String(name[..<split]), default: []].append(clip(""))
                } else {
                    let kind = name.contains("_ident_") ? "ident" : member.category
                    guard ["music", "advert", "ident"].contains(kind) else { continue }
                    stations[station, default: Station()].pools[kind, default: []].append(clip(member.title_identifier?.lowercased() ?? ""))
                }
            }
        }
        for name in catalog.global_pools["news"]?.eligible_stations ?? [] where stations[name] != nil && !news.isEmpty {
            stations[name]?.pools["news"] = news
        }
        return stations.filter { $0.value.pools["music"] != nil }
    }
}

/// Tune by wall clock once. Advance queued items by index to avoid rounding at slot boundaries.
nonisolated struct BroadcastCursor {
    let day: Int
    let index: Int

    static func tune(at instant: Double, schedule: (Int) -> [Slot]) throws -> Self {
        let day = Int(floor(instant / 86400))
        let midnight = Double(day) * 86400
        guard let index = schedule(day).lastIndex(where: { midnight + $0.start <= instant }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return Self(day: day, index: index)
    }

    func next(in slots: [Slot]) -> Self {
        if index + 1 < slots.count {
            return Self(day: day, index: index + 1)
        }
        return Self(day: day + 1, index: 0)
    }
}

nonisolated struct GuideEntry: Identifiable {
    let id: Date
    let main: String
    let overlay: String?

    var text: String {
        main + (overlay.map { "\n    " + $0 } ?? "")
    }

    static func heading(station: String, date: Date) -> String {
        "\(station) · \(date.formatted(date: .numeric, time: .omitted)) · \(TimeZone.current.identifier)"
    }

    static func entries(for date: Date, calendar: Calendar = .current,
                        schedule: (Int) -> [Slot]) -> [GuideEntry] {
        guard let interval = calendar.dateInterval(of: .day, for: date) else { return [] }
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.timeZone = calendar.timeZone
        clock.dateFormat = "HH:mm:ss"
        let first = Int(floor(interval.start.timeIntervalSince1970 / 86400))
        let last = Int(ceil(interval.end.timeIntervalSince1970 / 86400))
        var rows: [GuideEntry] = []
        for day in first..<last {
            let midnight = Date(timeIntervalSince1970: Double(day) * 86400)
            for slot in schedule(day) {
                let start = midnight.addingTimeInterval(slot.start)
                let duration = min(slot.clip.duration, 86400 - slot.start)
                guard start < interval.end, start.addingTimeInterval(duration) > interval.start else { continue }
                let prefix = start < interval.start ? "вчера " : ""
                var overlay: String?
                if let voice = slot.voice, let offset = slot.clip.intro?.lowerBound,
                   offset + voice.duration <= duration {
                    let time = clock.string(from: start.addingTimeInterval(offset))
                    overlay = "\(time)  DJ · \(voice.title)"
                }
                rows.append(GuideEntry(id: start, main: prefix + clock.string(from: start) + "  " + slot.clip.title,
                                       overlay: overlay))
            }
        }
        return rows
    }
}
