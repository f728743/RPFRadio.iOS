import Foundation
import XCTest
#if SWIFT_PACKAGE
    @testable import RadioSchedule
#else
    @testable import RPFRadio_iOS
#endif

final class WKTTTests: XCTestCase {
    func testWKTTCompletesAllFourEpisodesBeforeRepeating() async throws {
        guard let path = ProcessInfo.processInfo.environment["RPF_LIBRARY"] else { throw XCTSkip("Set RPF_LIBRARY") }
        let stations = try await Library.load(URL(fileURLWithPath: path))
        let name = "WKTT Talk Radio"
        let radio = try XCTUnwrap(stations[name])
        let episodes = ["FD79E36E", "B90D8504", "DF102503", "41D8A917"]
        let parts = try episodes.map { try XCTUnwrap(radio.pools[$0]) }
        XCTAssertEqual(parts.map(\.count), [8, 2, 6, 2])
        let slots = radio.schedule(name: name, day: 20791)
        let shows = slots.filter { episodes.contains($0.category.catalogKey) }
        let cycle = parts.flatMap(\.self).map(\.url)
        XCTAssertGreaterThan(shows.count, cycle.count)
        for (index, slot) in shows.enumerated() {
            XCTAssertEqual(slot.clip.url, cycle[index % cycle.count])
        }

        // Include both Hit the Bricks intros/outros and the ad breaks inside each episode.
        var expected: [String] = []
        let breaks = ["F0D8C562", "30E5299E", "CE79C365", "C1006F1E"]
        for (index, episode) in episodes.enumerated() {
            if index == 1 {
                expected.append("6ECCBD4A")
            }
            if index == 3 {
                expected.append("734A206C")
            }
            for part in parts[index].indices {
                if part > 0 {
                    expected.append(breaks[index])
                }
                expected.append(episode)
            }
            if index == 1 {
                expected.append("6B80E477")
            }
            if index == 3 {
                expected.append("70F6285A")
            }
        }
        let relevant = Set(expected)
        let categories = slots.drop(while: { $0.category.catalogKey != episodes[0] })
            .map(\.category.catalogKey).filter { relevant.contains($0) }
        XCTAssertEqual(Array(categories.prefix(expected.count)), expected)
    }

    func testWipeAirsCompleteEpisodesWithInternalBreaks() async throws {
        guard let path = ProcessInfo.processInfo.environment["RPF_LIBRARY"] else { throw XCTSkip("Set RPF_LIBRARY") }
        let stations = try await Library.load(URL(fileURLWithPath: path))
        let name = "The Wipe Talk Radio"
        guard let station = stations[name] else { throw XCTSkip("Use the updated GTA VI export") }
        let episodes = try XCTUnwrap(station.rules?.sequential)
        let parts = try episodes.map { try XCTUnwrap(station.pools[$0]) }
        XCTAssertEqual(parts.count, 11)
        XCTAssertEqual(parts.map(\.count).reduce(0, +), 28)
        XCTAssertNil(station.pools["news"])
        let slots = station.schedule(name: name, day: 20791)
        var heard = Set<String>()
        var index = 0
        while index < slots.count {
            let category = slots[index].category.catalogKey
            guard episodes.contains(category) else {
                index += 1
                continue
            }
            let programme = try XCTUnwrap(station.pools[category])
            for (part, clip) in programme.enumerated() {
                if part > 0 {
                    let beforeBreak = index
                    while index < slots.count, !episodes.contains(slots[index].category.catalogKey) {
                        index += 1
                    }
                    guard index < slots.count else { break }
                    XCTAssertGreaterThan(index, beforeBreak, category)
                }
                XCTAssertEqual(slots[index].category.catalogKey, category)
                XCTAssertEqual(slots[index].clip.url, clip.url)
                index += 1
                if part == programme.count - 1 {
                    heard.insert(category)
                }
            }
        }
        XCTAssertEqual(heard, episodes)
    }
}
