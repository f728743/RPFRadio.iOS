import CryptoKit
import Foundation

nonisolated enum BroadcastClock {
    // Set testDay to nil to use the current date in debug builds.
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
    struct Chapter: Decodable, Sendable {
        let start: Double
        let trackId: Int
        let title, artist: String?

        var label: String {
            let metadata = [artist, title].compactMap(\.self).filter { !$0.isEmpty }
            return metadata.isEmpty ? "Track \(trackId)" : metadata.joined(separator: " — ")
        }
    }

    let url: URL
    let title: String
    let duration: Double
    let intro: Range<Double>?
    let alias: String
    var relativePath: String?
    var guideLabel: String?
    var outro: Range<Double>?

    var acceptsBed = false
    var sourceStart = 0.0
    var linked: Set<String> = []
    var chapters: [Chapter] = []

    func chapter(at position: Double) -> Chapter? {
        chapters.last { $0.start <= sourceStart + position }
    }

    var guideName: String {
        guideLabel ?? url.lastPathComponent
    }
}

nonisolated struct Station: Sendable {
    enum Kind: String, Sendable {
        case radio, podcast
    }

    enum ProgrammeType: String, Sendable {
        case assembled, ordered, loopedMix, onDemand
    }

    var kind: Kind = .radio
    var programmeType: ProgrammeType?
    var name = ""
    var collection = ""
    var zone = TimeZone(identifier: "America/New_York")!
    var settings = BroadcastSettings.standard
    var program: FragmentProgram?
    var shuffle: CategoryID = "music"
    var rules: ProgrammeRules?
    var pools: [CategoryID: [Clip]] = [:]
    var voices: [String: [Clip]] = [:]
    var episodes: [Clip] = []
}

nonisolated struct Slot: Sendable {
    enum Category: Equatable, Sendable {
        case music, advert, ident, news, djBanter, djBanterStory, talk, talkNight
        case other(String)

        init(catalogKey: CategoryID) {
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

        var catalogKey: CategoryID {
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
        case weather = "Weather"
        case timeOfDay = "Time of Day"
    }

    let start: Double
    let clip: Clip
    let voice: Clip?
    var category: Category = .music
    var closingVoice: Clip?
    var bed: Clip?
    var context: Context?

    var layers: [(clip: Clip, offset: Double)] = []

    var spokenParts: [(clip: Clip, offset: Double)] {
        var parts: [(Clip, Double)] = layers
        if let voice, let start = clip.intro?.lowerBound {
            parts.append((voice, start))
        }
        if let closingVoice, let end = clip.outro?.upperBound {
            parts.append((closingVoice, end - closingVoice.duration))
        }
        return parts
    }

    var guideLabel: String {
        if let context {
            return context.rawValue + " · " + clip.guideName
        }
        switch category {
        case .advert: return "Ad · " + clip.guideName
        case .djBanter, .djBanterStory: return "Host · " + clip.guideName
        case .talk, .talkNight: return "Talk · " + clip.guideName
        case .news: return "News · " + clip.guideName
        default: return clip.guideName
        }
    }
}

nonisolated struct RandomStream {
    var state: UInt64
    mutating func chance(_ percent: Int) -> Bool {
        // Keep the original coin toss for reproducibility at 50%.
        percent == 50 ? draw(2) == 0 : draw(100) < percent
    }

    mutating func draw(_ count: Int) -> Int {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return Int((mixed ^ (mixed >> 31)) % UInt64(count))
    }
}

/// Prefer the least recently aired eligible recording within this UTC day.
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
    static func announcements(at instant: Date, zone: TimeZone, settings: BroadcastSettings) -> [(
        context: Slot.Context,
        key: String,
    )] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let hour = calendar.component(.hour, from: instant)
        let periods = settings.periods.sorted { ($0.value, $0.key) < ($1.value, $1.key) }
        let period = (periods.last { $0.value <= hour } ?? periods.last!).key
        let block = Int64(floor(instant.timeIntervalSince1970 / settings.weatherSeconds))
        var weather = RandomStream(state: UInt64(bitPattern: block) ^ 0x57_4541_5448_4552)
        return [
            (.timeOfDay, "period:" + period),
            (.weather, weather.draw(settings.badWeatherEvery) == 0 ? "weather:bad" : "weather:good"),
        ]
    }
}

