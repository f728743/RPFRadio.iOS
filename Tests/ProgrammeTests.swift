import Foundation
import XCTest
#if SWIFT_PACKAGE
    @testable import RadioSchedule
#else
    @testable import RPFRadio_iOS
#endif

final class ProgrammeTests: XCTestCase {
    private func song(_ name: String, seconds: Double = 200) -> Clip {
        Clip(url: URL(fileURLWithPath: "/audio/" + name), title: name, duration: seconds, intro: nil, alias: name)
    }

    private func station(_ json: String) throws -> Station {
        var station = Station()
        station.rules = try JSONDecoder().decode(ProgrammeRules.self, from: Data(json.utf8))
        station.pools = [
            "music": ["A", "B", "C", "D"].map { song($0) },
            "advert": [song("Sponsor", seconds: 15)],
        ]
        return station
    }

    func testShuffledPoolDefersTheLastClipWhenItJustAiredInAnotherCategory() {
        let shared = song("Shared ident")
        let other = song("Other ident")
        let pool = [shared, other]
        var rotation = ClipRotation(rules: nil)
        var random = RandomStream(state: 1)

        let first = rotation.nextClip("ident", pool: pool, previous: shared.url, random: &random)
        let outro = rotation.nextClip("showoutro_dj2", pool: [shared], previous: first.url, random: &random)
        let afterOutro = rotation.nextClip("ident", pool: pool, previous: outro.url, random: &random)
        let deferred = rotation.nextClip("ident", pool: pool, previous: afterOutro.url, random: &random)
        XCTAssertEqual([first.url, outro.url, afterOutro.url, deferred.url],
                       [other.url, shared.url, other.url, shared.url])

        let only = rotation.nextClip("single", pool: [shared], previous: shared.url, random: &random)
        XCTAssertEqual(only.url, shared.url)
    }

