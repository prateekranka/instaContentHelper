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
    private var export: AVAssetExportSession?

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

    func play(_ frame: @escaping (CGImage, MiraCameraCue?) -> Void) {
        preview?.cancel()
        preview = Task { [weak self] in
            let start = ContinuousClock.now
            while !Task.isCancelled, let self {
                let elapsed = start.duration(to: .now).components
                let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
                position = min(seconds, duration - 0.25)
                let time = CMTime(seconds: position, preferredTimescale: 600)
                do {
                    let result = try await generator.image(at: time)
                    let sample = min(landmarks.count - 1, max(0, Int((result.actualTime.seconds * 4).rounded())))
                    let size = CGSize(width: result.image.width, height: result.image.height)
                    let cue = await pipeline.inspectFixture(landmarks[sample], imageSize: size)
                    guard !Task.isCancelled else { return }
                    frame(result.image, cue)
                    try await Task.sleep(for: .milliseconds(250))
                } catch { return }
            }
        }
    }

    func startRecording(to url: URL) throws {
        guard recording == nil else { throw MiraCameraFailure.capture }
        recording = (url, min(position, 5.5), .now)
    }

    func stopRecording() async throws {
        guard let recording, let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough)
        else { throw MiraCameraFailure.recording }
        self.recording = nil
        export = exporter
        defer { export = nil }
        let elapsed = recording.clock.duration(to: .now).components
        let length = min(duration - recording.start, max(0.6, Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18))
        exporter.timeRange = CMTimeRange(
            start: CMTime(seconds: recording.start, preferredTimescale: 600),
            duration: CMTime(seconds: length, preferredTimescale: 600)
        )
        try await exporter.export(to: recording.url, as: .mov)
        preview?.cancel()
        preview = nil
    }

    func close() {
        preview?.cancel()
        preview = nil
        generator.cancelAllCGImageGeneration()
        recording = nil
        export?.cancelExport()
    }
}
#endif
