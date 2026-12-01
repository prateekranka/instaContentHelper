import AVFoundation
import CoreImage
import Synchronization
import UIKit

extension MiraReelMedia {
    @MainActor func renderEdited(
        _ recipe: MiraRenderRecipe, into outputDirectory: URL, assets: [AVAsset]? = nil
    ) async throws -> MiraReelExport {
        let composition = AVMutableComposition()
        guard let edit = recipe.edit, !edit.segments.isEmpty,
            let audio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw MiraError.invalid("Mira could not set up the Reel.") }
        var cursor = CMTime.zero
        var instructions: [MiraEditInstruction] = []
        for segment in edit.segments {
            try Task.checkCancellation()
            guard recipe.cuts.indices.contains(segment.sourceIndex),
                segment.duration.isFinite, segment.duration > 0 else {
                throw MiraError.invalid("Mira could not read this edit.")
            }
            let cut = recipe.cuts[segment.sourceIndex]
            let asset: AVAsset
            if let assets { asset = assets[segment.sourceIndex] }
            else { asset = try await self.asset(for: cut.clip) }
            guard let source = try await asset.loadTracks(withMediaType: .video).first else {
                throw MiraError.invalid("Mira cannot read \(cut.clip.name). Pick that clip again.")
            }
            guard let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw MiraError.invalid("Mira could not set up the Reel.") }
            let sourceRange = try await Self.cutRange(for: cut.clip, seconds: cut.seconds, in: source.load(.timeRange))
            let duration = CMTimeMinimum(sourceRange.duration, MiraEditRenderer.time(segment.duration))
            let range = CMTimeRange(start: sourceRange.start, duration: duration)
            try video.insertTimeRange(range, of: source, at: cursor)
            if let sourceAudio = try await asset.loadTracks(withMediaType: .audio).first {
                let audioRange = try await sourceAudio.load(.timeRange).intersection(range)
                if audioRange.isValid, !audioRange.isEmpty {
                    try audio.insertTimeRange(audioRange, of: sourceAudio, at: cursor + (audioRange.start - range.start))
                }
            }
            let (orientation, size) = try await source.load(.preferredTransform, .naturalSize)
            let transform = CGAffineTransform(translationX: 0, y: size.height).scaledBy(x: 1, y: -1)
                .concatenating(Self.portraitTransform(orientation, size: size))
                .concatenating(CGAffineTransform(translationX: 0, y: Self.frameSize.height).scaledBy(x: 1, y: -1))
            let timeline = CMTimeRange(start: cursor, duration: duration)
            instructions.append(MiraEditInstruction(
                sourceTrackID: video.trackID, timeRange: timeline, transform: transform,
                punch: segment.punch, zoom: edit.zoom, words: segment.words,
                overlays: MiraEditRenderer.overlays(recipe: recipe, edit: edit, cut: cut,
                    segment: segment, start: cursor.seconds)))
            cursor = timeline.end
        }

        let layout = AVMutableVideoComposition()
        layout.renderSize = Self.frameSize
        layout.frameDuration = MiraEditRenderer.time(1.0 / 30)
        layout.instructions = instructions
        layout.customVideoCompositorClass = MiraEditCompositor.self

        let id = UUID()
        let manager = FileManager.default
        let staging = manager.temporaryDirectory.appendingPathComponent("MiraExport-\(id.uuidString)", isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: staging) }
        var movie = staging.appendingPathComponent("\(id.uuidString).mp4")
        var cover = staging.appendingPathComponent("\(id.uuidString).jpg")
        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality)
        else { throw MiraError.invalid("Mira could not start the export.") }
        exporter.videoComposition = layout
        exporter.shouldOptimizeForNetworkUse = true
        try await exporter.export(to: movie, as: .mp4)
        try Task.checkCancellation()
        try await MiraEditRenderer.cover(from: movie, at: max(0, min(edit.coverTime, cursor.seconds - 0.04)), to: cover)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try movie.setResourceValues(flags)
        try cover.setResourceValues(flags)
        let result = MiraReelExport(id: id, recipe: recipe, bytes: try fileBytes(movie))
        try Task.checkCancellation()
        try manager.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let savedCover = outputDirectory.appendingPathComponent(cover.lastPathComponent)
        try manager.moveItem(at: cover, to: savedCover)
        do {
            try manager.moveItem(at: movie, to: outputDirectory.appendingPathComponent(movie.lastPathComponent))
        } catch {
            try? manager.removeItem(at: savedCover)
            throw error
        }
        return result
    }
}

