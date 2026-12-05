import Foundation
import XCTest
#if SWIFT_PACKAGE
    @testable import RadioSchedule
#else
    @testable import RPFRadio_iOS
#endif

final class ScheduleTests: XCTestCase {
    private let day = 20791 // Reference broadcast (December 4, 2026 UTC).

    private func clip(_ name: String, _ duration: Double = 190.5335, intro: Range<Double>? = nil) -> Clip {
        Clip(url: URL(fileURLWithPath: "/radio/\(name).m4a"), title: name,
             duration: duration, intro: intro, alias: name)
    }

    private var station: Station {
        Station(pools: ["music": ["A", "B", "C", "D"].map { clip($0, intro: 5 ..< 10) }],
                voices: ["intro": [clip("voice", 4)]])
    }

    func testSameDayReproducesMusicTimingAndVoicesAfterSwitching() {
        let first = station.schedule(name: "FM", day: day)
        let other = station.schedule(name: "Other", day: day)
        let tomorrow = station.schedule(name: "FM", day: day + 1)
        let again = station.schedule(name: "FM", day: day)
        XCTAssertFalse(first.isEmpty)
        XCTAssertEqual(first.map(\.start), again.map(\.start))
        XCTAssertEqual(first.map(\.clip.url), again.map(\.clip.url))
        XCTAssertEqual(first.map { $0.voice?.url }, again.map { $0.voice?.url })
        XCTAssertNotEqual(first.map(\.clip.url), other.map(\.clip.url))
        XCTAssertNotEqual(first.map(\.clip.url), tomorrow.map(\.clip.url))
    }

    func testFullDayWithoutGapsOrImmediateRepeats() throws {
        let slots = station.schedule(name: "FM", day: day)
        XCTAssertEqual(slots.first?.start, 0)
        for (current, next) in zip(slots, slots.dropFirst()) {
            XCTAssertEqual(next.start, current.start + current.clip.duration, accuracy: 0.000001)
            XCTAssertNotEqual(current.clip.url, next.clip.url)
        }
        let last = try XCTUnwrap(slots.last)
        XCTAssertLessThan(last.start, 86400)
        XCTAssertGreaterThanOrEqual(last.start + last.clip.duration, 86400)
        for index in stride(from: 0, through: slots.count - 4, by: 4) {
            XCTAssertEqual(Set(slots[index ..< (index + 4)].map(\.clip.title)), ["A", "B", "C", "D"])
        }
    }

    func testFractionalBoundariesAdvanceExactlyOnceAndWrapAtMidnight() throws {
        let slots = station.schedule(name: "FM", day: day)
        let midnight = Double(day) * 86400
        var cursor = try BroadcastCursor.tune(at: midnight) { _ in slots }
        for (index, slot) in slots.enumerated() {
            let boundary = midnight + slot.start
            let direct = try BroadcastCursor.tune(at: boundary) { _ in slots }
            XCTAssertEqual(direct.index, index)
            XCTAssertEqual(cursor.index, direct.index)
            XCTAssertEqual(cursor.day, day)
            if index > 0 {
                let before = try BroadcastCursor.tune(at: boundary - 0.001) { _ in slots }
                XCTAssertEqual(before.index, index - 1)
            }
            cursor = cursor.next(in: slots)
        }
        XCTAssertEqual(cursor.day, day + 1)
        XCTAssertEqual(cursor.index, 0)
        let tomorrow = try BroadcastCursor.tune(at: midnight + 86400) { _ in slots }
        XCTAssertEqual(tomorrow.day, cursor.day)
        XCTAssertEqual(tomorrow.index, cursor.index)
    }

    func testVoicesDoNotShiftMusicOrChangeItsOrder() {
        var silent = station
        silent.voices = [:]
        let spoken = station.schedule(name: "FM", day: day)
        let music = silent.schedule(name: "FM", day: day)
        XCTAssertTrue(spoken.contains { $0.voice != nil })
        XCTAssertTrue(music.allSatisfy { $0.voice == nil })
        XCTAssertEqual(spoken.map(\.clip.url), music.map(\.clip.url))
        XCTAssertEqual(spoken.map(\.start), music.map(\.start))
    }

    func testSpecificVoiceWinsAndLongVoiceFallsBackToGeneric() {
        var radio = station
        radio.voices["intro:A"] = [clip("specific", 5)]
        radio.voices["intro:B"] = [clip("too long", 200)]
        radio.voices["intro:C"] = [clip("long intro", 11)]
        let slots = radio.schedule(name: "FM", day: day)
        func voices(_ title: String) -> Set<String> {
            Set(slots.filter { $0.clip.title == title }.compactMap { $0.voice?.title })
        }
        XCTAssertEqual(voices("A"), ["specific"])
        XCTAssertEqual(voices("B"), ["voice"])
        XCTAssertEqual(voices("C"), ["long intro"])
    }

