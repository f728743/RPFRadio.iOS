import Foundation
import XCTest
#if SWIFT_PACKAGE
    @testable import RadioSchedule
#else
    import AVFoundation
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

    func testPodcastOrderAndMixChapters() async throws {
        let stations = try await load(#"""
        {"version":1,"title":"Example","timeZone":"UTC",
         "tracks":{"a":{"path":"episode-a.m4a","duration":180},
                   "b":{"path":"episode-b.m4a","duration":210},
                   "mix":{"path":"mix.m4a","duration":600,"start":5,"chapters":[
                     {"start":0,"trackId":1,"title":"First"},
                     {"start":10,"trackId":2,"title":"Second","artist":"Artist"},
                     {"start":20,"trackId":3}]}},
         "stations":[
           {"name":"Podcast","kind":"podcast","programmeType":"onDemand",
            "playlist":{"onDemand":"episode","pools":{"episode":["b","a"]}}},
           {"name":"Legacy Podcast","playlist":{"onDemand":"episode","pools":{"episode":["b","a"]}}},
           {"name":"Mix FM","kind":"radio","programmeType":"loopedMix",
            "playlist":{"shuffle":"mix","pools":{"mix":["mix"]}}}
         ]}
        """#)
        let podcast = try XCTUnwrap(stations["Podcast"])
        XCTAssertEqual(podcast.kind, .podcast)
        XCTAssertEqual(podcast.programmeType, .onDemand)
        XCTAssertEqual(podcast.episodes.map(\.title), ["episode-b", "episode-a"])
        let legacy = try XCTUnwrap(stations["Legacy Podcast"])
        XCTAssertEqual(legacy.kind, .podcast)
        XCTAssertNil(legacy.programmeType)
        XCTAssertEqual(legacy.episodes.map(\.url), podcast.episodes.map(\.url))
        XCTAssertTrue(podcast.schedule(name: "Podcast", day: 0).isEmpty)
        let mix = try XCTUnwrap(stations["Mix FM"])
        XCTAssertEqual(mix.kind, .radio)
        XCTAssertEqual(mix.programmeType, .loopedMix)
        let slot = try XCTUnwrap(mix.schedule(name: "Mix FM", day: 0).first)
        XCTAssertEqual(slot.clip.chapter(at: 4.99)?.label, "First")
        XCTAssertEqual(slot.clip.chapter(at: 5)?.label, "Artist — Second")
        XCTAssertEqual(slot.clip.chapter(at: 15)?.label, "Track 3")
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let rows = GuideEntry.entries(for: Date(timeIntervalSince1970: 0), calendar: utc) { _ in [slot] }
        XCTAssertEqual(rows.map(\.id.timeIntervalSince1970), [0, 5, 15])
        XCTAssertEqual(rows.map(\.main), ["00:00:00  First", "00:00:05  Artist — Second", "00:00:15  Track 3"])
    }

    #if !SWIFT_PACKAGE
        @MainActor func testPodcastResumesWithANewPlayer() async throws {
            let id = UUID().uuidString
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(id + ".caf")
            let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1))
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 64000))
            buffer.frameLength = buffer.frameCapacity
            let samples = try XCTUnwrap(buffer.floatChannelData).pointee
            for index in 0 ..< Int(buffer.frameLength) {
                samples[index] = 0
            }
            try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
            let clip = Clip(url: url, title: "Test episode", duration: 8, intro: nil, alias: "")
            var podcast = Station()
            podcast.episodes = [clip]
            let first = Player()
            let reopened = Player()
            defer {
                first.stop()
                reopened.stop()
                UserDefaults.standard.removeObject(forKey: "RPFRadio.episodePosition." + id + "/" + url.absoluteString)
                try? FileManager.default.removeItem(at: url)
            }
            first.stations[id] = podcast
            first.selectEpisode(station: id, index: 0)
            for _ in 0 ..< 50 where first.episodeTime < 0.6 {
                try await Task.sleep(for: .milliseconds(100))
            }
            first.stop()
            let saved = reopened.episodePosition(station: id, index: 0, clip: clip)
            XCTAssertGreaterThanOrEqual(saved, 0.6, first.message)
            first.play()
            XCTAssertEqual(first.episodeTime, saved, accuracy: 0.01)
            first.stop()
            reopened.stations[id] = podcast
            reopened.selectEpisode(station: id, index: 0)
            XCTAssertEqual(reopened.episodeTime, saved, accuracy: 0.01)
            for _ in 0 ..< 50 where reopened.episodeTime < saved + 0.3 {
                try await Task.sleep(for: .milliseconds(100))
            }
            XCTAssertGreaterThanOrEqual(reopened.episodeTime, saved + 0.3, reopened.message)
        }
    #endif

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
