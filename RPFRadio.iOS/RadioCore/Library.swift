import Foundation

nonisolated struct BroadcastSettings: Sendable {
    var overlayCategories: Set<CategoryID>
    var announcementCategories: Set<CategoryID>
    var adGap: Double
    var introPercent: Int
    var outroPercent: Int
    var leadPercent: Int
    var announcementEvery: Int
    var announcementGap: Double
    var weatherSeconds: Double
    var badWeatherEvery: Int
    var periods: [String: Int]

    static let standard = Self(
        overlayCategories: ["music"],
        announcementCategories: ["dj_banter"],
        adGap: 1200,
        introPercent: 50,
        outroPercent: 35,
        leadPercent: 70,
        announcementEvery: 3,
        announcementGap: 1800,
        weatherSeconds: 21600,
        badWeatherEvery: 3,
        periods: ["morning": 5, "afternoon": 12, "evening": 18, "night": 22],
    )

    struct Overrides: Decodable {
        var overlayCategories: Set<CategoryID>?
        var announcementCategories: Set<CategoryID>?
        var adGap: Double?
        var introPercent: Int?
        var outroPercent: Int?
        var leadPercent: Int?
        var announcementEvery: Int?
        var announcementGap: Double?
        var weatherSeconds: Double?
        var badWeatherEvery: Int?
        var periods: [String: Int]?
    }

    func applying(_ values: Overrides?) -> Self {
        guard let values else { return self }
        var result = self
        result.overlayCategories = values.overlayCategories ?? overlayCategories
        result.announcementCategories = values.announcementCategories ?? announcementCategories
        result.adGap = values.adGap ?? adGap
        result.introPercent = values.introPercent ?? introPercent
        result.outroPercent = values.outroPercent ?? outroPercent
        result.leadPercent = values.leadPercent ?? leadPercent
        result.announcementEvery = values.announcementEvery ?? announcementEvery
        result.announcementGap = values.announcementGap ?? announcementGap
        result.weatherSeconds = values.weatherSeconds ?? weatherSeconds
        result.badWeatherEvery = values.badWeatherEvery ?? badWeatherEvery
        result.periods = values.periods ?? periods
        return result
    }
}

