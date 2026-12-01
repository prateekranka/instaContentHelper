@preconcurrency import AVFoundation
import SoundAnalysis
@preconcurrency import Speech
import Synchronization
import Vision

struct MiraEditAnalysis: Sendable {
    struct ReadOnlyAsset: @unchecked Sendable { let value: AVAsset }

    let words: [MiraEditWord]
    let beats: [Double]
    let pauses: [Double]
    let hasMusic: Bool
    struct Moment: Sendable {
        let time: Double
        let score: Double
    }

    let speakingMoments: [Moment]
    let coverMoments: [Moment]

    @MainActor static func speechLocale(for language: MiraLanguage) async -> String? {
        let locales: [String]
        switch language {
        case .english: locales = ["en-IN", "en-US"]
        case .hindi: locales = ["hi-IN"]
        case .hinglish: locales = ["en-IN", "hi-IN", "en-US"]
        }
        let recognizers = locales.compactMap { SFSpeechRecognizer(locale: Locale(identifier: $0)) }
        guard recognizers.contains(where: \.supportsOnDeviceRecognition) else { return nil }
        let authorization: SFSpeechRecognizerAuthorizationStatus
        if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
            authorization = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { @Sendable status in continuation.resume(returning: status) }
            }
        } else {
            authorization = SFSpeechRecognizer.authorizationStatus()
        }
        guard authorization == .authorized, !Task.isCancelled else { return nil }
        return recognizers.first { $0.supportsOnDeviceRecognition && $0.isAvailable }?.locale.identifier
    }

    static func analyze(_ source: ReadOnlyAsset, range: CMTimeRange, speechLocale: String?) async throws -> Self {
        let asset = source.value
        let duration = range.duration.seconds
        guard duration.isFinite, duration > 0 else { throw MiraError.invalid("This clip has no playable duration.") }
        async let frames = sampleFrames(asset, range: range)
        async let sound = MiraEditSound.analyze(asset, range: range, speechLocale: speechLocale)
        let (samples, audio) = try await (frames, sound)
        try Task.checkCancellation()

        let cover = samples.map { Moment(time: $0.time, score: $0.coverScore) }
        let facesWhileSpeaking = samples.filter { frame in
            audio.words.contains { $0.start - 0.09 <= frame.time && frame.time <= $0.end + 0.09 }
        }.map { frame in
            Moment(time: frame.time, score: frame.faceScore + audio.energy(near: frame.time))
        }
        let words = audio.words.map { Moment(time: $0.midpoint, score: audio.energy(near: $0.midpoint)) }
        return Self(words: audio.words, beats: audio.beats, pauses: audio.pauses, hasMusic: audio.hasMusic,
            speakingMoments: facesWhileSpeaking + words, coverMoments: cover)
    }

    private struct Frame: Sendable {
        let time: Double
        let coverScore: Double
        let faceScore: Double
    }

    private static func sampleFrames(_ asset: AVAsset, range: CMTimeRange) async throws -> [Frame] {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 360, height: 360)
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 20)
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 20)
        let duration = range.duration.seconds
        let sampleCount = Int(min(8, max(3, ceil(duration * 2))))
        var frames: [Frame] = []
        for index in 0..<sampleCount {
            try Task.checkCancellation()
            let seconds = duration * (Double(index) + 0.5) / Double(sampleCount)
            let target = range.start + CMTime(seconds: seconds, preferredTimescale: 600)
            guard let frame = try? await generator.image(at: target) else { continue }
            let time = (frame.actualTime - range.start).seconds
            guard time.isFinite, time >= 0, time < duration else { continue }

            let aesthetics = VNCalculateImageAestheticsScoresRequest()
            let faces = VNDetectFaceCaptureQualityRequest()
            let people = VNDetectHumanRectanglesRequest()
            people.upperBodyOnly = false
            let handler = VNImageRequestHandler(cgImage: frame.image)
            try? handler.perform([aesthetics, faces, people])

            let face = Double(faces.results?.compactMap(\.faceCaptureQuality).max() ?? 0)
            let body = people.results?.map { Double($0.confidence) }.max() ?? 0
            let appearance = Double(aesthetics.results?.first?.overallScore ?? 0)
            let edgePenalty = 0.06 * abs(time / duration - 0.5)
            let score = appearance + 0.32 * face + 0.08 * body - edgePenalty
            frames.append(Frame(time: time, coverScore: score, faceScore: face))
        }
        return frames
    }
}

