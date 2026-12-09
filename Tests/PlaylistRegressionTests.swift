import CryptoKit
import Foundation
import XCTest
#if SWIFT_PACKAGE
    @testable import RadioSchedule
#else
    @testable import RPFRadio_iOS
#endif

final class PlaylistRegressionTests: XCTestCase {
    private let day = 20791 // 4 December 2026 UTC.

    func testConfiguredPlaylistMatchesReference() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = #"""
        {
          "version":1,"title":"Fixture","timeZone":"America/New_York",
          "settings":{"introPercent":100,"outroPercent":100,"leadPercent":100,
                      "announcementEvery":1,"announcementGap":0},
          "tracks":{
            "song":{"path":"song.m4a","duration":180,"intro":[3,7],"outro":[165,178]},
            "intro":{"path":"intro.m4a","duration":9},
            "outro":{"path":"outro.m4a","duration":4},
            "lead":{"path":"lead.m4a","duration":5},
            "spot":{"path":"spot.m4a","duration":25},
            "banter":{"path":"banter.m4a","duration":12,"bed":true},
            "weather":{"path":"weather.m4a","duration":8},
            "bed":{"path":"bed.m4a","duration":20}
          },
          "stations":[{
            "name":"Test FM","playlist":{
              "pools":{"music":["song"],"advert":["spot"],"dj_banter":["banter"]},
              "voices":{"intro":["intro"],"outro":["outro"],"before:advert":["lead"],"bed":["bed"],
                        "weather:bad":["weather"]},
              "rules":{"table":{
                "first":[{"to":"music","weights":[1]}],
                "music":[{"to":"advert","weights":[1]},{"to":"dj_banter","weights":[1]}],
                "advert":[{"to":"dj_banter","weights":[1]}],
                "dj_banter":[{"to":"music","weights":[1]}]
              },"history":{}}
            }
          }]
        }
        """#
        try Data(fixture.utf8).write(to: folder.appendingPathComponent("rpf_radio.json"))
        let stations = try await Library.load(folder)
        let slots = try XCTUnwrap(stations["Test FM"]).schedule(name: "Test FM", day: day)
        XCTAssertTrue(slots.contains { $0.context == .weather })
        XCTAssertTrue(slots.contains { $0.bed != nil })
        XCTAssertTrue(slots.contains { $0.closingVoice?.relativePath == "lead.m4a" })
        XCTAssertEqual(fingerprint(slots), "d00efa49b827dbfab6ccd4e597bee69d069a8c0bdfa4fd2bb63c02d77c81d1e4")
    }

    func testNamedExportMatchesReference() async throws {
        guard let path = ProcessInfo.processInfo.environment["RPF_LIBRARY"] else {
            throw XCTSkip("Set RPF_LIBRARY to the reference GTA VI export")
        }
        let stations = try await Library.load(URL(fileURLWithPath: path))
        let reference: String
        let hasDailyRapShowRotation = stations["Vice City Rap Radio"]?.rules?.sequentialDayRotation?["segment"] != nil
        switch (stations.count, stations["Flash FM"]?.pools["ident"]?.count, hasDailyRapShowRotation) {
        case (24, nil, false):
            reference = "685d3f9313d7291a01217c10229c00155108f5ac51fdcec5ae9c16957f5b1e3c"
        case (38, nil, false):
            reference = "cba8f67c2690b50be4ec0becc40779bf35542cff2d935ad61b3d2cd6de46267e"
        case (38, 33, false):
            reference = "4570dfe48bf03b4153eb103a61db0d03c841bbfb02c3c85275ffefd14d75750d"
        case (38, 33, true):
            reference = "92517d9ecd4a5fc519e505e8618615b7107a24c2b4fe1f74f42c1e98c625450b"
        default:
            XCTFail("Unexpected GTA VI reference catalogue")
            return
        }
        let rows = stations.keys.sorted().map { name in
            name + "|" + fingerprint(stations[name]?.schedule(name: name, day: day) ?? [])
        }
        XCTAssertEqual(
            digest(rows.joined(separator: "\n")),
            reference,
        )
    }

    private func fingerprint(_ slots: [Slot]) -> String {
        func milliseconds(_ seconds: Double) -> String {
            String(Int64((seconds * 1000).rounded()))
        }
        let rows = slots.map { slot in
            let voices = slot.spokenParts.map { part in
                [part.clip.relativePath ?? "", milliseconds(part.offset), milliseconds(part.clip.duration)]
                    .joined(separator: "|")
            }
            return [
                milliseconds(slot.start), slot.category.catalogKey,
                slot.clip.relativePath ?? "", milliseconds(slot.clip.sourceStart), milliseconds(slot.clip.duration),
                slot.context?.rawValue ?? "", slot.bed?.relativePath ?? "",
                milliseconds(slot.bed?.duration ?? 0),
            ].joined(separator: "|") + "|" + voices.joined(separator: "|")
        }
        return digest(rows.joined(separator: "\n"))
    }

    private func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
