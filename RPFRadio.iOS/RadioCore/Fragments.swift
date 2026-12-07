import Foundation

nonisolated struct FragmentGraph: Decodable, Sendable {
    struct Edge: Decodable, Sendable {
        let destination: String

        enum CodingKeys: String, CodingKey {
            case destination = "to"
            case probability, option
        }

        let probability: Double?
        let option: String?
    }

    struct Overlay: Decodable, Sendable {
        let lists: [String]
        let linked: Bool?
        let probability: Double?
        let before: String?
        let minutes: [Int]?
        let positions: [Double]
    }

    struct Fragment: Decodable, Sendable {
        let track: String?
        let lists: [String]?
        let next: [Edge]
        let overlays: [Overlay]?
        let category: String?
    }

    let first: [Edge]
    let fragments: [String: Fragment]
    let options: [String]?
    let alternateSeconds: Double?

    func compile(clips: [String: Clip], lists: [String: [String]]) throws -> FragmentProgram {
        func resolve(_ names: [String]) throws -> [(String, Clip)] {
            try names.flatMap { name -> [(String, Clip)] in
                guard let ids = lists[name] else { throw Library.invalid(name) }
                return try ids.map { id in
                    guard let clip = clips[id] else { throw Library.invalid(id) }
                    return (id, clip)
                }
            }
        }
        guard !first.isEmpty, (alternateSeconds ?? 1) >= 1 else { throw Library.invalid("first / alternateSeconds") }
        for edge in first + fragments.values.flatMap(\.next) {
            guard fragments[edge.destination] != nil,
                  (0 ... 1).contains(edge.probability ?? 1) else { throw Library.invalid(edge.destination) }
        }
        var program = FragmentProgram(graph: self)
        for (id, fragment) in fragments {
            var pool = try resolve(fragment.lists ?? []).map(\.1)
            if let track = fragment.track {
                guard let clip = clips[track] else { throw Library.invalid(track) }
                pool = [clip]
            }
            guard !pool.isEmpty, !fragment.next.isEmpty else { throw Library.invalid(id) }
            program.pools[id] = pool
            for overlay in fragment.overlays ?? [] {
                guard overlay.minutes == nil || overlay.minutes?.count == 2,
                      overlay.positions.allSatisfy({ (0 ... 1).contains($0) }),
                      (0 ... 1).contains(overlay.probability ?? 1) else { throw Library.invalid(id) }
                try program.layers[id, default: []].append((overlay, resolve(overlay.lists)))
            }
        }
        return program
    }
}

nonisolated struct FragmentProgram: Sendable {
    let graph: FragmentGraph
    var pools: [String: [Clip]] = [:]
    var layers: [String: [(FragmentGraph.Overlay, [(String, Clip)])]] = [:]

    func schedule(day: Int, zone: TimeZone, random: inout RandomStream) -> [Slot] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        var rotation = VoiceRotation()
        var voices = VoiceRotation()
        var result: [Slot] = []
        var time = 0.0
        var edges = graph.first
        func option(at time: Double) -> String? {
            guard let options = graph.options, !options.isEmpty else { return nil }
            let index = Int(time / (graph.alternateSeconds ?? 86400)) % options.count
            return options[index]
        }
        func choose(_ edges: [FragmentGraph.Edge], at time: Double) -> String {
            let active = option(at: time)
            let matching = edges.filter { $0.option == nil || $0.option == active }
            let choices = matching.isEmpty ? edges : matching
            var draw = Double(random.draw(1_000_000)) / 1_000_000
            for edge in choices {
                draw -= edge.probability ?? 1
                if draw < 0 {
                    return edge.destination
                }
            }
            return choices.last!.destination
        }
        var id = choose(edges, at: time)
        while time < 86400 {
            guard let fragment = graph.fragments[id], let pool = pools[id],
                  let clip = rotation.pick(pool, random: &random) else { break }
            edges = fragment.next
            let next = choose(edges, at: time + clip.duration)
            var slot = Slot(start: time, clip: clip, voice: nil, category: .init(catalogKey: fragment.category ?? id))
            let instant = Date(timeIntervalSince1970: Double(day) * 86400 + time)
            let minute = calendar.component(.hour, from: instant) * 60 + calendar.component(.minute, from: instant)
            var occupied = Set<Double>()
            for (rule, candidates) in layers[id] ?? [] {
                if let before = rule.before, before != next {
                    continue
                }
                if let interval = rule.minutes {
                    let startMinute = interval[0], endMinute = interval[1]
                    let matches = startMinute <= endMinute ? (startMinute ... endMinute)
                        .contains(minute) : minute >= startMinute || minute <= endMinute
                    if !matches {
                        continue
                    }
                }
                guard Double(random.draw(1_000_000)) / 1_000_000 < (rule.probability ?? 1) else { continue }
                for position in rule.positions where !occupied.contains(position) {
                    let available = candidates.compactMap { key, voice -> Clip? in
                        if rule.linked == true && !clip.linked.contains(key) {
                            return nil
                        }
                        let start = (clip.duration - voice.duration) * position
                        let end = start + voice.duration
                        guard start >= 0, time + end <= 86400,
                              !slot.layers.contains(where: { start < $0.offset + $0.clip.duration && end > $0.offset })
                        else { return nil }
                        return voice
                    }
                    if let voice = voices.pick(available, random: &random) {
                        slot.layers.append((voice, (clip.duration - voice.duration) * position))
                        occupied.insert(position)
                        break
                    }
                }
            }
            slot.layers.sort { $0.offset < $1.offset }
            result.append(slot)
            time += clip.duration
            id = next
        }
        return result
    }
}
