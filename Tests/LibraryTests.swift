import Foundation
import XCTest
#if SWIFT_PACKAGE
    @testable import RadioSchedule
#else
    @testable import RPFRadio_iOS
#endif

final class LibraryTests: XCTestCase {
    private func load(_ json: String) async throws -> [String: Station] {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data(json.utf8).write(to: folder.appendingPathComponent("rpf_radio.json"))
        return try await Library.load(folder)
    }

    func testPortableRulesAndIndependentStationOverrides() async throws {
        let stations = try await load(#"""
        {"version":1,"title":"Example","timeZone":"UTC",
         "settings":{"overlayCategories":["songs"],"introPercent":100,"adGap":42},
         "tracks":{"a":{"path":"any folder/01.m4a","duration":300,"intro":[3,7],"alias":"song"},
                   "b":{"path":"other/02.m4a","guideName":"Station ID","duration":8}},
         "lists":{"songs":["a"]},
         "stations":[
           {"name":"A","playlist":{"shuffle":"songs","pools":{"songs":"songs"},"voices":{"intro:song":["b"]}}},
           {"name":"B","playlist":{"settings":{"introPercent":0},
                                  "shuffle":"songs","pools":{"songs":"songs"},"voices":{"intro:song":["b"]}}},
           {"name":"C","playlist":{"graph":{"first":[{"to":"song"}],"fragments":{
             "song":{"lists":["songs"],"next":[{"to":"song"}],"overlays":[{"lists":["songs"],"positions":[0]}]}
           }}}}
         ]}
        """#)
        let enabled = try XCTUnwrap(stations["A"])
        let disabled = try XCTUnwrap(stations["B"])
        XCTAssertEqual(enabled.voices["intro:song"]?.first?.guideName, "Station ID")
        XCTAssertEqual(enabled.pools["songs"]?.first?.guideName, "01.m4a")
        XCTAssertEqual(disabled.settings.adGap, 42)
        XCTAssertEqual(enabled.schedule(name: "A", day: 0).first?.voice?.relativePath, "other/02.m4a")
        XCTAssertNil(disabled.schedule(name: "B", day: 0).first?.voice)
        let graph = try XCTUnwrap(stations["C"])
        XCTAssertEqual(graph.schedule(name: "C", day: 0).first?.spokenParts.first?.offset, 0)
    }

    func testRejectsPathsOutsideLibrary() async {
        do {
            _ =
                try await load(
                    #"""
                    {
                      "version": 1,
                      "title": "X",
                      "timeZone": "UTC",
                      "tracks": {
                        "x": {
                          "path": "../x",
                          "duration": 1
                        }
                      },
                      "stations": []
                    }
                    """#,
                )
            XCTFail("Expected invalid path")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("../x"))
        }
    }
}
