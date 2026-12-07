import Foundation

private struct Audio: Encodable {
    let path: String
    let title: String
    let duration: Double
    let sourceStart: Double

    init(_ clip: Clip) {
        path = clip.relativePath ?? clip.url.lastPathComponent
        title = clip.title
        duration = clip.duration
        sourceStart = clip.sourceStart
    }

    var description: String {
        title == URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent ? path : "\(title) [\(path)]"
    }
}

private struct Overlay: Encodable {
    let offset: Double
    let audio: Audio
}

private struct Cue: Encodable {
    let offset: Double
    let label: String
}

private struct Event: Encodable {
    let start: Double
    let duration: Double
    let category: String
    let main: Audio
    let context: String?
    let overlays: [Overlay]
    let bed: Audio?
    let chapters: [Cue]
    let introEnd: Double?
    let openingVoice: Bool
    let closingVoice: Bool

    init(_ slot: Slot) {
        start = slot.start
        duration = min(slot.clip.duration, 86400 - slot.start)
        category = slot.category.catalogKey
        main = Audio(slot.clip)
        context = slot.context?.rawValue
        overlays = slot.spokenParts.map { Overlay(offset: $0.offset, audio: Audio($0.clip)) }
        bed = slot.bed.map(Audio.init)
        chapters = slot.clip.chapters.map { Cue(offset: $0.start - slot.clip.sourceStart, label: $0.label) }
        introEnd = slot.clip.intro?.upperBound
        openingVoice = slot.voice != nil
        closingVoice = slot.closingVoice != nil
    }
}

private struct Timeline: Encodable {
    let filename: String
    let day: Int
    let station: String
    let zone: String
    let programmeType: String?
    let previous: Event?
    let events: [Event]
    let next: Event?
}

@main
private struct BroadcastTimeline {
    static func main() async throws {
        guard CommandLine.arguments.count == 4 else {
            print("Usage: broadcast-timeline <library root> <output folder> <YYYY-MM-DD UTC>")
            Foundation.exit(2)
        }
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let output = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let dayLabel = CommandLine.arguments[3]
        let dateFormat = DateFormatter()
        dateFormat.locale = Locale(identifier: "en_US_POSIX")
        dateFormat.timeZone = TimeZone(secondsFromGMT: 0)
        dateFormat.dateFormat = "yyyy-MM-dd"
        guard let date = dateFormat.date(from: dayLabel), dateFormat.string(from: date) == dayLabel else {
            throw CocoaError(.formatting)
        }
        let day = Int(floor(date.timeIntervalSince1970 / 86400))
        let stations = try await Library.load(root)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var timelines: [Timeline] = []
        for (index, station) in stations.values.filter(\.episodes.isEmpty).sorted(by: { $0.name < $1.name }).enumerated() {
            let slug = station.name.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }.joined(separator: "-")
            let filename = String(format: "%02d", index + 1) + "-" + slug + ".txt"
            let timeline = Timeline(
                filename: filename, day: day, station: station.name, zone: station.zone.identifier,
                programmeType: station.programmeType?.rawValue,
                previous: station.schedule(name: station.name, day: day - 1).last.map(Event.init),
                events: station.schedule(name: station.name, day: day).map(Event.init),
                next: station.schedule(name: station.name, day: day + 1).first.map(Event.init)
            )
            timelines.append(timeline)
            try render(timeline, dayLabel: dayLabel).write(to: output.appendingPathComponent(filename),
                                                         atomically: true, encoding: .utf8)
        }
        FileHandle.standardOutput.write(try JSONEncoder().encode(timelines))
    }

    private static func render(_ timeline: Timeline, dayLabel: String) -> String {
        var lines = ["\(timeline.station) | \(dayLabel) UTC | Rules time zone: \(timeline.zone)", ""]
        if let previous = timeline.previous {
            lines += ["PREVIOUS DAY", describe(previous), ""]
        }
        lines.append("UTC DAY")
        for (index, event) in timeline.events.enumerated() {
            if index == 0 || event.category != timeline.events[index - 1].category {
                lines.append("-- \(event.category) --")
            }
            lines.append(describe(event))
            for overlay in event.overlays {
                lines.append("    VOICE +\(seconds(overlay.offset)) · \(seconds(overlay.audio.duration)) · \(overlay.audio.description)")
            }
            if let bed = event.bed {
                let bedDuration = min(event.duration, bed.duration)
                lines.append("    BED   +0.000s · \(seconds(bedDuration)) · \(bed.description)")
            }
            for cue in event.chapters where (0..<event.duration).contains(cue.offset) {
                lines.append("    CUE   +\(seconds(cue.offset)) · \(cue.label)")
            }
        }
        if let next = timeline.next {
            lines += ["", "NEXT DAY", describe(next)]
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func describe(_ event: Event) -> String {
        let start = Int((event.start * 1000).rounded(.down))
        let clock = String(format: "%02d:%02d:%02d.%03d", start / 3600000, start / 60000 % 60,
                           start / 1000 % 60, start % 1000)
        let cut = event.main.duration - event.duration
        let boundary = cut > 0.001 ? " · midnight cut \(seconds(cut))" : ""
        let context = event.context.map { " · " + $0 } ?? ""
        return "\(clock) · \(seconds(event.duration)) · \(event.category)\(context) · \(event.main.description)\(boundary)"
    }

    private static func seconds(_ value: Double) -> String {
        String(format: "%.3fs", locale: Locale(identifier: "en_US_POSIX"), value)
    }
}