private extension MiraEditWord {
    var midpoint: Double { (start + end) / 2 }
}

private struct MiraEditSound: Sendable {
    private static let sampleRate = 16_000.0
    private static let window = 0.02
    private var offset = 0.0
    private var levels: [Double] = []
    private(set) var words: [MiraEditWord] = []
    private(set) var beats: [Double] = []
    private(set) var pauses: [Double] = []
    private(set) var hasMusic = false

    static func analyze(_ asset: AVAsset, range: CMTimeRange, speechLocale: String?) async throws -> Self {
        var sound = Self()
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
            let trackRange = try? await track.load(.timeRange) else { return sound }
        let audible = trackRange.intersection(range)
        guard let buffer = try extract(asset, track: track, range: audible) else { return sound }

        sound.offset = (audible.start - range.start).seconds
        let envelope = measure(buffer)
        sound.levels = envelope.levels
        guard (sound.levels.max() ?? 0) > 0.0001 else { return sound }

        if let speechLocale {
            sound.words = await transcribe(buffer, levels: sound.levels, locale: speechLocale, offset: sound.offset)
        }
        try Task.checkCancellation()
        sound.hasMusic = await detectsMusic(buffer)
        try Task.checkCancellation()
        if sound.hasMusic {
            sound.beats = estimateBeats(envelope.bass).map { sound.offset + $0 }
        } else {
            sound.pauses = sound.pauseTimes()
        }
        return sound
    }