nonisolated extension Station {
    func schedule(name: String, day: Int) -> [Slot] {
        guard episodes.isEmpty else { return [] }
        let seed = SHA256.hash(data: Data("\(name)|\(day)".utf8)).prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        var random = RandomStream(state: seed)
        if let program {
            return program.schedule(day: day, zone: zone, random: &random)
        }
        var introRandom = RandomStream(state: seed ^ 12345)
        var rotation = VoiceRotation()
        var presentation = RandomStream(state: seed ^ 0x424544)
        var lastContext = -settings.announcementGap
        let firstPart = (rules?.sequentialDayRotation ?? [:]).reduce(into: [CategoryID: Int]()) { offsets, entry in
            let (category, rotation) = entry
            guard let count = pools[category]?.count, count > 0 else { return }
            offsets[category] = rotation.firstIndex(day: day, poolSize: count)
        }
        var clips = ClipRotation(rules: rules, firstPart: firstPart)
        var result: [Slot] = []
        var time = 0.0
        var previous = "first"
        var run = 0
        var ended: [CategoryID: Double] = [:]

        while time < 86400 {
            var kind = shuffle
            if let rules {
                let instant = Date(timeIntervalSince1970: Double(day) * 86400 + time)
                let seconds = (Int(time) + zone.secondsFromGMT(for: instant) + 86400) % 86400
                kind = rules.choose(after: (previous, run), time: time, hour: Double(seconds / 1800) / 2,
                                    ended: ended, rotation: clips, pools: pools, adGap: settings.adGap,
                                    random: &random)
            }
            guard let pool = pools[kind], !pool.isEmpty else { break }
            var clip = clips.nextClip(kind, pool: pool, previous: result.last?.clip.url, random: &random)
            var voice: Clip?
            if settings.overlayCategories.contains(kind), let window = clip.intro,
               introRandom.chance(settings.introPercent) {
                let limit = min(clip.duration, 86400 - time)
                for key in ["intro:" + clip.alias, "intro"] {
                    let options = (voices[key] ?? []).filter { window.lowerBound + $0.duration <= limit }
                    voice = rotation.pick(
                        options,
                        preferredLength: window.upperBound - window.lowerBound,
                        random: &introRandom,
                    )
                    if voice != nil {
                        break
                    }
                }
            }
            var context: Slot.Context?
            if settings.announcementCategories.contains(kind), time - lastContext >= settings.announcementGap,
               presentation.draw(settings.announcementEvery) == 0 {
                let instant = Date(timeIntervalSince1970: Double(day) * 86400 + time)
                let announcements = StationContext.announcements(at: instant, zone: zone, settings: settings)
                    .filter { voices[$0.key]?.isEmpty == false }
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
            if context == nil {
                clips.record(clip, in: kind, poolSize: pool.count)
            }
            let bed = clip.acceptsBed ? rotation.pick(voices["bed", default: []], random: &presentation) : nil
            result.append(Slot(start: time, clip: clip, voice: voice,
                               category: Slot.Category(catalogKey: kind), bed: bed, context: context))
            time += clip.duration
            run = kind == previous ? run + 1 : 1
            previous = kind
            ended[kind] = time
        }
        var closing = RandomStream(state: seed ^ 67890)
        addClosingVoices(to: &result, rotation: &rotation, random: &closing)
        return result
    }

    private func addClosingVoices(to slots: inout [Slot], rotation: inout VoiceRotation, random: inout RandomStream) {
        for index in slots.indices {
            let slot = slots[index]
            guard settings.overlayCategories.contains(slot.category.catalogKey),
                  let window = slot.clip.outro else { continue }
            let next = index + 1 < slots.count ? slots[index + 1].category : nil
            let lead = next.map { "before:" + $0.catalogKey } ?? ""
            let specific = voices["outro:" + slot.clip.alias, default: []]
            let ordinary = specific + voices["outro", default: []]
            let groups = lead.isEmpty ? [(ordinary, settings.outroPercent)] : [
                (voices[lead, default: []], settings.leadPercent),
                (ordinary, settings.outroPercent),
            ]
            for (pool, chance) in groups {
                let candidates = pool.filter { voice in
                    let start = window.upperBound - voice.duration
                    let introEnd = (slot.clip.intro?.lowerBound ?? 0) + (slot.voice?.duration ?? 0)
                    return start >= max(window.lowerBound, introEnd) && slot.start + window.upperBound <= 86400
                }
                guard !candidates.isEmpty else { continue }
                if random.draw(100) < chance {
                    slots[index].closingVoice = rotation.pick(candidates, random: &random)
                }
                break
            }
        }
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
        for day in first ..< last {
            let midnight = Date(timeIntervalSince1970: Double(day) * 86400)
            for slot in schedule(day) {
                let start = midnight.addingTimeInterval(slot.start)
                let duration = min(slot.clip.duration, 86400 - slot.start)
                guard start < interval.end, start.addingTimeInterval(duration) > interval.start else { continue }
                let prefix = start < interval.start ? "yesterday " : ""
                var lines = slot.spokenParts.compactMap { part -> String? in
                    guard part.offset + part.clip.duration <= duration else { return nil }
                    let time = clock.string(from: start.addingTimeInterval(part.offset))
                    var suffix = ""
                    if part.clip.url == slot.voice?.url, let marker = slot.clip.intro?.upperBound {
                        let over = part.offset + part.clip.duration - marker
                        if over > 0 {
                            suffix = " (+" + String(Int(ceil(over))) + "s past cue)"
                        }
                    }
                    return "\(time)  DJ · \(part.clip.guideName)" + suffix
                }
                if let bed = slot.bed {
                    lines.append(clock.string(from: start) + "  Music Bed · " + bed.guideName)
                }
                let overlay = lines.isEmpty ? nil : lines.joined(separator: "\n    ")
                let reference = max(0, interval.start.timeIntervalSince(start))
                let currentChapter = slot.clip.chapter(at: reference)
                let rowStart = start.addingTimeInterval(max(0, (currentChapter?.start ?? 0) - slot.clip.sourceStart))
                let label = currentChapter?.label ?? slot.guideLabel
                rows.append(GuideEntry(id: rowStart, main: prefix + clock.string(from: rowStart) + "  " + label,
                                       overlay: overlay))
                let sourceStart = slot.clip.sourceStart
                for chapter in slot.clip.chapters where chapter.start > sourceStart + reference
                    && chapter.start - sourceStart < duration {
                    let chapterStart = start.addingTimeInterval(chapter.start - sourceStart)
                    guard chapterStart < interval.end else { break }
                    let chapterPrefix = chapterStart < interval.start ? "yesterday " : ""
                    rows.append(GuideEntry(id: chapterStart, main: chapterPrefix
                            + clock.string(from: chapterStart) + "  " + chapter.label, overlay: nil))
                }
            }
        }
        return rows
    }
}
