import AVFoundation
import Foundation

struct MiraEditVersion: Identifiable {
    let id: Int
    let initial: MiraEditSettings
    let hook: String

    static func choices(for source: MiraEditSource) -> [Self] {
        var used: Set<String> = []
        let paces: [MiraEditSettings.Pace] = [.calm, .balanced, .fast]
        let fallbacks = ["Watch this part", "Here’s how it goes", "See it in action"]
        return paces.enumerated().map { index, pace in
            let shot = source.shots[index % source.shots.count]
            let text = index == 0 ? source.recipe.hook : hook(for: shot)
            let clean = MiraEditText.bounded(MiraBriefCheckInput.line(text), to: 110)
            let hook = ([clean] + fallbacks).first { !$0.isEmpty && used.insert($0.lowercased()).inserted } ?? fallbacks[index]
            return Self(id: index + 1, initial: .init(openingShotID: shot.id, pace: pace), hook: hook)
        }
    }

    func descriptor(shots: [MiraEditShot]) -> MiraEditRankInput.Version {
        let opening = shots.first { $0.id == initial.openingShotID }
        return .init(id: id, opening: opening?.title ?? "Opening shot", hook: hook, pace: initial.pace)
    }

    static func hook(for shot: MiraEditShot) -> String {
        shot.title.components(separatedBy: " — ").first ?? shot.title
    }
}

@MainActor
struct MiraEditSession {
    let source: MiraEditSource
    let media: MiraReelMedia
    let directory: URL

    struct Clip {
        let asset: AVAsset
        let duration: Double
        let analysis: MiraEditAnalysis
    }

    init(source: MiraEditSource, media: MiraReelMedia) {
        self.source = source
        self.media = media
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("MiraEdit-\(source.id)", isDirectory: true)
    }

    func prepare(language: MiraLanguage, isDemo: Bool) async throws -> [Clip] {
        let locale = isDemo ? nil : await MiraEditAnalysis.speechLocale(for: language)
        var clips: [Clip] = []
        for cut in source.recipe.cuts {
            try Task.checkCancellation()
            let asset = try await media.asset(for: cut.clip)
            guard let video = try await asset.loadTracks(withMediaType: .video).first else {
                throw MiraError.invalid("Mira cannot read \(cut.clip.name). Pick that clip again.")
            }
            let range = try await MiraReelMedia.cutRange(for: cut.clip, seconds: cut.seconds, in: video.load(.timeRange))
            let analysis = try await MiraEditAnalysis.analyze(.init(value: asset), range: range, speechLocale: locale)
            clips.append(Clip(asset: asset, duration: range.duration.seconds, analysis: analysis))
        }
        return clips
    }

    func render(_ version: MiraEditVersion, settings: MiraEditSettings, clips: [Clip]) async throws -> MiraReelExport {
        guard let first = source.shots.firstIndex(where: { $0.id == settings.openingShotID }),
            clips.count == source.shots.count else { throw MiraError.invalid("Mira could not match a shot to this edit.") }
        var order = Array(clips.indices)
        order.remove(at: first)
        order.insert(first, at: 0)
        var bestCoverScore = -Double.infinity
        var cover = 0.1
        var cursor = 0.0
        let segments = order.map { index in
            let clip = clips[index]
            let analysis = clip.analysis
            let duration = trim(clip, pace: settings.pace, isOpening: index == first)
            let limit = max(0, duration - 0.05)
            let frame = bestMoment(in: analysis.coverMoments, through: limit)
                ?? .init(time: limit / 2, score: -10)
            if frame.score > bestCoverScore {
                bestCoverScore = frame.score
                cover = cursor + frame.time
            }
            cursor += duration
            let speaking = bestMoment(in: analysis.speakingMoments, through: limit)?.time
            let punch = speaking ?? (settings.emphasis == .strong ? frame.time : nil)
            let words = settings.captions == .full ? analysis.words.compactMap { word -> MiraEditWord? in
                guard word.start >= 0, word.start < duration, word.end > word.start else { return nil }
                return .init(text: word.text, start: word.start, end: min(duration, word.end))
            } : []
            return MiraEditTimeline.Segment(
                sourceIndex: index, duration: duration,
                punch: punch, words: words)
        }
        var recipe = source.recipe
        let shotHook = MiraEditVersion.hook(for: source.shots[first])
        recipe.edit = MiraEditTimeline(
            segments: segments, hook: first == source.shots.firstIndex(where: { $0.id == version.initial.openingShotID })
                ? version.hook : shotHook,
            showShotText: settings.captions == .full, zoom: settings.emphasis == .strong ? 0.34 : 0.16,
            coverTime: cover)
        return try await media.renderEdited(recipe, into: directory, assets: clips.map(\.asset))
    }

    func choose(_ export: MiraReelExport, accept: () -> Bool) throws -> Bool {
        let from = MiraReelMedia(directory: directory)
        guard let cover = from.coverURL(for: export), let destination = media.coverURL(for: export) else { return false }
        let manager = FileManager.default
        try manager.createDirectory(at: media.directory, withIntermediateDirectories: true)
        try manager.moveItem(at: cover, to: destination)
        do {
            try manager.moveItem(at: from.url(for: export), to: media.url(for: export))
        } catch {
            try? manager.moveItem(at: destination, to: cover)
            throw error
        }
        if accept() { return true }
        try? manager.moveItem(at: destination, to: cover)
        try? manager.moveItem(at: media.url(for: export), to: from.url(for: export))
        return false
    }

    func discard(_ export: MiraReelExport) {
        let from = MiraReelMedia(directory: directory)
        try? FileManager.default.removeItem(at: from.url(for: export))
        if let cover = from.coverURL(for: export) { try? FileManager.default.removeItem(at: cover) }
    }

    func clear() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func bestMoment(in moments: [MiraEditAnalysis.Moment], through end: Double) -> MiraEditAnalysis.Moment? {
        moments.filter { $0.time >= 0 && $0.time <= end }.max { $0.score < $1.score }
    }

    private func trim(_ clip: Clip, pace: MiraEditSettings.Pace, isOpening: Bool) -> Double {
        let minimum = min(clip.duration, isOpening ? 2 : 0.45)
        let target = max(minimum, clip.duration * pace.fraction)
        let analysis = clip.analysis
        let marks = analysis.hasMusic ? analysis.beats : analysis.pauses
        let choices = marks.filter { $0 >= minimum && $0 <= clip.duration }
        if let closest = choices.min(by: { abs($0 - target) < abs($1 - target) }) { return closest }
        if let word = analysis.words.first(where: { $0.start < target && $0.end > target }) {
            return min(clip.duration, word.end)
        }
        return target
    }
}