    private static func extract(_ asset: AVAsset, track: AVAssetTrack, range: CMTimeRange) throws -> AVAudioPCMBuffer? {
        let duration = range.duration.seconds
        guard duration.isFinite, duration > 0, duration <= 181,
            let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
            let reader = try? AVAssetReader(asset: asset) else { return nil }

        let frameCount = Int((duration * sampleRate).rounded(.up))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameCount)),
            let samples = buffer.floatChannelData?[0] else { return nil }
        samples.update(repeating: 0, count: frameCount)
        buffer.frameLength = AVAudioFrameCount(frameCount)

        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVNumberOfChannelsKey: 1,
            AVSampleRateKey: sampleRate,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ])
        guard reader.canAdd(output) else { return nil }
        output.alwaysCopiesSampleData = false
        reader.add(output)
        reader.timeRange = range
        guard reader.startReading() else { return nil }
        defer { if reader.status == .reading { reader.cancelReading() } }

        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            let position = (sample.presentationTimeStamp - range.start).seconds * sampleRate
            guard position.isFinite, position > -Double(sample.numSamples), position < Double(frameCount) else { continue }
            let start = Int(position.rounded())
            let leading = max(0, -start)
            let destination = max(0, start)
            let count = min(sample.numSamples - leading, frameCount - destination)
            guard count > 0 else { continue }
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: 1, mDataByteSize: UInt32(count * MemoryLayout<Float>.stride),
                mData: UnsafeMutableRawPointer(samples.advanced(by: destination))))
            guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: Int32(leading),
                frameCount: Int32(count), into: &list) == noErr else { return nil }
        }
        return reader.status == .completed ? buffer : nil
    }

    private static func measure(_ buffer: AVAudioPCMBuffer) -> (levels: [Double], bass: [Double]) {
        guard let samples = buffer.floatChannelData?[0] else { return ([], []) }
        let hop = Int(window * sampleRate)
        let length = Int(buffer.frameLength)
        var levels: [Double] = []
        var bass: [Double] = []
        var low: Float = 0
        for start in stride(from: 0, to: length, by: hop) {
            let end = min(length, start + hop)
            var sum: Float = 0
            var lowSum: Float = 0
            for index in start..<end {
                let sample = samples[index]
                low += 0.065 * (sample - low)
                sum += sample * sample
                lowSum += low * low
            }
            let count = Double(end - start)
            levels.append(sqrt(Double(sum) / count))
            bass.append(sqrt(Double(lowSum) / count))
        }
        return (levels, bass)
    }

    func energy(near moment: Double) -> Double {
        let index = Int((moment - offset) / Self.window)
        let first = max(0, index - 4)
        let end = min(levels.count, index + 5)
        guard first < end else { return 0 }
        return min(1, (levels[first..<end].max() ?? 0) * 4)
    }

    private func pauseTimes() -> [Double] {
        let spokenPauses = zip(words, words.dropFirst()).compactMap { earlier, later -> Double? in
            later.start - earlier.end >= 0.16 ? (earlier.end + later.start) / 2 : nil
        }
        guard let typicalLevel = levels.sorted().dropFirst(levels.count * 3 / 4).first else {
            return spokenPauses
        }
        let threshold = max(0.002, typicalLevel * 0.16)
        var quietSince = 0
        var times = spokenPauses
        for index in 0...levels.count {
            if index < levels.count, levels[index] < threshold { continue }
            if index - quietSince >= 9 {
                let time = offset + Double(quietSince + index) * Self.window / 2
                if !words.contains(where: { $0.start < time && time < $0.end }) {
                    times.append(time)
                }
            }
            quietSince = index + 1
        }
        return times.sorted()
    }

    private static func estimateBeats(_ levels: [Double]) -> [Double] {
        guard levels.count > 12 else { return [] }
        let logLevels = levels.map { log1p(80 * $0) }
        let onsets = logLevels.indices.map { index in
            max(0, logLevels[index] - logLevels[max(0, index - 2)])
        }
        let sorted = onsets.sorted()
        let threshold = max(0.035, sorted[sorted.count * 9 / 10])
        let peaks = (2..<(onsets.count - 2)).filter { index in
            onsets[index] >= threshold && onsets[index] == onsets[(index - 2)...(index + 2)].max()
        }
        var separated: [Int] = []
        for peak in peaks {
            if let previous = separated.last, peak - previous < 10 {
                if onsets[peak] > onsets[previous] { separated[separated.count - 1] = peak }
            } else {
                separated.append(peak)
            }
        }
        guard separated.count >= 2 else { return separated.map { Double($0) * window } }

        let periods = 16..<max(17, min(50, onsets.count / 3))
        func strength(at index: Int) -> Double {
            let first = max(0, index - 2)
            let end = min(onsets.count - 1, index + 2)
            return onsets[first...end].max() ?? 0
        }
        let candidates = periods.map { period in
            let score = separated.reduce(0.0) { total, peak in
                let next = peak + period
                return next < onsets.count ? total + onsets[peak] * strength(at: next) : total
            }
            return (period, score)
        }
        guard let (period, score) = candidates.max(by: { $0.1 < $1.1 }), score > 0.04 else {
            return separated.map { Double($0) * window }
        }
        let phases = (0..<period).map { phase in
            separated.filter { peak in
                let distance = abs(peak % period - phase)
                return min(distance, period - distance) <= 3
            }
        }
        let aligned = phases.max { first, second in
            first.reduce(0) { $0 + onsets[$1] } < second.reduce(0) { $0 + onsets[$1] }
        } ?? []
        let chosen = aligned.count >= 3 ? aligned : separated
        return chosen.map { Double($0) * window }
    }

    private static func transcribe(
        _ buffer: AVAudioPCMBuffer, levels: [Double], locale: String, offset: Double
    ) async -> [MiraEditWord] {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized,
            let recognizer = SFSpeechRecognizer(locale: Locale(identifier: locale)),
            recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else { return [] }
        let last = Int(buffer.frameLength)
        let chunkLength = Int(44 * sampleRate)
        var words: [MiraEditWord] = []
        let samplesPerLevel = Int(window * sampleRate)
        for start in stride(from: 0, to: last, by: chunkLength - Int(sampleRate)) {
            guard !Task.isCancelled else { break }
            let end = min(start + chunkLength, last)
            let firstLevel = start / samplesPerLevel
            let endLevel = min(levels.count, (end + samplesPerLevel - 1) / samplesPerLevel)
            if firstLevel < endLevel, levels[firstLevel..<endLevel].contains(where: { $0 > 0.0001 }),
                let audio = slice(buffer, start: start, end: end) {
                let base = offset + Double(start) / sampleRate
                let output = await recognize(audio, recognizer: recognizer, offset: base)
                let lastWordEnd = words.last?.end ?? -.infinity
                words += output.filter { $0.midpoint > lastWordEnd }
            }
            if end == last { break }
        }
        return words
    }

    private static func recognize(_ audio: AVAudioPCMBuffer, recognizer: SFSpeechRecognizer, offset: Double) async -> [MiraEditWord] {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.taskHint = .dictation
        let (results, continuation) = AsyncStream<[MiraEditWord]>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let limit = offset + Double(audio.frameLength) / sampleRate
        let recognition = recognizer.recognitionTask(with: request) { @Sendable result, error in
            if let result, result.isFinal {
                let words = result.bestTranscription.segments.flatMap { segment -> [MiraEditWord] in
                    let start = offset + segment.timestamp
                    let end = min(limit, start + max(0.07, segment.duration))
                    let tokens = segment.substring.split(whereSeparator: \.isWhitespace)
                    guard start.isFinite, start >= offset, end.isFinite, start < end, !tokens.isEmpty else { return [] }
                    let step = (end - start) / Double(tokens.count)
                    return tokens.enumerated().map { index, token in
                        MiraEditWord(text: String(token), start: start + Double(index) * step,
                            end: start + Double(index + 1) * step)
                    }
                }
                continuation.yield(words)
                continuation.finish()
            } else if error != nil {
                continuation.finish()
            }
        }
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            continuation.finish()
        }
        defer {
            timeout.cancel()
            recognition.cancel()
        }
        request.append(audio)
        request.endAudio()
        var iterator = results.makeAsyncIterator()
        return await iterator.next() ?? []
    }

    private static func detectsMusic(_ buffer: AVAudioPCMBuffer) async -> Bool {
        let length = Int(buffer.frameLength)
        guard let request = try? SNClassifySoundRequest(classifierIdentifier: .version1) else { return false }
        let analyzer = SNAudioStreamAnalyzer(format: buffer.format)
        let (results, continuation) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let observer = MiraEditMusicObserver(continuation: continuation)
        do { try analyzer.add(request, withObserver: observer) } catch { return false }
        defer { analyzer.removeAllRequests() }
        let framesPerChunk = Int(2 * sampleRate)
        for start in stride(from: 0, to: length, by: framesPerChunk) {
            if observer.hasMusic { return true }
            guard !Task.isCancelled,
                let chunk = slice(buffer, start: start, end: min(length, start + framesPerChunk)) else { return false }
            analyzer.analyze(chunk, atAudioFramePosition: AVAudioFramePosition(start))
        }
        analyzer.completeAnalysis()
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            continuation.finish()
        }
        defer { timeout.cancel() }
        var iterator = results.makeAsyncIterator()
        let detected = await iterator.next() ?? false
        return withExtendedLifetime(observer) { detected }
    }

    private static func slice(_ buffer: AVAudioPCMBuffer, start: Int, end: Int) -> AVAudioPCMBuffer? {
        if start == 0, end == Int(buffer.frameLength) { return buffer }
        let count = end - start
        guard count > 0, let source = buffer.floatChannelData?[0],
            let piece = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: AVAudioFrameCount(count)),
            let destination = piece.floatChannelData?[0] else { return nil }
        destination.update(from: source.advanced(by: start), count: count)
        piece.frameLength = AVAudioFrameCount(count)
        return piece
    }
}

private final class MiraEditMusicObserver: NSObject, SNResultsObserving {
    private let continuation: AsyncStream<Bool>.Continuation
    private let detected = Mutex(false)
    var hasMusic: Bool { detected.withLock { $0 } }

    init(continuation: AsyncStream<Bool>.Continuation) {
        self.continuation = continuation
    }

    func request(_ request: any SNRequest, didProduce result: any SNResult) {
        guard let result = result as? SNClassificationResult,
            result.classifications.contains(where: {
                $0.confidence >= 0.55 && ($0.identifier == "music" || $0.identifier == "musical_instrument")
            }) else { return }
        detected.withLock { $0 = true }
        continuation.yield(true)
        continuation.finish()
    }

    func request(_ request: any SNRequest, didFailWithError error: any Error) {
        continuation.finish()
    }

    func requestDidComplete(_ request: any SNRequest) {
        continuation.finish()
    }
}
