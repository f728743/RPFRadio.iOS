import Foundation
import XCTest
#if SWIFT_PACKAGE
    @testable import RadioSchedule
#else
    @testable import RPFRadio_iOS
#endif

final class CoverageTests: XCTestCase {
    let firstDay = 20791 // Start of the reference period (December 4, 2026 UTC).

    func testRotationPrefersFitThenUsesEveryEligibleVoice() {
        let options = [5.0, 3.0, 11.0].map {
            Clip(url: URL(fileURLWithPath: "/voice/\($0)"), title: "", duration: $0, intro: nil, alias: "")
        }
        var rotation = VoiceRotation()
        var rng = RandomStream(state: 1)
        let picks = (0 ..< 6).compactMap { _ in rotation.pick(options, preferredLength: 5, random: &rng)?.duration }
        XCTAssertEqual(Set(picks.prefix(3)), [5, 3, 11])
        XCTAssertEqual(Set(picks.suffix(3)), [5, 3, 11])
        XCTAssertEqual(picks[2], 11)
    }

    func testEveryStationUsesItsMusicBeds() async throws {
        guard let path = ProcessInfo.processInfo.environment["RPF_LIBRARY"] else { throw XCTSkip("Set RPF_LIBRARY") }
        let stations = try await Library.load(URL(fileURLWithPath: path))
        var count = 0
        for (name, station) in stations {
            guard let beds = station.voices["bed"], !beds.isEmpty else { continue }
            count += 1
            var missing = Set(beds.map(\.url))
            for day in firstDay ..< firstDay + 30 {
                for slot in station.schedule(name: name, day: day) {
                    if let bed = slot.bed {
                        XCTAssertTrue(slot.clip.acceptsBed, name)
                        missing.remove(bed.url)
                    }
                }
                if missing.isEmpty {
                    break
                }
            }
            XCTAssertTrue(missing.isEmpty, "\(name) missing beds: \(missing)")
        }
        XCTAssertEqual(count, 16)
    }

    func testBackCountryMonth() async throws {
        guard let path = ProcessInfo.processInfo.environment["RPF_LIBRARY"] else { throw XCTSkip("Set RPF_LIBRARY") }
        let root = URL(fileURLWithPath: path)
        let name = "Back Country Radio"
        let stations = try await Library.load(root)
        let station = try XCTUnwrap(stations[name])
        var seen = Set<String>()
        var firstDaySeen = Set<String>()
        for day in firstDay ..< firstDay + 30 {
            let slots = station.schedule(name: name, day: day)
            for slot in slots {
                let clips = [slot.clip, slot.voice, slot.closingVoice, slot.bed].compactMap(\.self)
                seen.formUnion(clips.compactMap(\.relativePath))
                var end = 0.0
                for part in slot.spokenParts {
                    XCTAssertGreaterThanOrEqual(part.offset, end - 0.000001)
                    end = part.offset + part.clip.duration
                    XCTAssertLessThanOrEqual(end, min(slot.clip.duration, 86400 - slot.start) + 0.000001)
                }
                if slot.bed != nil {
                    XCTAssertTrue(slot.clip.acceptsBed)
                }
                if let context = slot.context {
                    let announcements = StationContext.announcements(
                        at: Date(timeIntervalSince1970: Double(day) * 86400 + slot.start),
                        zone: station.zone,
                        settings: station.settings,
                    )
                    XCTAssertTrue(announcements
                        .contains {
                            $0.context == context && station.voices[$0.key]?
                                .contains(where: { $0.url == slot.clip.url }) == true
                        })
                }
            }
            if day == firstDay {
                firstDaySeen = seen
                var utc = Calendar(identifier: .gregorian)
                utc.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
                let guide = GuideEntry
                    .entries(for: Date(timeIntervalSince1970: Double(day) * 86400), calendar: utc) { _ in slots }
                print(guide.prefix(12).map(\.text).joined(separator: "\n"))
            }
        }
        var groups: [String: Set<String>] = [:]
        for (pool, clips) in station.pools.merging(station.voices, uniquingKeysWith: +) {
            let prefix = String(pool.prefix { $0 != ":" })
            for clip in clips {
                if let path = clip.relativePath, path.hasPrefix("core.radiostation.back_country_radio/") {
                    groups[prefix, default: []].insert(path)
                }
            }
        }
        XCTAssertEqual(groups.values.reduce(into: Set<String>()) { $0.formUnion($1) }.count, 233)
        for key in groups.keys.sorted() {
            let files = try XCTUnwrap(groups[key])
            let dayCount = files.intersection(firstDaySeen).count
            let monthCount = files.intersection(seen).count
            print("COVERAGE | \(key) | \(files.count) | \(dayCount) | \(monthCount) |")
            for missing in files.subtracting(seen).sorted() {
                print("MISSING \(key) \(missing)")
            }
        }
        XCTAssertFalse(groups.isEmpty)
        for key in groups.keys {
            let files = try XCTUnwrap(groups[key])
            XCTAssertFalse(files.isEmpty)
            XCTAssertTrue(files.isSubset(of: seen), key)
        }
    }
}
