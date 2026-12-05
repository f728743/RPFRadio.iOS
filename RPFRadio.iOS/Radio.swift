import Foundation
import CryptoKit

nonisolated enum BroadcastClock {
    // TODO: После проверки эфира установите testDay = nil, чтобы вернуть текущую дату в Debug.
    #if DEBUG
    static let testDay: DateComponents? = DateComponents(year: 2026, month: 12, day: 4)
    #else
    static let testDay: DateComponents? = nil
    #endif

    static func now(_ instant: Date = Date(), timeZone: TimeZone = .current) -> Date {
        guard var day = testDay else { return instant }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let time = calendar.dateComponents([.hour, .minute, .second, .nanosecond], from: instant)
        day.hour = time.hour
        day.minute = time.minute
        day.second = time.second
        day.nanosecond = time.nanosecond
        return calendar.date(from: day) ?? instant
    }
}

nonisolated struct Clip: Sendable {
    let url: URL
    let title: String
    let duration: Double
    let intro: Range<Double>?
    let alias: String
    var relativePath: String? = nil
    var outro: Range<Double>? = nil

    var acceptsBed = false

    var guideName: String {
        let stem = url.deletingPathExtension().lastPathComponent
        let hash = stem.components(separatedBy: "__bank_")[0]
        if hash.count == 8, hash.allSatisfy({ $0.isHexDigit }), let relativePath {
            return relativePath
        }
        return url.lastPathComponent
    }
}

nonisolated struct ProgrammeRules: Decodable, Sendable {
    struct Transition: Decodable, Sendable {
        let category: String
        let factors: [Factor]

        init(from decoder: Decoder) throws {
            var fields = try decoder.unkeyedContainer()
            category = try fields.decode(String.self)
            factors = try fields.decode([Factor].self)
        }
    }

    enum Factor: Decodable, Sendable {
        case constant(Double)
        case count(String, [Double])
        case curve(String, String, [[Double]])

        init(from decoder: Decoder) throws {
            if let number = try? decoder.singleValueContainer().decode(Double.self) {
                self = .constant(number)
                return
            }
            var fields = try decoder.unkeyedContainer()
            let kind = try fields.decode(String.self)
            let category = try fields.decode(String.self)
            if kind == "c" {
                self = .count(category, try fields.decode([Double].self))
            } else {
                self = .curve(kind, category, try fields.decode([[Double]].self))
            }
        }

        func value(previous: String, run: Int, time: Double, hour: Double, ended: [String: Double]) -> Double {
            switch self {
            case let .constant(number): return number
            case let .count(category, weights):
                guard !weights.isEmpty else { return 0 }
                let index = category == previous ? max(0, run - 1) : 0
                return weights[min(index, weights.count - 1)]
            case let .curve(kind, category, points):
                guard kind == "s" || kind == "h", let first = points.first, first.count == 2 else { return 0 }
                let x = kind == "h" ? hour : time - (ended[category] ?? 0)
                var left = first
                for right in points.dropFirst() where right.count == 2 {
                    if x < right[0] {
                        guard x > left[0] else { return left[1] }
                        return left[1] + (right[1] - left[1]) * (x - left[0]) / (right[0] - left[0])
                    }
                    left = right
                }
                return left[1]
            }
        }
    }

    let table: [String: [Transition]]
    let history: [String: Int]

    func choose(previous: String, run: Int, time: Double, hour: Double, ended: [String: Double],
                pools: [String: [Clip]], random: inout RandomStream) -> String {
        for key in [previous, ""] {
            var choices: [(category: String, upper: Double)] = []
            var sum = 0.0
            for row in table[key] ?? [] where pools[row.category]?.isEmpty == false {
                // Give listeners twenty minutes between blocks; consecutive spots belong to one block.
                if row.category == "advert", previous != "advert",
                   let lastBreak = ended["advert"], time - lastBreak < 1200 { continue }
                let weight = row.factors.reduce(1.0) { product, factor in
                    product * max(0, factor.value(previous: previous, run: run, time: time, hour: hour, ended: ended))
                }
                if weight > 0 {
                    sum += weight
                    choices.append((row.category, sum))
                }
            }
            if !choices.isEmpty {
                let draw = Double(random.draw(1 << 30)) / Double(1 << 30) * sum
                return choices.first(where: { draw < $0.upper })!.category
            }
        }
        return "music"
    }
}