private enum MiraEditRenderer {
    static func time(_ seconds: Double) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: 600)
    }

    @MainActor static func cover(from movie: URL, at seconds: Double, to destination: URL) async throws {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: movie))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = MiraReelMedia.frameSize
        generator.requestedTimeToleranceBefore = time(0.05)
        generator.requestedTimeToleranceAfter = time(0.05)
        let image = try await generator.image(at: time(seconds)).image
        try Task.checkCancellation()
        guard let jpeg = UIImage(cgImage: image).jpegData(compressionQuality: 0.87) else {
            throw MiraError.invalid("Mira could not make a cover.")
        }
        try jpeg.write(to: destination, options: .atomic)
    }

    static func overlays(
        recipe: MiraRenderRecipe, edit: MiraEditTimeline, cut: MiraRenderRecipe.Cut,
        segment: MiraEditTimeline.Segment, start: Double
    ) -> [MiraEditOverlay] {
        [
            MiraEditOverlay(text: edit.showShotText ? cut.text : "", style: .shot, until: segment.duration),
            MiraEditOverlay(text: edit.hook, style: .hook, until: min(segment.duration, 2 - start)),
            MiraEditOverlay(text: recipe.extraText, style: .extra, until: segment.duration)
        ].filter { $0.until > 0 && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}

private struct MiraEditOverlay: Sendable {
    enum Style: Hashable, Sendable {
        case shot, word, hook, extra

        var layout: (frame: CGRect, font: CGFloat) {
            switch self {
            case .shot: (CGRect(x: 112, y: 815, width: 856, height: 260), 60)
            case .word: (CGRect(x: 112, y: 375, width: 856, height: 150), 72)
            case .hook: (CGRect(x: 112, y: 1220, width: 856, height: 352), 94)
            case .extra: (CGRect(x: 112, y: 120, width: 856, height: 230), 60)
            }
        }
    }

    let text: String
    let style: Style
    let until: Double
}

private final class MiraEditInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let sourceTrackID: CMPersistentTrackID
    let transform: CGAffineTransform
    let punch: Double?
    let zoom: Double
    let overlays: [MiraEditOverlay]
    let words: [MiraEditWord]

    let enablePostProcessing = false
    let containsTweening = true
    var requiredSourceTrackIDs: [NSValue]? { [NSNumber(value: sourceTrackID)] }
    let passthroughTrackID = kCMPersistentTrackID_Invalid

    init(
        sourceTrackID: CMPersistentTrackID, timeRange: CMTimeRange, transform: CGAffineTransform,
        punch: Double?, zoom: Double, words: [MiraEditWord], overlays: [MiraEditOverlay]
    ) {
        self.sourceTrackID = sourceTrackID
        self.timeRange = timeRange
        self.transform = transform
        self.punch = punch
        self.zoom = zoom
        self.overlays = overlays
        self.words = words.sorted { $0.start < $1.start }
    }

    func word(at time: Double) -> String? {
        var lower = 0
        var upper = words.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if words[middle].start <= time { lower = middle + 1 }
            else { upper = middle }
        }
        guard lower > 0, time < words[lower - 1].end else { return nil }
        return words[lower - 1].text
    }
}

private final class MiraEditCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    private let stamps = Mutex<[MiraEditOverlay.Style: (text: String, image: CIImage)]>([:])
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)

    var sourcePixelBufferAttributes: [String: any Sendable]? { requiredPixelBufferAttributesForRenderContext }
    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_32BGRA]]
    }

    private func stamp(_ text: String, style: MiraEditOverlay.Style) -> CIImage? {
        stamps.withLock { stamps in
            if let stamp = stamps[style], stamp.text == text { return stamp.image }
            let (frame, font) = style.layout
            guard let bitmap = MiraReelMedia.textImage(text, size: frame.size, font: font) else { return nil }
            let image = CIImage(cgImage: bitmap)
                .transformed(by: CGAffineTransform(translationX: frame.minX, y: frame.minY))
            stamps[style] = (text, image)
            return image
        }
    }

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        autoreleasepool {
            guard let instruction = request.videoCompositionInstruction as? MiraEditInstruction,
                let source = request.sourceFrame(byTrackID: instruction.sourceTrackID),
                let output = request.renderContext.newPixelBuffer() else {
                request.finish(with: MiraError.invalid("Mira could not draw a video frame."))
                return
            }
            let bounds = CGRect(origin: .zero, size: request.renderContext.size)
            let localTime = (request.compositionTime - instruction.timeRange.start).seconds
            var image = CIImage(cvPixelBuffer: source).transformed(by: instruction.transform)
            if let punch = instruction.punch {
                let weight = max(0, 1 - abs(localTime - punch) / 0.48)
                let scale = 1 + instruction.zoom * weight
                image = image.transformed(by: CGAffineTransform(
                    a: scale, b: 0, c: 0, d: scale, tx: bounds.midX * (1 - scale), ty: bounds.midY * (1 - scale)))
            }
            for overlay in instruction.overlays where localTime < overlay.until {
                if let text = stamp(overlay.text, style: overlay.style) { image = text.composited(over: image) }
            }
            if let word = instruction.word(at: localTime), let caption = stamp(word, style: .word) {
                image = caption.composited(over: image)
            }
            context.render(image, to: output, bounds: bounds, colorSpace: colorSpace)
            request.finish(withComposedVideoFrame: output)
        }
    }
}