nonisolated struct Library: Decodable {
    struct Track: Decodable {
        let path: String
        let duration: Double
        let title, alias, guideName: String?
        let intro, outro: [Double]?
        let bed: Bool?
        let start: Double?
        let linked: [String]?
        let chapters: [Clip.Chapter]?

        func clip(root: URL) throws -> Clip {
            guard !path.isEmpty, !path.hasPrefix("/"), !path.split(separator: "/").contains(".."),
                  duration >= 0.001, (start ?? 0) >= 0 else { throw Library.invalid(path) }
            func window(_ pair: [Double]?) throws -> Range<Double>? {
                guard let pair else { return nil }
                guard pair.count == 2, pair[0] >= 0, pair[0] < pair[1], pair[1] <= duration else {
                    throw Library.invalid(path)
                }
                return pair[0] ..< pair[1]
            }
            let offset = start ?? 0
            let chapters = chapters ?? []
            guard chapters.allSatisfy({ $0.start.isFinite && $0.start >= 0 }),
                  zip(chapters, chapters.dropFirst()).allSatisfy({ $0.start < $1.start })
            else { throw Library.invalid(path + " / chapters") }
            let url = root.appendingPathComponent(path)
            return try Clip(url: url, title: title ?? url.deletingPathExtension().lastPathComponent,
                            duration: duration, intro: window(intro), alias: alias ?? "", relativePath: path,
                            guideLabel: guideName, outro: window(outro), acceptsBed: bed ?? false,
                            sourceStart: offset,
                            linked: Set(linked ?? []), chapters: chapters)
        }
    }

    struct Definition: Decodable {
        let name: String
        let kind, programmeType: String?
        let playlist: Playlist
    }

    enum Pool: Decodable {
        case list(String)
        case tracks([String])

        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if let name = try? value.decode(String.self) {
                self = .list(name)
            } else {
                self = try .tracks(value.decode([String].self))
            }
        }
    }

    struct Playlist: Decodable {
        let pools: [CategoryID: Pool]?
        let voices: [String: [String]]?
        let shuffle: CategoryID?
        let onDemand: CategoryID?
        let settings: BroadcastSettings.Overrides?
        let rules: ProgrammeRules?
        let graph: FragmentGraph?
    }

    let version: Int
    let title, timeZone: String
    let settings: BroadcastSettings.Overrides?
    let stations: [Definition]
    let tracks: [String: Track]
    let lists: [String: [String]]?

    static func invalid(_ key: String) -> NSError {
        NSError(domain: "RPFRadio", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid rpf_radio.json · " + key])
    }

    static func load(_ root: URL) async throws -> [String: Station] {
        let file = root.appendingPathComponent("rpf_radio.json")
        let data: Data
        if file.isFileURL {
            data = try Data(contentsOf: file)
        } else {
            let response = try await URLSession.shared.data(from: file)
            guard (response.1 as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            data = response.0
        }
        let library = try JSONDecoder().decode(Self.self, from: data)
        guard library.version == 1, let zone = TimeZone(identifier: library.timeZone) else {
            throw invalid("version / timeZone")
        }
        let clips = try library.tracks.mapValues { try $0.clip(root: root) }
        func resolve(_ ids: [String]) throws -> [Clip] {
            try ids.map { id in
                guard let clip = clips[id] else { throw invalid(id) }
                return clip
            }
        }
        var result: [String: Station] = [:]
        for definition in library.stations {
            let name = definition.name
            let playlist = definition.playlist
            guard result[name] == nil else { throw invalid(name) }
            var station = Station()
            station.name = name
            let inferredKind: Station.Kind = playlist.onDemand == nil ? .radio : .podcast
            station.kind = definition.kind.flatMap(Station.Kind.init(rawValue:)) ?? inferredKind
            station.programmeType = definition.programmeType.flatMap(Station.ProgrammeType.init(rawValue:))
            station.collection = library.title
            station.zone = zone
            station.settings = .standard.applying(library.settings).applying(playlist.settings)
            let settings = station.settings
            guard settings.announcementEvery > 0, settings.weatherSeconds >= 1, settings.badWeatherEvery > 0,
                  [settings.introPercent, settings.outroPercent, settings.leadPercent]
                      .allSatisfy({ (0 ... 100).contains($0) }),
                  !settings.periods.isEmpty,
                  settings.periods.values.allSatisfy({ (0 ... 23).contains($0) }) else { throw invalid(name) }
            let modes = [
                playlist.graph != nil, playlist.rules != nil, playlist.shuffle != nil, playlist.onDemand != nil,
            ]
            guard modes.filter(\.self).count == 1 else { throw invalid(name) }
            if let graph = playlist.graph {
                station.program = try graph.compile(clips: clips, lists: library.lists ?? [:])
            } else {
                station.rules = playlist.rules
                station.shuffle = playlist.onDemand ?? playlist.shuffle ?? playlist.rules?.fallback ?? "music"
                station.pools = try (playlist.pools ?? [:]).mapValues { pool in
                    switch pool {
                    case let .tracks(ids): return try resolve(ids)
                    case let .list(key):
                        guard let ids = library.lists?[key] else { throw invalid(key) }
                        return try resolve(ids)
                    }
                }
                station.voices = try (playlist.voices ?? [:]).mapValues(resolve)
                for row in station.rules?.table.values.flatMap(\.self) ?? [] {
                    guard station.pools[row.category]?.isEmpty == false
                    else { throw invalid(name + " / " + row.category) }
                }
                guard let primary = station.pools[station.shuffle], !primary.isEmpty else { throw invalid(name) }
                if playlist.onDemand != nil {
                    station.episodes = primary
                }
            }
            result[name] = station
        }
        return result
    }
}
