import Foundation
import XCTest
@testable import RadioSchedule

final class ScheduleTests: XCTestCase {
    private let day = 20_791 // Контрольный эфир 04.12.2026 UTC.

    private func clip(_ name: String, _ duration: Double = 190.5335, intro: Range<Double>? = nil) -> Clip {
        Clip(url: URL(fileURLWithPath: "/radio/\(name).m4a"), title: name,
             duration: duration, intro: intro, alias: name)
    }

    private var station: Station {
        Station(pools: ["music": ["A", "B", "C", "D"].map { clip($0, intro: 5..<10) }],
                voices: ["dj_intro": [clip("voice", 4)]])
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
        for (a, b) in zip(slots, slots.dropFirst()) {
            XCTAssertEqual(b.start, a.start + a.clip.duration, accuracy: 0.000001)
            XCTAssertNotEqual(a.clip.url, b.clip.url)
        }
        let last = try XCTUnwrap(slots.last)
        XCTAssertLessThan(last.start, 86400)
        XCTAssertGreaterThanOrEqual(last.start + last.clip.duration, 86400)
        for i in stride(from: 0, through: slots.count - 4, by: 4) {
            XCTAssertEqual(Set(slots[i..<(i + 4)].map(\.clip.title)), ["A", "B", "C", "D"])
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
        radio.voices["dj_intro_A"] = [clip("specific", 5)]
        radio.voices["dj_intro_B"] = [clip("too long", 200)]
        radio.voices["dj_intro_C"] = [clip("long intro", 11)]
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

    func testBreaksRespectIntervalsAndHaveNoSongIntro() {
        var radio = station
        radio.pools["advert"] = [clip("advert", 30)]
        radio.pools["news"] = [clip("news", 60)]
        radio.pools["ident"] = [clip("ident", 5)]
        let slots = radio.schedule(name: "FM", day: day)
        var previous = ["news": 0.0, "advert": 0.0]
        var songs = 0
        for slot in slots {
            let title = slot.clip.title
            guard ["news", "advert", "ident"].contains(title) else {
                songs += 1
                continue
            }
            XCTAssertGreaterThanOrEqual(songs, 2)
            songs = 0
            XCTAssertNil(slot.voice)
            if let last = previous[title] {
                XCTAssertGreaterThanOrEqual(slot.start - last, title == "news" ? 3600 : 900)
                previous[title] = slot.start
            }
        }
        for title in ["news", "advert", "ident"] {
            XCTAssertTrue(slots.contains { $0.clip.title == title })
        }
    }

    func testGuideUsesRelativePathsOnlyForExtractorHashes() {
        for file in ["1901.m4a", "walk_softly.m4a", "02Ab45ef.m4a", "12345678.m4a",
                     "02ab45ef__bank_00000001830042e0_stream_00186.m4a"] {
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

    func testGuideLabelsBreaksByCategoryRegardlessOfFilename() {
        var radio = station
        radio.pools["news"] = [clip("bulletin", 30)]
        radio.pools["advert"] = [clip("spot", 20)]
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let rows = GuideEntry.entries(for: Date(timeIntervalSince1970: 0), calendar: calendar) {
            radio.schedule(name: "FM", day: $0)
        }
        XCTAssertTrue(rows.contains { $0.main.hasSuffix("  Новости · bulletin.m4a") })
        XCTAssertTrue(rows.contains { $0.main.hasSuffix("  Реклама · spot.m4a") })
    }

    func testPrintedGuideUsesLocalTimeAndIndentsOnlyAudibleOverlays() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 10800)!
        let song = clip("1901", 190, intro: 5..<10)
        let voice = clip("intro", 4)
        let rows = GuideEntry.entries(for: Date(timeIntervalSince1970: 0), calendar: calendar) { day in
            if day == -1 { return [Slot(start: 86394, clip: song, voice: voice)] }
            return [Slot(start: 0, clip: song, voice: voice)]
        }
        XCTAssertEqual(rows.map(\.text), ["02:59:54  1901.m4a", "03:00:00  1901.m4a\n    03:00:05  DJ · intro.m4a"])
    }
}