nonisolated struct Station: Sendable {
    var rules: ProgrammeRules?
    var pools: [String: [Clip]] = [:]
    var voices: [String: [Clip]] = [:]
}

nonisolated struct Slot: Sendable {
    enum Category: Equatable, Sendable {
        case music, advert, ident, news, djBanter, djBanterStory, talk, talkNight
        case other(String)

        init(catalogKey: String) {
            switch catalogKey {
            case "music": self = .music
            case "advert": self = .advert
            case "ident": self = .ident
            case "news": self = .news
            case "dj_banter": self = .djBanter
            case "dj_banter_story": self = .djBanterStory
            case "talk": self = .talk
            case "talk_night": self = .talkNight
            default: self = .other(catalogKey)
            }
        }

        var catalogKey: String {
            switch self {
            case .music: "music"
            case .advert: "advert"
            case .ident: "ident"
            case .news: "news"
            case .djBanter: "dj_banter"
            case .djBanterStory: "dj_banter_story"
            case .talk: "talk"
            case .talkNight: "talk_night"
            case let .other(key): key
            }
        }
    }

    enum Context: String, Sendable {
        case weather = "Погода"
        case timeOfDay = "Время суток"
    }

    let start: Double
    let clip: Clip
    let voice: Clip?
    var category: Category = .music
    var closingVoice: Clip?
    var bed: Clip?
    var context: Context?

    var spokenParts: [(clip: Clip, offset: Double)] {
        var parts: [(Clip, Double)] = []
        if let voice, let start = clip.intro?.lowerBound { parts.append((voice, start)) }
        if let closingVoice, let end = clip.outro?.upperBound {
            parts.append((closingVoice, end - closingVoice.duration))
        }
        return parts
    }

    var guideLabel: String {
        if let context { return context.rawValue + " · " + clip.guideName }
        switch category {
        case .advert: return "Реклама · " + clip.guideName
        case .djBanter, .djBanterStory: return "Ведущий · " + clip.guideName
        case .talk, .talkNight: return "Разговор · " + clip.guideName
        case .news: return "Новости · " + clip.guideName
        default: return clip.guideName
        }
    }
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

// Prefer the least recently aired eligible recording within this UTC day.
nonisolated struct VoiceRotation {
    private var last: [URL: Int] = [:]
    private var count = 0

    mutating func pick(_ clips: [Clip], preferredLength: Double = .infinity,
                       random: inout RandomStream) -> Clip? {
        guard let oldest = clips.map({ last[$0.url, default: -1] }).min() else { return nil }
        let due = clips.filter { last[$0.url, default: -1] == oldest }
        let short = due.filter { $0.duration <= preferredLength }
        let choices = short.isEmpty ? due : short
        let clip = choices[random.draw(choices.count)]
        last[clip.url] = count
        count += 1
        return clip
    }
}

nonisolated enum StationContext {
    static func announcements(at instant: Date) -> [(context: Slot.Context, key: String)] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let hour = calendar.component(.hour, from: instant)
        let period = hour < 5 ? "night" : hour < 12 ? "morning" : hour < 18 ? "afternoon" : hour < 22 ? "evening" : "night"
        let block = Int64(floor(instant.timeIntervalSince1970 / 21600))
        var weather = RandomStream(state: UInt64(bitPattern: block) ^ 0x57454154484552)
        return [(.timeOfDay, "dj_tod_" + period), (.weather, weather.draw(3) == 0 ? "dj_weather_bad" : "dj_weather_good")]
    }
}

