#if DEBUG && targetEnvironment(simulator)
@preconcurrency import AVFoundation
import Foundation

@MainActor
final class MiraCameraCaptureFixture {
    private let asset: AVURLAsset
    private let generator: AVAssetImageGenerator
    private let pipeline: MiraCameraCapturePipeline
    private let duration: Double
    private let landmarks: [MiraCameraLandmarks]
    private var preview: Task<Void, Never>?
    private var position = 0.0
    private var recording: (url: URL, start: Double, clock: ContinuousClock.Instant)?
    private var finish: Task<URL, any Error>?

    private init(asset: AVURLAsset, duration: Double, landmarks: [MiraCameraLandmarks],
                 pipeline: MiraCameraCapturePipeline) {
        self.asset = asset
        self.duration = duration
        self.landmarks = landmarks
        self.pipeline = pipeline
        generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
    }

    static func open(pipeline: MiraCameraCapturePipeline) async -> MiraCameraCaptureFixture? {
        guard let url = Bundle.main.url(forResource: "MiraCameraFixture", withExtension: "mov"),
            let sampleURL = Bundle.main.url(forResource: "MiraCameraFixtureLandmarks", withExtension: "json"),
            let data = try? Data(contentsOf: sampleURL),
            let landmarks = try? JSONDecoder().decode([MiraCameraLandmarks].self, from: data)
        else { return nil }
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration).seconds, duration.isFinite, duration > 6,
            landmarks.count == Int((duration * 4).rounded())
        else { return nil }
        return Self(asset: asset, duration: duration, landmarks: landmarks, pipeline: pipeline)
    }

    func play(_ frame: @escaping (CGImage, MiraCameraFrameReport) -> Void) {
        preview?.cancel()
        preview = Task { [weak self] in
            let start = ContinuousClock.now
            while !Task.isCancelled, let self {
                let elapsed = start.duration(to: .now).components
                let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
                position = seconds.truncatingRemainder(dividingBy: duration)
                let time = CMTime(seconds: position, preferredTimescale: 600)
                do {
                    let result = try await generator.image(at: time)
                    let sample = min(landmarks.count - 1, max(0, Int((result.actualTime.seconds * 4).rounded())))
                    let size = CGSize(width: result.image.width, height: result.image.height)
                    let report = await pipeline.inspectFixture(landmarks[sample], imageSize: size)
                    guard !Task.isCancelled else { return }
                    frame(result.image, report)
                    try await Task.sleep(for: .milliseconds(250))
                } catch { return }
            }
        }
    }

    func startRecording(to url: URL) throws {
        guard recording == nil else { throw MiraCameraFailure.capture }
        finish = nil
        recording = (url, position, .now)
    }

    func finishRecording() async throws -> URL {
        if let finish { return try await finish.value }
        guard let recording else { throw MiraCameraFailure.recording }
        self.recording = nil
        preview?.cancel()
        preview = nil
        let elapsed = recording.clock.duration(to: .now).components
        let length = max(0.1, Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18)
        let finish = Task {
            let composition = AVMutableComposition()
            guard let source = try await asset.loadTracks(withMediaType: .video).first,
                let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw MiraCameraFailure.recording }
            video.preferredTransform = try await source.load(.preferredTransform)
            let range = try await source.load(.timeRange)
            var offset = CMTime(seconds: recording.start, preferredTimescale: 600)
            let end = CMTime(seconds: length, preferredTimescale: 600)
            var cursor = CMTime.zero
            while cursor < end {
                try Task.checkCancellation()
                if offset >= range.duration { offset = .zero }
                let part = min(end - cursor, range.duration - offset)
                guard part > .zero else { throw MiraCameraFailure.recording }
                try video.insertTimeRange(CMTimeRange(start: range.start + offset, duration: part), of: source, at: cursor)
                cursor = cursor + part
                offset = .zero
            }
            guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough)
            else { throw MiraCameraFailure.recording }
            try await exporter.export(to: recording.url, as: .mov)
            return recording.url
        }
        self.finish = finish
        return try await finish.value
    }

    func close() {
        preview?.cancel()
        preview = nil
        generator.cancelAllCGImageGeneration()
        recording = nil
        finish?.cancel()
        finish = nil
    }
}
#endif
