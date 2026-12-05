import Foundation
import XCTest
@testable import RadioSchedule

final class CoverageTests: XCTestCase {
    let firstDay = 20_791 // 4 декабря 2026 UTC — начало контрольного периода.

    func testRotationPrefersFitThenUsesEveryEligibleVoice() {
        let options = [5.0, 3.0, 11.0].map {
            Clip(url: URL(fileURLWithPath: "/voice/\($0)"), title: "", duration: $0, intro: nil, alias: "")
        }
        var rotation = VoiceRotation()
        var rng = RandomStream(state: 1)
        let picks = (0..<6).compactMap { _ in rotation.pick(options, preferredLength: 5, random: &rng)?.duration }
        XCTAssertEqual(Set(picks.prefix(3)), [5, 3, 11])
        XCTAssertEqual(Set(picks.suffix(3)), [5, 3, 11])
        XCTAssertEqual(picks[2], 11)
    }

    func testBackCountryMonth() async throws {
        guard let path = ProcessInfo.processInfo.environment["RPF_LIBRARY"] else { throw XCTSkip("Set RPF_LIBRARY") }
        let root = URL(fileURLWithPath: path)
        let name = "Back Country Radio"
        let stations = try await Library.load(root)
        let station = try XCTUnwrap(stations[name])
        let manifest = try JSONDecoder().decode(Library.Manifest.self, from: Data(contentsOf: root.appendingPathComponent("export_manifest.json")))
        let catalog = try JSONDecoder().decode(Library.Catalog.self, from: Data(contentsOf: root.appendingPathComponent("metadata/catalog.json")))
        var seen = Set<String>()
        var firstDaySeen = Set<String>()
        for day in firstDay..<firstDay + 30 {
            let slots = station.schedule(name: name, day: day)
            for slot in slots {
                let clips = [slot.clip, slot.voice, slot.closingVoice, slot.bed].compactMap { $0 }
                seen.formUnion(clips.compactMap(\.relativePath))
                var end = 0.0
                for part in slot.spokenParts {
                    XCTAssertGreaterThanOrEqual(part.offset, end - 0.000001)
                    end = part.offset + part.clip.duration
                    XCTAssertLessThanOrEqual(end, min(slot.clip.duration, 86400 - slot.start) + 0.000001)
                }
                if slot.bed != nil { XCTAssertTrue(slot.clip.acceptsBed) }
                if let context = slot.context {
                    let announcements = StationContext.announcements(at: Date(timeIntervalSince1970: Double(day)*86400 + slot.start))
                    XCTAssertTrue(announcements.contains { $0.context == context && station.voices[$0.key]?.contains(where: { $0.url == slot.clip.url }) == true })
                }
            }
            if day == firstDay {
                firstDaySeen = seen
                var utc = Calendar(identifier: .gregorian)
                utc.timeZone = TimeZone(secondsFromGMT: 0)!
                let guide = GuideEntry.entries(for: Date(timeIntervalSince1970: Double(day)*86400), calendar: utc) { _ in slots }
                print(guide.prefix(12).map(\.text).joined(separator: "\n"))
            }
        }
        var groups: [String: Set<String>] = [:]
        for (id, file) in manifest.items where file.status == "exported" {
            guard let path = file.relative_file, path.hasPrefix("core.radiostation.back_country_radio/") else { continue }
            let category = catalog.streams[id]?.memberships.first { $0.station == name }?.category ?? "unknown"
            let key = file.wave_name?.hasPrefix("dj_weather_") == true ? "dj_weather" :
                file.wave_name?.hasPrefix("dj_tod_") == true ? "dj_tod" : category
            groups[key, default: []].insert(path)
        }
        for key in groups.keys.sorted() {
            let files = groups[key]!
            print("COVERAGE | \(key) | \(files.count) | \(files.intersection(firstDaySeen).count) | \(files.intersection(seen).count) |")
            for missing in files.subtracting(seen).sorted() { print("MISSING \(key) \(missing)") }
        }
        XCTAssertFalse(groups.isEmpty)
        for key in groups.keys {
            let files = try XCTUnwrap(groups[key])
            XCTAssertFalse(files.isEmpty)
            XCTAssertTrue(files.isSubset(of: seen), key)
        }
    }
}
