import AVFoundation
import Foundation

extension MiraEditVersion {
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
        directory = Self.reviewDirectory(media: media, boardID: source.boardID)
    }

    static func reviewDirectory(media: MiraReelMedia, boardID: UUID) -> URL {
        media.directory.appendingPathComponent("EditReviews", isDirectory: true)
            .appendingPathComponent(boardID.uuidString, isDirectory: true)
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

    func prepareDirectory(keeping draft: MiraEditDraft?) throws {
        var folder = directory
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        let exports = (draft?.reviews ?? []).flatMap { [$0.current.export, $0.previous?.export].compactMap { $0 } }
        let kept = Set(exports.flatMap { [$0.filename, $0.coverFilename].compactMap { $0 } })
        for file in try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            where !kept.contains(file.lastPathComponent) {
            try manager.removeItem(at: file)
        }
    }

    func hasFiles(for export: MiraReelExport) -> Bool {
        let staged = MiraReelMedia(directory: directory)
        guard let cover = staged.coverURL(for: export) else { return false }
        return (try? staged.fileBytes(staged.url(for: export))) == export.bytes
            && (try? staged.fileBytes(cover)) != nil
    }

    func choose(_ export: MiraReelExport, accept: () async throws -> Bool) async throws -> Bool {
        let staged = MiraReelMedia(directory: directory)
        guard let cover = staged.coverURL(for: export), let destination = media.coverURL(for: export) else {
            throw MiraError.invalid("Mira could not open this cover.")
        }
        let manager = FileManager.default
        var linked: [URL] = []
        var accepted = false
        defer {
            if !accepted {
                for url in linked { try? manager.removeItem(at: url) }
            }
        }
        for (source, final) in [(cover, destination), (staged.url(for: export), media.url(for: export))] {
            if manager.fileExists(atPath: final.path) {
                guard try staged.fileBytes(source) == media.fileBytes(final) else {
                    throw MiraError.invalid("Mira could not save this version.")
                }
            } else {
                try manager.linkItem(at: source, to: final)
                linked.append(final)
            }
        }
        accepted = try await accept()
        return accepted
    }

    func discard(_ export: MiraReelExport) {
        let staged = MiraReelMedia(directory: directory)
        try? FileManager.default.removeItem(at: staged.url(for: export))
        if let cover = staged.coverURL(for: export) { try? FileManager.default.removeItem(at: cover) }
    }

    func clear() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func bestMoment(in moments: [MiraEditAnalysis.Moment], through end: Double) -> MiraEditAnalysis.Moment? {
        moments.filter { $0.time >= 0 && $0.time <= end }.max { $0.score < $1.score }
    }

    private func trim(_ clip: Clip, pace: MiraEditSettings.Pace, isOpening: Bool) -> Double {
        let minimum = min(isOpening ? 2 : 0.45, clip.duration * MiraEditSettings.Pace.fast.fraction)
        let target = max(minimum, clip.duration * pace.fraction)
        let tolerance = min(0.4, clip.duration * 0.07)
        let window = max(minimum, target - tolerance)...min(clip.duration, target + tolerance)
        let analysis = clip.analysis
        let marks = analysis.hasMusic ? analysis.beats : analysis.pauses
        let choices = marks.filter { window.contains($0) }
        if let closest = choices.min(by: { abs($0 - target) < abs($1 - target) }) { return closest }
        if let word = analysis.words.first(where: { $0.start < target && $0.end > target }) {
            if window.contains(word.end) { return word.end }
            if window.contains(word.start) { return word.start }
        }
        return target
    }
}
