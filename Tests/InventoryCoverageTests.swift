import Foundation
import XCTest
#if SWIFT_PACKAGE
    @testable import RadioSchedule
#else
    @testable import RPFRadio_iOS
#endif

final class InventoryCoverageTests: XCTestCase {
    private struct Observations {
        var airings = 0
        var recordings: Set<URL> = []

        mutating func record(_ clip: Clip) {
            airings += 1
            recordings.insert(clip.url)
        }
    }

    private struct Coverage {
        var programme: [String: Observations] = [:]
        var overlay = Observations()
        var bed = Observations()
        var announcement = Observations()

        mutating func record(_ slot: Slot) {
            if slot.context == nil {
                programme[slot.category.catalogKey, default: Observations()].record(slot.clip)
            } else {
                announcement.record(slot.clip)
            }
            if let clip = slot.bed {
                bed.record(clip)
            }
            let duration = min(slot.clip.duration, 86400 - slot.start)
            for part in slot.spokenParts where part.offset + part.clip.duration <= duration {
                overlay.record(part.clip)
            }
        }
    }

    func testInventoryCoverage() async throws {
        guard let path = ProcessInfo.processInfo.environment["RPF_LIBRARY"] else { throw XCTSkip("Set RPF_LIBRARY") }
        let stations = try await Library.load(URL(fileURLWithPath: path))
        XCTAssertFalse(stations.isEmpty)
        let days = 20791 ..< 20821 // December 4 inclusive through January 3 exclusive, UTC.
        var report = [
            "UTC days \(days.lowerBound)..<\(days.upperBound)",
            "Station\tType\tRole\tPool size\tUnique used\tAirings",
        ]
        for (name, station) in stations.sorted(by: { $0.key < $1.key }) {
            guard station.episodes.isEmpty else { continue }
            var coverage = Coverage()
            for day in days {
                for slot in station.schedule(name: name, day: day) {
                    coverage.record(slot)
                }
            }
            XCTAssertFalse(coverage.programme.isEmpty, name)
            report += coverageRows(station: station, name: name, coverage: coverage)
        }
        if let output = ProcessInfo.processInfo.environment["RPF_INVENTORY_OUTPUT"] {
            try (report.joined(separator: "\n") + "\n")
                .write(to: URL(fileURLWithPath: output), atomically: true, encoding: .utf8)
        }
    }

    func testExpandedExportListsSourcesAndPreservesSetOrder() async throws {
        guard let path = ProcessInfo.processInfo.environment["RPF_LIBRARY"] else { throw XCTSkip("Set RPF_LIBRARY") }
        let stations = try await Library.load(URL(fileURLWithPath: path))
        guard stations["The Wipe Talk Radio"] != nil else { throw XCTSkip("Use the updated GTA VI export") }
        let podcasts = stations.filter { !$0.value.episodes.isEmpty }.mapValues { $0.episodes.count }
        XCTAssertEqual(podcasts, [
            "Drunk Kings": 5, "Final Act": 4, "Fuck Marry Murder": 6,
            "The Safe Trap": 3, "Vice City True Stories": 2,
        ])
        XCTAssertEqual(stations["Radio On-U (Tracks)"]?.pools["music"]?.count, 16)
        XCTAssertEqual(stations["The Sniper Of La Perle (Tracks)"]?.pools["music"]?.count, 22)
        XCTAssertEqual(stations["Worldwide FM"]?.pools["music"]?.count, 40)
        XCTAssertEqual(stations["Worldwide FM (Mix)"]?.pools["mix"]?.first?.chapters.count, 41)
        XCTAssertEqual(stations["The Vault Radio"]?.pools["music"]?.first?.chapters.count, 25)
        XCTAssertEqual(stations["Jack of Hearts"]?.pools["set"]?.count, 1)
        XCTAssertEqual(stations["The Vault (Club)"]?.pools["set"]?.count, 1)
        XCTAssertEqual(stations["Clubmixes"]?.pools["set"]?.count, 1)
        let vyb = try XCTUnwrap(stations["VYB"])
        let set = try XCTUnwrap(vyb.pools["set"])
        XCTAssertEqual(set.count, 4)
        XCTAssertEqual(vyb.schedule(name: "VYB", day: 20791).prefix(8).map(\.clip.url),
                       (set + set).map(\.url))
        XCTAssertEqual(stations["Rusty Anchor Jukebox"]?.pools["music"]?.count, 5)
    }

    private func coverageRows(station: Station, name: String, coverage: Coverage) -> [String] {
        var rows: [String] = []
        func row(_ type: String, _ role: String, clips: [Clip],
                 observations: Observations, countsAirings: Bool = true) {
            let paths = Set(clips.map(\.url))
            let used = paths.intersection(observations.recordings).count
            let airings = countsAirings ? String(observations.airings) : "-"
            rows.append("\(name)\t\(type)\t\(role)\t\(paths.count)\t\(used)\t\(airings)")
        }
        var pools = station.pools
        if let program = station.program {
            for (fragment, clips) in program.pools {
                let category = program.graph.fragments[fragment]?.category ?? fragment
                pools[category, default: []].append(contentsOf: clips)
            }
        }
        for (category, clips) in pools.sorted(by: { $0.key < $1.key }) {
            row("programme", category, clips: clips, observations: coverage.programme[category] ?? Observations())
        }
        for (role, clips) in station.voices.sorted(by: { $0.key < $1.key }) {
            switch role {
            case "bed":
                row("voice", role, clips: clips, observations: coverage.bed)
            case let key where key.hasPrefix("period:") || key.hasPrefix("weather:"):
                row("voice", role, clips: clips, observations: coverage.announcement, countsAirings: false)
            default:
                row("voice", role, clips: clips, observations: coverage.overlay, countsAirings: false)
            }
        }
        if let program = station.program {
            let overlays = program.layers.values.flatMap(\.self).flatMap { $0.1.map(\.1) }
            row("graph", "overlay", clips: overlays, observations: coverage.overlay)
        }
        rows.append("\(name)\ttotal\tannouncements\t-\t" +
            "\(coverage.announcement.recordings.count)\t\(coverage.announcement.airings)")
        rows.append("\(name)\ttotal\toverlays\t-\t" +
            "\(coverage.overlay.recordings.count)\t\(coverage.overlay.airings)")
        return rows
    }
}