nonisolated extension Station {
    func schedule(name: String, day: Int) -> [Slot] {
        let seed = SHA256.hash(data: Data("\(name)|\(day)".utf8)).prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        var random = RandomStream(state: seed)
        var dj = RandomStream(state: seed ^ 12345)
        var rotation = VoiceRotation()
        var presentation = RandomStream(state: seed ^ 0x424544)
        var lastContext = -1800.0
        var bags: [String: [Clip]] = [:]
        var result: [Slot] = []
        var time = 0.0
        var previous = ""
        var run = 0
        var ended: [String: Double] = [:]
        var recent: [String: [URL]] = [:]
        let zone = TimeZone(identifier: "America/New_York")!
        var songs = 0
        var nextNews = 3600.0
        var nextAd = 900.0
        while time < 86400 {
            var category: Slot.Category = .music
            if let rules {
                let instant = Date(timeIntervalSince1970: Double(day) * 86400 + time)
                let seconds = (Int(time) + zone.secondsFromGMT(for: instant) + 86400) % 86400
                let key = rules.choose(previous: previous, run: run, time: time, hour: Double(seconds / 1800) / 2,
                                    ended: ended, pools: pools, random: &random)
                category = Slot.Category(catalogKey: key)
            } else if songs >= 2 {
                if time >= nextNews && pools["news"] != nil {
                    category = .news
                    nextNews = time + 3600
                } else if time >= nextAd && pools["advert"] != nil {
                    category = .advert
                    nextAd = time + 900
                } else if pools["ident"] != nil && random.draw(2) == 0 {
                    category = .ident
                }
            }
            let kind = category.catalogKey
            guard let pool = pools[kind], !pool.isEmpty else { break }
            var clip: Clip
            if rules?.history[kind] != nil {
                let excluded = Set(recent[kind] ?? [])
                let available = pool.filter { !excluded.contains($0.url) }
                let choices = available.isEmpty ? pool : available
                clip = choices[random.draw(choices.count)]
            } else {
                if bags[kind]?.isEmpty != false { bags[kind] = pool }
                var index = random.draw(bags[kind]!.count)
                if bags[kind]!.count > 1 && bags[kind]![index].url == result.last?.clip.url {
                    index = (index + 1) % bags[kind]!.count
                }
                clip = bags[kind]!.remove(at: index)
            }
            var voice: Clip?
            if category == .music, let window = clip.intro, dj.draw(2) == 0 {
                let limit = min(clip.duration, 86400 - time)
                for key in ["dj_intro_" + clip.alias, "dj_intro"] {
                    let options = (voices[key] ?? []).filter { window.lowerBound + $0.duration <= limit }
                    voice = rotation.pick(options, preferredLength: window.upperBound - window.lowerBound, random: &dj)
                    if voice != nil { break }
                }
            }
            var context: Slot.Context?
            if category == .djBanter, time - lastContext >= 1800, presentation.draw(3) == 0 {
                let instant = Date(timeIntervalSince1970: Double(day) * 86400 + time)
                let announcements = StationContext.announcements(at: instant).filter { voices[$0.key]?.isEmpty == false }
                if !announcements.isEmpty {
                    let (topic, key) = announcements[presentation.draw(announcements.count)]
                    let options = voices[key, default: []].filter { time + $0.duration <= 86400 }
                    if let announcement = rotation.pick(options, random: &presentation) {
                        clip = announcement
                        lastContext = time
                        context = topic
                    }
                }
            }
            if context == nil, let history = rules?.history[kind] {
                let limit = min(max(0, history), pool.count - 1)
                recent[kind] = Array(((recent[kind] ?? []) + [clip.url]).suffix(limit))
            }
            let bed = clip.acceptsBed ? rotation.pick(voices["music_bed", default: []], random: &presentation) : nil
            result.append(Slot(start: time, clip: clip, voice: voice, category: category, bed: bed, context: context))
            time += clip.duration
            run = kind == previous ? run + 1 : 1
            previous = kind
            ended[kind] = time
            songs = category == .music ? songs + 1 : 0
        }
        var closing = RandomStream(state: seed ^ 67890)
        for index in result.indices {
            let slot = result[index]
            guard slot.category == .music, let window = slot.clip.outro else { continue }
            let next = index + 1 < result.count ? result[index + 1].category : nil
            let lead = next == .news ? "dj_to_news" : next == .advert ? "dj_to_ads" : ""
            let specific = voices["dj_outro_" + slot.clip.alias, default: []]
            let ordinary = specific + voices["dj_outro", default: []]
            let groups = lead.isEmpty ? [(ordinary, 35)] : [(voices[lead, default: []], 70), (ordinary, 35)]
            for (pool, chance) in groups {
                let candidates = pool.filter { voice in
                    let start = window.upperBound - voice.duration
                    let introEnd = (slot.clip.intro?.lowerBound ?? 0) + (slot.voice?.duration ?? 0)
                    return start >= max(window.lowerBound, introEnd) && slot.start + window.upperBound <= 86400
                }
                guard !candidates.isEmpty else { continue }
                if closing.draw(100) < chance {
                    result[index].closingVoice = rotation.pick(candidates, random: &closing)
                }
                break
            }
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
            let sha256: String?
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
        let station_objects: [String: String?]?
        let programme_rules: [String: ProgrammeRules]?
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
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle.main
        #endif
        let dryFile = try bundle.url(forResource: "dry-banter", withExtension: "json")
            .map { try Data(contentsOf: $0) }
        let dryHashes = try dryFile.map { try decoder.decode(Set<String>.self, from: $0) } ?? []
        let manifest = try decoder.decode(Manifest.self, from: await bytes("export_manifest.json"))
        let catalog = try decoder.decode(Catalog.self, from: await bytes("metadata/catalog.json"))
        var stations: [String: Station] = [:]
        var news: [Clip] = []
        var rulesByStation: [String: ProgrammeRules] = [:]
        for (key, name) in catalog.station_objects ?? [:] {
            if let name, let rules = catalog.programme_rules?[key] { rulesByStation[name] = rules }
        }
        let allowed = rulesByStation.mapValues { Set($0.table.values.flatMap { $0.map(\.category) }) }
        for id in manifest.items.keys.sorted() {
            guard let file = manifest.items[id], file.status == "exported",
                  let path = file.relative_file, !path.split(separator: "/").contains(".."),
                  let seconds = file.packet_seconds, seconds > 0.01,
                  let stream = catalog.streams[id] else { continue }
            let url = root.appendingPathComponent(path)
            let name = file.wave_name ?? url.deletingPathExtension().lastPathComponent
            let label = [stream.artist, stream.title].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " — ")
            func window(_ start: UInt32, _ end: UInt32) -> Range<Double>? {
                let starts = stream.markers.filter { $0.value_u32 == start }
                let ends = stream.markers.filter { $0.value_u32 == end }
                guard starts.count == 1, ends.count == 1, starts[0].seconds >= 0,
                      starts[0].seconds < ends[0].seconds, ends[0].seconds <= duration else { return nil }
                return starts[0].seconds..<ends[0].seconds
            }
            // The named Opus export accounts for 312 pre-skip samples at 48 kHz.
            let duration = seconds - 312.0 / 48000
            func clip(_ alias: String) -> Clip {
                Clip(url: url, title: label.isEmpty ? name : label, duration: duration,
                     intro: window(0x449687ba, 0x2cc6e05e), alias: alias, relativePath: path,
                     outro: window(0x7dce9fa0, 0x71d8dcad), acceptsBed: dryHashes.contains(file.sha256 ?? ""))
            }
            if stream.global_categories?.contains("news") == true { news.append(clip("")) }
            for member in stream.memberships {
                let station = member.station
                if member.category == "music_bed" {
                    stations[station, default: Station()].voices["music_bed", default: []].append(clip(""))
                } else if ["dj_tod_", "dj_weather_", "dj_intro_", "dj_outro_", "dj_to_news_", "dj_to_ads_"].contains(where: name.hasPrefix), let split = name.lastIndex(of: "_") {
                    stations[station, default: Station()].voices[String(name[..<split]), default: []].append(clip(""))
                } else {
                    let kind = member.category
                    guard allowed[station]?.contains(kind) == true || ["music", "advert", "ident"].contains(kind) else { continue }
                    stations[station, default: Station()].pools[kind, default: []].append(clip(member.title_identifier?.lowercased() ?? ""))
                }
            }
        }
        for name in catalog.global_pools["news"]?.eligible_stations ?? [] where stations[name] != nil && !news.isEmpty {
            stations[name]?.pools["news"] = news
        }
        for (name, rules) in rulesByStation { stations[name]?.rules = rules }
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
                var lines = slot.spokenParts.compactMap { part -> String? in
                    guard part.offset + part.clip.duration <= duration else { return nil }
                    let time = clock.string(from: start.addingTimeInterval(part.offset))
                    var suffix = ""
                    if part.clip.url == slot.voice?.url, let marker = slot.clip.intro?.upperBound {
                        let over = part.offset + part.clip.duration - marker
                        if over > 0 { suffix = " (+" + String(Int(ceil(over))) + " с за меткой)" }
                    }
                    return "\(time)  DJ · \(part.clip.guideName)" + suffix
                }
                if let bed = slot.bed { lines.append(clock.string(from: start) + "  Подложка · " + bed.guideName) }
                let overlay = lines.isEmpty ? nil : lines.joined(separator: "\n    ")
                rows.append(GuideEntry(id: start, main: prefix + clock.string(from: start) + "  " + slot.guideLabel,
                                       overlay: overlay))
            }
        }
        return rows
    }
}
