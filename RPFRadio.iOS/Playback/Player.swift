import AVFoundation
import Observation
import SwiftUI

private actor PlaybackSession {
    func activate() throws {
        try Task.checkCancellation()
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback)
        try session.setActive(true)
    }
}

@Observable final class Player {
    private let session = PlaybackSession()
    var stations: [String: Station] = [:]
    var selected = "" {
        didSet {
            if oldValue != selected {
                episodeIndex = nil
            }
        }
    }

    private(set) var episodeIndex: Int?
    private(set) var episodeTime = 0.0
    var stationName: String {
        stations[selected]?.name ?? "Select a Station"
    }

    private var sources: [URL: [String: Station]] = [:]
    private var loadID = UUID()
    var message = ""
    var active = false
    var live: URL?
    private let queue = AVQueuePlayer()
    private var task: Task<Void, Never>?
    private var cache: [String: [Slot]] = [:]
    private var queuedClips: [ObjectIdentifier: Clip] = [:]
    private var episodePlayback: (key: String, item: AVPlayerItem)?

    func load(_ remote: URL? = nil) async {
        stop()
        message = "Loading library…"
        let request = UUID()
        loadID = request
        let folder = URL.applicationSupportDirectory.appending(path: "RPFRadio/Libraries")
        let roots: [URL]
        if let remote {
            roots = [remote]
        } else {
            let folders = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                                        options: .skipsHiddenFiles)) ?? []
            roots = folders
                .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("rpf_radio.json").path) }
        }
        var loaded = sources
        if remote == nil {
            loaded = loaded.filter { !$0.key.isFileURL }
        }
        var failures: [String] = []
        for root in roots {
            do {
                loaded[root] = try await Task.detached { try await Library.load(root) }.value
            } catch {
                failures.append(root.lastPathComponent + " · " + error.localizedDescription)
            }
        }
        guard request == loadID else { return }
        stop()
        sources = loaded
        stations.removeAll()
        for (root, library) in loaded {
            for (name, station) in library {
                stations[root.absoluteString + "#" + name] = station
            }
        }
        cache.removeAll()
        if stations[selected] == nil {
            let keys = stations.keys.sorted()
            selected = keys.first { stations[$0]?.episodes.isEmpty == true } ?? keys.first ?? ""
        }
        if let index = episodeIndex, stations[selected]?.episodes.indices.contains(index) != true {
            episodeIndex = nil
        }
        live = nil
        message = failures
            .first ?? (stations.isEmpty ? "Add a library with rpf_radio.json" : "Stations: \(stations.count)")
    }

    func stop() {
        saveEpisodePosition()
        episodePlayback = nil
        task?.cancel()
        queue.pause()
        queue.removeAllItems()
        queuedClips.removeAll()
        active = false
    }

    func play() {
        stop()
        if live == nil, let station = stations[selected], !station.episodes.isEmpty {
            guard let index = episodeIndex, station.episodes.indices.contains(index) else { return }
            playEpisode(station.episodes[index], key: episodeKey(station: selected, clip: station.episodes[index]))
            return
        }
        playBroadcast()
    }

    private func playBroadcast() {
        queue.actionAtItemEnd = .advance
        #if DEBUG
            if live == nil, stations[selected] != nil {
                let now = BroadcastClock.now()
                print(GuideEntry.heading(station: stationName, date: now))
                for entry in GuideEntry.entries(for: now, schedule: schedule(day:)) {
                    print(entry.text)
                }
            }
        #endif
        active = true
        message = "Tuning in…"
        task = Task {
            do {
                try await session.activate()
                try Task.checkCancellation()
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
                    if let error = queue.currentItem?.error ?? queue.error {
                        throw error
                    }
                    if live == nil, queue.items().count < 2 {
                        let position: BroadcastCursor = if let nextSlot, queue.currentItem != nil {
                            nextSlot
                        } else {
                            try BroadcastCursor
                                .tune(at: BroadcastClock.now().timeIntervalSince1970) { schedule(day: $0) }
                        }
                        let slots = schedule(day: position.day)
                        guard slots.indices.contains(position.index) else { throw CocoaError(.fileReadCorruptFile) }
                        let slot = slots[position.index]
                        let start = Double(position.day) * 86400 + slot.start
                        let duration = min(slot.clip.duration, 86400 - slot.start)
                        let item = try await compose(slot, duration: duration)
                        try Task.checkCancellation()
                        let tuning = queue.currentItem == nil
                        if tuning, BroadcastClock.now().timeIntervalSince1970 >= start + duration {
                            continue
                        }
                        nextSlot = position.next(in: slots)
                        queuedClips[ObjectIdentifier(item)] = slot.clip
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
                        queuedClips = queuedClips.filter { ids.contains($0.key) }
                        let clip = queuedClips[ObjectIdentifier(current)]
                        let title = clip?.chapter(at: current.currentTime().seconds)?.label ?? clip?.title
                        message = queue.timeControlStatus == .waitingToPlayAtSpecifiedRate ? "Buffering…" :
                            title ?? live?.host ?? ""
                    } else if live != nil {
                        throw URLError(.networkConnectionLost)
                    }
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
        if let slots = cache[key] {
            return slots
        }
        let slots = stations[selected]?.schedule(name: stationName, day: day) ?? []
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
                  let output = composition.addMutableTrack(
                      withMediaType: .audio,
                      preferredTrackID: kCMPersistentTrackID_Invalid,
                  )
            else { throw CocoaError(.fileReadCorruptFile) }
            let range = try await source.load(.timeRange)
            let offset = time(clip.sourceStart)
            guard range.duration > offset else { throw CocoaError(.fileReadCorruptFile) }
            let slice = CMTimeRange(start: range.start + offset, duration: min(range.duration - offset, time(limit)))
            try output.insertTimeRange(slice, of: source, at: time(start))
            return output
        }
        let music = try await add(slot.clip, at: 0, limit: duration)
        let mix = AVMutableAudioMix()
        let gain = AVMutableAudioMixInputParameters(track: music)
        for part in slot.spokenParts {
            let start = part.offset
            let voice = part.clip
            guard start + voice.duration <= duration,
                  await (try? add(voice, at: start, limit: voice.duration)) != nil else { continue }
            let end = start + voice.duration
            gain.setVolumeRamp(fromStartVolume: 1, toEndVolume: 0.25,
                               timeRange: CMTimeRange(start: time(max(0, start - 0.35)), end: time(start)))
            gain.setVolumeRamp(fromStartVolume: 0.25, toEndVolume: 1,
                               timeRange: CMTimeRange(start: time(end), end: time(min(duration, end + 0.35))))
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

extension Player {
    func selectEpisode(station: String, index: Int) {
        if live == nil, selected == station, episodeIndex == index, active {
            stop()
            return
        }
        live = nil
        selected = station
        episodeIndex = index
        play()
    }

    func episodePosition(station: String, index: Int, clip: Clip) -> Double {
        if selected == station, episodeIndex == index, active {
            return episodeTime
        }
        return UserDefaults.standard.double(forKey: episodeKey(station: station, clip: clip))
    }

    func saveEpisodePosition() {
        guard let playback = episodePlayback else { return }
        let seconds = playback.item.currentTime().seconds
        guard seconds.isFinite, seconds > 0 else { return }
        let duration = playback.item.duration.seconds
        if duration.isFinite, seconds >= duration - 0.05 {
            UserDefaults.standard.removeObject(forKey: playback.key)
        } else {
            UserDefaults.standard.set(seconds, forKey: playback.key)
        }
    }

    private func episodeKey(station: String, clip: Clip) -> String {
        "RPFRadio.episodePosition." + station + "/" + clip.url.absoluteString
    }

    private func playEpisode(_ clip: Clip, key: String) {
        let saved = UserDefaults.standard.double(forKey: key)
        episodeTime = (0 ..< clip.duration).contains(saved) ? saved : 0
        active = true
        message = clip.title
        queue.actionAtItemEnd = .pause
        task = Task {
            do {
                try await session.activate()
                try Task.checkCancellation()
                let item = try await compose(Slot(start: 0, clip: clip, voice: nil), duration: clip.duration)
                try Task.checkCancellation()
                queue.insert(item, after: nil)
                if episodeTime > 0 {
                    await queue.seek(to: time(episodeTime), toleranceBefore: .zero, toleranceAfter: .zero)
                    try Task.checkCancellation()
                }
                episodePlayback = (key, item)
                queue.play()
                var savedAt = episodeTime
                while !Task.isCancelled {
                    if let error = item.error ?? queue.error {
                        throw error
                    }
                    let seconds = item.currentTime().seconds
                    let duration = item.duration.seconds
                    if duration.isFinite, duration > 0, seconds >= duration - 0.05,
                       queue.timeControlStatus == .paused {
                        episodePlayback = nil
                        UserDefaults.standard.removeObject(forKey: key)
                        stop()
                        message = "Finished · " + clip.title
                        return
                    }
                    if seconds.isFinite {
                        episodeTime = seconds
                        if seconds - savedAt >= 5 {
                            saveEpisodePosition()
                            savedAt = seconds
                        }
                    }
                    message = queue.timeControlStatus == .waitingToPlayAtSpecifiedRate ? "Buffering…" : clip.title
                    try await Task.sleep(for: .milliseconds(350))
                }
            } catch {
                guard !Task.isCancelled else { return }
                stop()
                message = error.localizedDescription
            }
        }
    }
}