    func testDailyRotationAdvancesTheInitialPartAndWraps() throws {
        var radio = try station(#"""
        {
          "table": {
            "first": [{"to": "segment", "weights": [1]}],
            "segment": [{"to": "ident", "weights": [1]}],
            "ident": [{"to": "segment", "weights": [1]}]
          },
          "sequential": ["segment"],
          "sequentialDayRotation": {"segment": {"anchorDay": 20791, "step": 2}},
          "history": {}
        }
        """#)
        radio.pools["segment"] = ["A", "B", "C", "D", "E"].map { song($0) }
        radio.pools["ident"] = [song("Ident", seconds: 5)]
        let expected = ["D", "A", "C", "E", "B", "D", "A"]
        for (index, first) in expected.enumerated() {
            let slots = radio.schedule(name: "Morning show", day: 20790 + index)
            XCTAssertEqual(slots.first?.clip.title, first)
            XCTAssertEqual(slots.prefix(6).map(\.category.catalogKey),
                           ["segment", "ident", "segment", "ident", "segment", "ident"])
        }
    }

    func testSequenceEndSelectsExitOnlyAfterLastPart() throws {
        var radio = try station(#"""
        {
          "sequential": ["show"],
          "history": {},
          "table": {
            "first": [
              {"to": "exit", "weights": [["sequenceEnd", "show", [1, 0]]]},
              {"to": "show", "weights": [["sequenceEnd", "show", [0, 1]]]}
            ],
            "show": [{"to": "break", "weights": [1]}],
            "exit": [{"to": "show", "weights": [1]}]
          }
        }
        """#)
        radio.pools["show"] = [song("A"), song("B")]
        radio.pools["break"] = [song("Ad")]
        radio.pools["exit"] = [song("Outro")]
        let slots = radio.schedule(name: "Sequence", day: 20791)
        XCTAssertEqual(slots.prefix(6).map(\.clip.title), ["A", "Ad", "B", "Ad", "Outro", "A"])
    }

    func testSequentialEpisodesResumeAfterAdsAndWrapIndependently() throws {
        var radio = try station(#"""
        {
          "sequential": ["B90D8504", "41D8A917"],
          "history": {},
          "table": {
            "first": [{"to": "B90D8504", "weights": [1]}],
            "B90D8504": [{"to": "advert", "weights": [1]}],
            "advert": [{"to": "41D8A917", "weights": [1]}],
            "41D8A917": [{"to": "B90D8504", "weights": [1]}]
          }
        }
        """#)
        radio.pools["B90D8504"] = ["A1", "A2"].map { song($0, seconds: 3600) }
        radio.pools["41D8A917"] = ["B1", "B2"].map { song($0, seconds: 3600) }

        let slots = radio.schedule(name: "WKTT Talk Radio", day: 20791)
        XCTAssertEqual(slots.prefix(9).map(\.clip.title),
                       ["A1", "Sponsor", "B1", "A2", "Sponsor", "B2", "A1", "Sponsor", "B1"])
    }

    func testRulesCanForbidAdsEvenWhenFilesExist() throws {
        let radio =
            try station(
                #"""
                {
                  "table": {
                    "first": [
                      {
                        "to": "music",
                        "weights": [
                          1
                        ]
                      }
                    ],
                    "music": [
                      {
                        "to": "music",
                        "weights": [
                          1
                        ]
                      }
                    ]
                  },
                  "history": {
                    "music": 2
                  }
                }
                """#,
            )
        let slots = radio.schedule(name: "No ads", day: 20791)
        XCTAssertTrue(slots.count > 3)
        for index in 2 ..< slots.count {
            XCTAssertEqual(Set(slots[(index - 2) ... index].map(\.clip.title)).count, 3)
        }
        XCTAssertTrue(slots.allSatisfy { $0.category == .music })
    }

    func testOneSponsorAndThreeSpotBreak() throws {
        let radio =
            try station(
                #"""
                {
                  "table": {
                    "first": [
                      {
                        "to": "music",
                        "weights": [
                          1
                        ]
                      }
                    ],
                    "music": [
                      {
                        "to": "advert",
                        "weights": [
                          1
                        ]
                      }
                    ],
                    "advert": [
                      {
                        "to": "advert",
                        "weights": [
                          [
                            "runLength",
                            "advert",
                            [
                              1,
                              1,
                              0
                            ]
                          ]
                        ]
                      },
                      {
                        "to": "music",
                        "weights": [
                          [
                            "runLength",
                            "advert",
                            [
                              0,
                              0,
                              1
                            ]
                          ]
                        ]
                      }
                    ]
                  },
                  "history": {}
                }
                """#,
            )
        let slots = radio.schedule(name: "Sponsored", day: 20791)
        XCTAssertEqual(slots.prefix(5).map(\.category), [.music, .advert, .advert, .advert, .music])
        XCTAssertEqual(Set(slots.filter { $0.category == .advert }.map(\.clip.title)), ["Sponsor"])
    }

    func testAdvertLeadInWaitsForBreakAndStartsItAtTheGapBoundary() throws {
        var radio = try station(#"""
        {
          "table": {
            "first": [{"to": "music", "weights": [1]}],
            "music": [{"to": "8002A72F", "weights": [1]}],
            "8002A72F": [{"to": "advert", "weights": [1]}],
            "advert": [
              {"to": "advert", "weights": [["runLength", "advert", [1, 0]]]},
              {"to": "music", "weights": [["runLength", "advert", [0, 1]]]}
            ]
          },
          "history": {}
        }
        """#)
        radio.settings.adGap = 400
        radio.pools["8002A72F"] = [song("Break ident", seconds: 5)]
        let slots = radio.schedule(name: "VCFM", day: 20791)
        XCTAssertEqual(
            slots.prefix(9).map(\.category.catalogKey),
            ["music", "8002A72F", "advert", "advert", "music", "music", "8002A72F", "advert", "advert"],
        )
        let firstBreakEnd = slots[3].start + slots[3].clip.duration
        XCTAssertEqual(slots[6].start - firstBreakEnd, 400)
        for index in slots.indices where slots[index].category.catalogKey == "8002A72F" {
            XCTAssertLessThan(index + 1, slots.count)
            XCTAssertEqual(slots.dropFirst(index + 1).first?.category, .advert)
        }

        let rules = try XCTUnwrap(radio.rules)
        var random = RandomStream(state: 1)
        let atMidnight = rules.choose(after: ("music", 1), time: 86395, hour: 23.5,
                                      ended: [:], rotation: ClipRotation(rules: rules),
                                      pools: radio.pools, adGap: radio.settings.adGap, random: &random)
        XCTAssertEqual(atMidnight, "music")

        radio.pools.removeValue(forKey: "advert")
        XCTAssertTrue(radio.schedule(name: "VCFM", day: 20791).allSatisfy { $0.category == .music })
    }

    func testNewsLeadUsesOutroWindowAndLeavesNextStartIntact() throws {
        var radio =
            try station(
                #"""
                {
                  "table": {
                    "first": [
                      {
                        "to": "music",
                        "weights": [
                          1
                        ]
                      }
                    ],
                    "music": [
                      {
                        "to": "news",
                        "weights": [
                          1
                        ]
                      }
                    ],
                    "news": [
                      {
                        "to": "music",
                        "weights": [
                          1
                        ]
                      }
                    ]
                  },
                  "history": {}
                }
                """#,
            )
        var songClip = song("Song")
        songClip.outro = 180 ..< 195
        radio.pools["music"] = [songClip]
        radio.pools["news"] = [song("News")]
        radio.voices["before:news"] = [song("Lead", seconds: 5), song("Too long", seconds: 16)]
        let slots = radio.schedule(name: "FM", day: 20791)
        let indices = slots.indices.filter { slots[$0].closingVoice != nil }
        XCTAssertFalse(indices.isEmpty)
        for index in indices {
            XCTAssertEqual(slots[index].spokenParts.last?.offset, 190)
            XCTAssertEqual(slots[index].closingVoice?.title, "Lead")
            XCTAssertEqual(slots[index + 1].category, .news)
            XCTAssertEqual(slots[index + 1].start, slots[index].start + 200)
        }
    }

    func testExportDayReport() async throws {
        guard let path = ProcessInfo.processInfo.environment["RPF_LIBRARY"] else {
            throw XCTSkip("Set RPF_LIBRARY to an installed export to inspect its broadcast day")
        }
        let stations = try await Library.load(URL(fileURLWithPath: path))
        XCTAssertFalse(stations.isEmpty)
        print(
            "| Station | Songs | Ads | Ads per break¹ | Ad time, % | News |" +
                " Speech segments² | Outros and segues |",
        )
        print("|---|---:|---:|---|---:|---:|---:|---:|")
        for name in stations.keys.sorted() {
            let station = try XCTUnwrap(stations[name])
            guard station.episodes.isEmpty else { continue }
            let slots = station.schedule(name: name, day: 20791)
            var blocks: [Int] = []
            var run = 0
            for slot in slots {
                XCTAssertTrue(slot.context != nil || station.pools[slot.category.catalogKey]?
                    .contains(where: { $0.url == slot.clip.url }) == true)
                if slot.category == .advert {
                    run += 1
                } else if run > 0 {
                    blocks.append(run); run = 0
                }
            }
            let last = try XCTUnwrap(slots.last)
            XCTAssertGreaterThanOrEqual(last.start + last.clip.duration, 86400)
            let sizes = Set(blocks).sorted().map(String.init).joined(separator: ", ")
            let music = slots.filter { $0.category.catalogKey.hasPrefix("music") }.count
            let speech = slots
                .filter { ["dj_banter", "talk", "show", "segment"].contains(where: $0.category.catalogKey.hasPrefix) }
                .count
            let ads = slots.filter { $0.category == .advert }
            let adTime = ads.reduce(0.0) { $0 + min($1.clip.duration, 86400 - $1.start) }
            let percent = String(format: "%.1f", adTime / 864)
            let outros = slots.filter { $0.closingVoice != nil }.count
            let newsCount = slots.filter { $0.category == .news }.count
            print(
                "| \(name) | \(music) | \(ads.count) | \(sizes) | \(percent) | \(newsCount) | \(speech) | \(outros) |",
            )
        }
    }
}
