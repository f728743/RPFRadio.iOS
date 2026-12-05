import SwiftUI
import AVFoundation
import Observation

@Observable final class Player {
    var stations: [String: Station] = [:]
    var selected = "Flash FM"
    var message = ""
    var active = false
    var live: URL?
    private let queue = AVQueuePlayer()
    private var task: Task<Void, Never>?
    private var cache: [String: [Slot]] = [:]
    private var titles: [ObjectIdentifier: String] = [:]

    func load(_ remote: URL? = nil) async {
        stop()
        message = "Читаю медиатеку…"
        do {
            let root: URL
            if let remote { root = remote }
            else {
                let folder = URL.applicationSupportDirectory.appending(path: "RPFRadio/Libraries")
                let releases = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles)
                func modified(_ url: URL) -> Date {
                    (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                }
                guard let latest = releases.max(by: { modified($0) < modified($1) }) else { throw CocoaError(.fileNoSuchFile) }
                root = latest
            }
            let loaded = try await Task.detached { try await Library.load(root) }.value
            guard !loaded.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            stop()
            stations = loaded
            cache.removeAll()
            selected = loaded["Flash FM"] == nil ? loaded.keys.sorted()[0] : "Flash FM"
            live = nil
            message = "Станций: \(loaded.count)"
        } catch { message = "Медиатека недоступна. \(error.localizedDescription)" }
    }

    func stop() {
        task?.cancel()
        queue.pause()
        queue.removeAllItems()
        titles.removeAll()
        active = false
    }

    func play() {
        stop()
        #if DEBUG
        if live == nil, stations[selected] != nil {
            let now = BroadcastClock.now()
            print(GuideEntry.heading(station: selected, date: now))
            for entry in GuideEntry.entries(for: now, schedule: schedule(day:)) {
                print(entry.text)
            }
        }
        #endif
        active = true
        message = "Настройка…"
        task = Task {
            do {
                try AVAudioSession.sharedInstance().setCategory(.playback)
                try AVAudioSession.sharedInstance().setActive(true)
                var nextSlot: BroadcastCursor?
                if let live {
                    queue.insert(AVPlayerItem(url: live), after: nil)
                    queue.play()
                }
                var previousTime = BroadcastClock.now()
                while !Task.isCancelled {
                    if live == nil, BroadcastClock.testDay != nil {
                        let now = BroadcastClock.now()
                        if now < previousTime {
                            queue.removeAllItems()
                            nextSlot = nil
                        }
                        previousTime = now
                    }
                    if let error = queue.currentItem?.error ?? queue.error { throw error }
                    if live == nil && queue.items().count < 2 {
                        let position: BroadcastCursor
                        if let nextSlot, queue.currentItem != nil {
                            position = nextSlot
                        } else {
                            position = try BroadcastCursor.tune(at: BroadcastClock.now().timeIntervalSince1970) { schedule(day: $0) }
                        }
                        let slots = schedule(day: position.day)
                        guard slots.indices.contains(position.index) else { throw CocoaError(.fileReadCorruptFile) }
                        let slot = slots[position.index]
                        let start = Double(position.day) * 86400 + slot.start
                        let duration = min(slot.clip.duration, 86400 - slot.start)
                        let item = try await compose(slot, duration: duration)
                        try Task.checkCancellation()
                        let tuning = queue.currentItem == nil
                        if tuning && BroadcastClock.now().timeIntervalSince1970 >= start + duration { continue }
                        nextSlot = position.next(in: slots)
                        titles[ObjectIdentifier(item)] = slot.clip.title
                        queue.insert(item, after: nil)
                        if tuning {
                            let offset = BroadcastClock.now().timeIntervalSince1970 - start
                            await queue.seek(to: time(max(0, offset)), toleranceBefore: .zero, toleranceAfter: .zero)
                            try Task.checkCancellation()
                        }
                        queue.play()
                    }
                    if let current = queue.currentItem {
                        let ids = Set(queue.items().map(ObjectIdentifier.init))
                        titles = titles.filter { ids.contains($0.key) }
                        message = queue.timeControlStatus == .waitingToPlayAtSpecifiedRate ? "Буферизация…" :
                            titles[ObjectIdentifier(current)] ?? live?.host ?? ""
                    } else if live != nil { throw URLError(.networkConnectionLost) }
                    try await Task.sleep(for: .milliseconds(350))
                }
            } catch {
                guard !Task.isCancelled else { return }
                stop()
                message = error.localizedDescription
            }
        }
    }

    func schedule(day: Int) -> [Slot] {
        let key = "\(day)/\(selected)"
        if let slots = cache[key] { return slots }
        let slots = stations[selected]?.schedule(name: selected, day: day) ?? []
        cache[key] = slots
        return slots
    }

    private func time(_ seconds: Double) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: 48000)
    }

    private func compose(_ slot: Slot, duration: Double) async throws -> AVPlayerItem {
        let composition = AVMutableComposition()
        func add(_ clip: Clip, at start: Double, limit: Double) async throws -> AVMutableCompositionTrack {
            let asset = AVURLAsset(url: clip.url)
            guard let source = try await asset.loadTracks(withMediaType: .audio).first,
                  let output = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw CocoaError(.fileReadCorruptFile) }
            let range = try await source.load(.timeRange)
            try output.insertTimeRange(CMTimeRange(start: range.start, duration: min(range.duration, time(limit))), of: source, at: time(start))
            return output
        }
        let music = try await add(slot.clip, at: 0, limit: duration)
        let mix = AVMutableAudioMix()
        let gain = AVMutableAudioMixInputParameters(track: music)
        for part in slot.spokenParts {
            let start = part.offset
            let voice = part.clip
            guard start + voice.duration <= duration,
                  (try? await add(voice, at: start, limit: voice.duration)) != nil else { continue }
            let end = start + voice.duration
            gain.setVolumeRamp(fromStartVolume: 1, toEndVolume: 0.25,
                               timeRange: CMTimeRange(start: time(max(0,start-0.35)), end: time(start)))
            gain.setVolumeRamp(fromStartVolume: 0.25, toEndVolume: 1,
                               timeRange: CMTimeRange(start: time(end), end: time(min(duration,end+0.35))))
            mix.inputParameters = [gain]
        }
        if let bed = slot.bed {
            let length = min(bed.duration, duration)
            if let layer = try? await add(bed, at: 0, limit: length) {
                let level = AVMutableAudioMixInputParameters(track: layer)
                level.setVolume(0.25, at: .zero)
                level.setVolumeRamp(fromStartVolume: 0.25, toEndVolume: 0,
                                    timeRange: CMTimeRange(start: time(max(0, length - 0.5)), end: time(length)))
                mix.inputParameters.append(level)
            }
        }
        let item = AVPlayerItem(asset: composition)
        item.audioMix = mix
        return item
    }
}