    func testSingleTrackLoopsWithoutVoiceOutsideWindow() {
        let radio = Station(pools: ["music": [clip("mix", 3600)]], voices: station.voices)
        let slots = radio.schedule(name: "Mix", day: day)
        XCTAssertEqual(slots.count, 24)
        XCTAssertTrue(slots.allSatisfy { $0.voice == nil })
    }

    func testEmptyStationCannotBeTuned() {
        XCTAssertTrue(Station().schedule(name: "Empty", day: day).isEmpty)
        XCTAssertThrowsError(try BroadcastCursor.tune(at: 0) { _ in [] })
    }

    func testShuffleOnlyUsesConfiguredPool() {
        var radio = station
        radio.pools["ident"] = [clip("ident", 5)]
        radio.shuffle = "ident"
        let slots = radio.schedule(name: "FM", day: day)
        XCTAssertFalse(slots.isEmpty)
        XCTAssertTrue(slots.allSatisfy { $0.category == .ident && $0.voice == nil })
    }

    func testGuideUsesRelativePathsOnlyForExtractorHashes() {
        let files = [
            "1901.m4a", "walk_softly.m4a", "02Ab45ef.m4a", "12345678.m4a",
            "02ab45ef__bank_00000001830042e0_stream_00186.m4a",
        ]
        for file in files {
            let path = "core.radiostation.back_country_radio/djspeech/" + file
            let url = URL(fileURLWithPath: "/simulation/library").appendingPathComponent(path)
            let audio = Clip(url: url, title: "Display title", duration: 4, intro: nil, alias: "", relativePath: path)
            let expected = ["1901.m4a", "walk_softly.m4a"].contains(file) ? file : path
            XCTAssertEqual(audio.guideName, expected)
        }
    }

    func testBroadcastClockPreservesLocalTimeAcrossMidnight() throws {
        let zone = try XCTUnwrap(TimeZone(secondsFromGMT: 10800))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        for hour in [0, 23] {
            let input = try XCTUnwrap(calendar.date(from: DateComponents(year: 2027, month: 1, day: 2,
                                                                         hour: hour, minute: 14, second: 35)))
            let result = BroadcastClock.now(input, timeZone: zone)
            if let fixed = BroadcastClock.testDay {
                let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: result)
                XCTAssertEqual(parts.year, fixed.year)
                XCTAssertEqual(parts.month, fixed.month)
                XCTAssertEqual(parts.day, fixed.day)
                XCTAssertEqual(parts.hour, hour)
                XCTAssertEqual(parts.minute, 14)
                XCTAssertEqual(parts.second, 35)
            } else {
                XCTAssertEqual(result, input)
            }
        }
    }

    func testGuideLabelsBreaksByCategoryRegardlessOfFilename() throws {
        var radio = station
        let rules = #"""
        {
          "table": {
            "first": [
              {
                "to": "news",
                "weights": [
                  1
                ]
              }
            ],
            "news": [
              {
                "to": "advert",
                "weights": [
                  1
                ]
              }
            ]
          },
          "history": {}
        }
        """#
        radio.rules = try JSONDecoder().decode(ProgrammeRules.self, from: Data(rules.utf8))
        radio.pools["news"] = [clip("bulletin", 30)]
        radio.pools["advert"] = [clip("spot", 20)]
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let rows = GuideEntry.entries(for: Date(timeIntervalSince1970: 0), calendar: calendar) {
            radio.schedule(name: "FM", day: $0)
        }
        XCTAssertTrue(rows.contains { $0.main.hasSuffix("  News · bulletin.m4a") })
        XCTAssertTrue(rows.contains { $0.main.hasSuffix("  Ad · spot.m4a") })
    }

    func testPrintedGuideUsesLocalTimeAndIndentsOnlyAudibleOverlays() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 10800))
        let song = clip("1901", 190, intro: 5 ..< 10)
        let voice = clip("intro", 4)
        let rows = GuideEntry.entries(for: Date(timeIntervalSince1970: 0), calendar: calendar) { day in
            if day == -1 {
                return [Slot(start: 86394, clip: song, voice: voice)]
            }
            return [Slot(start: 0, clip: song, voice: voice)]
        }
        XCTAssertEqual(rows.map(\.text), ["02:59:54  1901.m4a", "03:00:00  1901.m4a\n    03:00:05  DJ · intro.m4a"])
    }
}
