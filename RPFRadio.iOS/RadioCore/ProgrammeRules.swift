import Foundation

typealias CategoryID = String

nonisolated struct ProgrammeRules: Decodable, Sendable {
    struct Transition: Decodable, Sendable {
        let category: CategoryID
        let factors: [Factor]

        enum CodingKeys: String, CodingKey {
            case category = "to"
            case factors = "weights"
        }
    }

    enum Factor: Decodable, Sendable {
        case constant(Double)
        case sequenceEnd(CategoryID, finished: Double, continuing: Double)
        case count(CategoryID, [Double])
        case curve(String, CategoryID, [[Double]])

        init(from decoder: Decoder) throws {
            if let number = try? decoder.singleValueContainer().decode(Double.self) {
                self = .constant(number)
                return
            }
            var fields = try decoder.unkeyedContainer()
            let kind = try fields.decode(String.self)
            let category = try fields.decode(CategoryID.self)
            if kind == "sequenceEnd" {
                var weights = try fields.nestedUnkeyedContainer()
                self = try .sequenceEnd(category, finished: weights.decode(Double.self),
                                        continuing: weights.decode(Double.self))
                guard weights.isAtEnd else {
                    throw DecodingError.dataCorruptedError(in: weights, debugDescription: "Expected two weights")
                }
            } else if kind == "runLength" {
                self = try .count(category, fields.decode([Double].self))
            } else {
                self = try .curve(kind, category, fields.decode([[Double]].self))
            }
        }

        func value(previous: CategoryID, run: Int, time: Double, hour: Double, ended: [CategoryID: Double],
                   rotation: ClipRotation) -> Double {
            switch self {
            case let .constant(number): return number
            case let .sequenceEnd(category, finished, continuing):
                return rotation.finished(category) ? finished : continuing
            case let .count(category, weights):
                guard !weights.isEmpty else { return 0 }
                let index = category == previous ? max(0, run - 1) : 0
                return weights[min(index, weights.count - 1)]
            case let .curve(kind, category, points):
                guard kind == "secondsSince" || kind == "hour", let first = points.first,
                      first.count == 2 else { return 0 }
                let position = kind == "hour" ? hour : time - (ended[category] ?? 0)
                var left = first
                for right in points.dropFirst() where right.count == 2 {
                    if position < right[0] {
                        guard position > left[0] else { return left[1] }
                        return left[1] + (right[1] - left[1]) * (position - left[0]) / (right[0] - left[0])
                    }
                    left = right
                }
                return left[1]
            }
        }
    }

    struct SequentialDayRotation: Decodable, Sendable {
        let anchorDay: Int
        let step: Int

        func firstIndex(day: Int, poolSize: Int) -> Int {
            let days = day % poolSize - anchorDay % poolSize
            let offset = days * (step % poolSize)
            return ((offset % poolSize) + poolSize) % poolSize
        }
    }

    let fallback: CategoryID?
    let table: [CategoryID: [Transition]]
    let history: [CategoryID: Int]
    let sequential: Set<CategoryID>?
    let sequentialDayRotation: [CategoryID: SequentialDayRotation]?

    private func leadsToAdvert(_ category: CategoryID) -> Bool {
        guard category != "advert", let successors = table[category], successors.count == 1,
              let transition = successors.first, transition.category == "advert"
        else { return false }
        return transition.factors.allSatisfy {
            if case let .constant(weight) = $0 { return weight > 0 }
            return false
        }
    }

    func choose(after last: (category: CategoryID, run: Int), time: Double, hour: Double,
                ended: [CategoryID: Double], rotation: ClipRotation, pools: [CategoryID: [Clip]],
                adGap: Double, random: inout RandomStream) -> CategoryID {
        let (previous, run) = last
        let adBreakAllowed = ended["advert"].map { time - $0 >= adGap } ?? true
        for key in [previous, "first"] {
            var choices: [(category: CategoryID, upper: Double)] = []
            var sum = 0.0
            for row in table[key] ?? [] {
                guard let pool = pools[row.category], !pool.isEmpty else { continue }
                if row.category == "advert", previous != "advert", !adBreakAllowed {
                    continue
                }
                // A lead-in commits to a new break. Apply the cooldown before drawing it,
                // and leave time for the ad to start before the daily schedule resets.
                if leadsToAdvert(row.category) {
                    guard adBreakAllowed, pools["advert"]?.isEmpty == false,
                          pool.allSatisfy({ time + $0.duration < 86400 })
                    else { continue }
                }
                let weight = row.factors.reduce(1.0) { product, factor in
                    product * max(0, factor.value(previous: previous, run: run, time: time, hour: hour,
                                                  ended: ended, rotation: rotation))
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
        return fallback ?? "music"
    }
}

nonisolated struct ClipRotation {
    private let sequential: Set<CategoryID>
    private let history: [CategoryID: Int]
    private let firstPart: [CategoryID: Int]
    private var nextPart: [CategoryID: Int] = [:]
    private var bags: [CategoryID: [Clip]] = [:]
    private var recent: [CategoryID: [URL]] = [:]

    init(rules: ProgrammeRules?, firstPart: [CategoryID: Int] = [:]) {
        sequential = rules?.sequential ?? []
        history = rules?.history ?? [:]
        self.firstPart = firstPart
    }

    func finished(_ category: CategoryID) -> Bool {
        // A missing cursor means the first part has not aired yet. Zero means it wrapped.
        nextPart[category] == 0
    }

    mutating func nextClip(_ kind: CategoryID, pool: [Clip], previous: URL?, random: inout RandomStream) -> Clip {
        if sequential.contains(kind) {
            let index = nextPart[kind] ?? firstPart[kind] ?? 0
            nextPart[kind] = (index + 1) % pool.count
            return pool[index]
        }
        if history[kind] != nil {
            let excluded = Set(recent[kind] ?? [])
            let available = pool.filter { !excluded.contains($0.url) }
            let choices = available.isEmpty ? pool : available
            return choices[random.draw(choices.count)]
        }
        var bag = bags[kind] ?? pool
        if bag[0].url == previous, bag.allSatisfy({ $0.url == previous }) {
            let alternatives = pool.filter { $0.url != previous }
            if !alternatives.isEmpty {
                // Leave the deferred clip in the bag for the next visit to this pool.
                return alternatives[random.draw(alternatives.count)]
            }
        }
        var index = random.draw(bag.count)
        if bag[index].url == previous,
           let offset = (1..<bag.count).first(where: { bag[(index + $0) % bag.count].url != previous }) {
            index = (index + offset) % bag.count
        }
        let clip = bag.remove(at: index)
        bags[kind] = bag.isEmpty ? nil : bag
        return clip
    }

    mutating func record(_ clip: Clip, in kind: CategoryID, poolSize: Int) {
        guard let depth = history[kind] else { return }
        let limit = min(max(0, depth), poolSize - 1)
        recent[kind] = Array(((recent[kind] ?? []) + [clip.url]).suffix(limit))
    }
}
