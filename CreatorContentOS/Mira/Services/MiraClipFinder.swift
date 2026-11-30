@preconcurrency import AVFoundation
import Photos
@preconcurrency import Speech
import UIKit
import Vision

enum MiraClipFinder {
    private struct LocalAsset: @unchecked Sendable {
        let asset: AVAsset?
    }

    static func photoAccess() async -> PHAuthorizationStatus {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status != .notDetermined { return status }
        return await PHPhotoLibrary.requestAuthorization(for: .readWrite)
    }

    static func scan(
        from start: Date, until end: Date, excluding usedSources: Set<String>, language: String, useSpeech: Bool
    ) async -> [MiraClipFinderCandidate] {
        guard canReadPhotos, start < end else { return [] }
        let options = PHFetchOptions()
        options.predicate = NSPredicate(
            format: "creationDate >= %@ AND creationDate < %@ AND duration > 1", start as NSDate, end as NSDate)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        let photos = PHAsset.fetchAssets(with: .video, options: options)
        var candidates: [MiraClipFinderCandidate] = []
        var trySpeech = useSpeech
        var recognizer: SFSpeechRecognizer?
        for index in 0..<photos.count {
            guard !Task.isCancelled, canReadPhotos else { return [] }
            let photo = photos.object(at: index)
            guard !usedSources.contains(photo.localIdentifier), let createdAt = photo.creationDate,
                let asset = await localAsset(photo),
                let source = try? await asset.loadTracks(withMediaType: .video).first,
                let range = try? await source.load(.timeRange),
                range.duration.seconds.isFinite, range.duration.seconds > 1 else { continue }

            var words: [MiraClipFinderWord]?
            if (trySpeech || recognizer != nil),
                let audio = try? await asset.loadTracks(withMediaType: .audio).first,
                let audioRange = try? await audio.load(.timeRange) {
                let audibleRange = audioRange.intersection(range)
                if audibleRange.duration.seconds > 0 {
                    if trySpeech {
                        trySpeech = false
                        recognizer = await onDeviceRecognizer(locale: language)
                    }
                    if let recognizer {
                        words = await transcription(
                            asset, track: audio, range: audibleRange, videoRange: range, recognizer: recognizer)
                    }
                }
            }

            guard !Task.isCancelled, canReadPhotos else { return [] }
            let frames = await sampleFrames(asset, range: range)
            let name = PHAssetResource.assetResources(for: photo).first { $0.type == .video }?.originalFilename
                ?? "Video"
            candidates.append(MiraClipFinderCandidate(
                sourceID: photo.localIdentifier, name: name, duration: range.duration.seconds,
                createdAt: createdAt, words: words, frames: frames))
        }
        return candidates
    }

    static func localAsset(_ id: String) async -> AVAsset? {
        guard canReadPhotos,
            let photo = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject,
            photo.mediaType == .video else { return nil }
        return await localAsset(photo)
    }

    static func thumbnail(_ id: String, at offset: Double? = nil) async -> UIImage? {
        guard let asset = await localAsset(id),
            let track = try? await asset.loadTracks(withMediaType: .video).first,
            let range = try? await track.load(.timeRange),
            range.duration.seconds.isFinite, range.duration.seconds > 0 else { return nil }
        let generator = frameGenerator(asset, maxSize: 320)
        let seconds = min(max(0, offset ?? range.duration.seconds / 2), max(0, range.duration.seconds - 0.1))
        let time = range.start + CMTime(seconds: seconds, preferredTimescale: 600)
        guard let frame = try? await generator.image(at: time) else { return nil }
        return UIImage(cgImage: frame.image)
    }

    private static var canReadPhotos: Bool {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        return status == .authorized || status == .limited
    }

    private static func localAsset(_ photo: PHAsset) async -> AVAsset? {
        guard !Task.isCancelled else { return nil }
        let options = PHVideoRequestOptions()
        options.version = .original
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = false
        let manager = PHImageManager.default()
        let (assets, continuation) = AsyncStream<LocalAsset>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let request = manager.requestAVAsset(forVideo: photo, options: options) { asset, _, _ in
            continuation.yield(LocalAsset(asset: asset))
            continuation.finish()
        }
        continuation.onTermination = {
            if case .cancelled = $0 { manager.cancelImageRequest(request) }
        }
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            continuation.finish()
            manager.cancelImageRequest(request)
        }
        defer { timeout.cancel() }
        var iterator = assets.makeAsyncIterator()
        return await iterator.next()?.asset
    }

    private static func onDeviceRecognizer(locale: String) async -> SFSpeechRecognizer? {
        guard !Task.isCancelled else { return nil }
        let status = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { @Sendable status in
                continuation.resume(returning: status)
            }
        }
        guard !Task.isCancelled, status == .authorized else { return nil }
        for identifier in speechLocales(for: locale) {
            if let recognizer = SFSpeechRecognizer(locale: Locale(identifier: identifier)),
                recognizer.supportsOnDeviceRecognition, recognizer.isAvailable {
                return recognizer
            }
        }
        return nil
    }

    private static func speechLocales(for language: String) -> [String] {
        switch language.lowercased() {
        case "hindi":
            ["hi-IN"]
        case "hinglish":
            ["en-IN", "hi-IN", "en-US"]
        case "english":
            Array(Locale.preferredLanguages.filter { Locale(identifier: $0).language.languageCode == .english }.prefix(1))
                + ["en-IN", "en-US"]
        default:
            [language]
        }
    }

    private static func transcription(
        _ asset: AVAsset, track: AVAssetTrack, range: CMTimeRange, videoRange: CMTimeRange,
        recognizer: SFSpeechRecognizer
    ) async -> [MiraClipFinderWord]? {
        let length = range.duration.seconds
        guard length.isFinite, length > 0 else { return nil }
        var words: [MiraClipFinderWord] = []
        var receivedTranscript = false
        var offset = 0.0
        while offset < length, !Task.isCancelled, recognizer.supportsOnDeviceRecognition, recognizer.isAvailable {
            let chunkStart = range.start + CMTime(seconds: offset, preferredTimescale: 600)
            let chunkRange = CMTimeRange(start: chunkStart,
                duration: CMTimeMinimum(range.end - chunkStart, CMTime(seconds: 45, preferredTimescale: 600)))
            if let result = await recognize(asset, track: track, range: chunkRange,
                videoStart: videoRange.start, recognizer: recognizer) {
                receivedTranscript = true
                for word in result {
                    let duplicate = words.suffix(12).contains {
                        abs($0.start - word.start) < 0.3 && $0.text.caseInsensitiveCompare(word.text) == .orderedSame
                    }
                    if !duplicate { words.append(word) }
                }
            }
            if length - offset <= 45 { break }
            offset += 43
        }
        guard receivedTranscript, !Task.isCancelled else { return nil }
        return words.sorted { $0.start < $1.start }
    }

    private static func recognize(
        _ asset: AVAsset, track: AVAssetTrack, range: CMTimeRange, videoStart: CMTime,
        recognizer: SFSpeechRecognizer
    ) async -> [MiraClipFinderWord]? {
        guard recognizer.supportsOnDeviceRecognition, recognizer.isAvailable,
            let reader = try? AVAssetReader(asset: asset) else { return nil }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVNumberOfChannelsKey: 1,
            AVSampleRateKey: 16_000,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ])
        guard reader.canAdd(output) else { return nil }
        output.alwaysCopiesSampleData = false
        reader.add(output)
        reader.timeRange = range
        guard reader.startReading() else { return nil }
        defer { if reader.status == .reading { reader.cancelReading() } }
        guard let first = output.copyNextSampleBuffer() else { return nil }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.taskHint = .dictation
        let firstTime = (first.presentationTimeStamp - videoStart).seconds
        let base = firstTime.isFinite ? firstTime : (range.start - videoStart).seconds
        let end = (range.end - videoStart).seconds
        let (transcripts, continuation) = AsyncStream<[MiraClipFinderWord]>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let recognition = recognizer.recognitionTask(with: request) { @Sendable result, error in
            if let result, result.isFinal {
                continuation.yield(result.bestTranscription.segments.compactMap { segment in
                    let start = max(0, base + segment.timestamp)
                    let finish = min(end, base + segment.timestamp + segment.duration)
                    guard start.isFinite, finish.isFinite, finish > start else { return nil }
                    return MiraClipFinderWord(text: segment.substring, start: start, end: finish)
                })
                continuation.finish()
            } else if error != nil {
                continuation.finish()
            }
        }
        let deadline = ContinuousClock.now + .seconds(12)
        let timeout = Task {
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            continuation.finish()
        }
        defer {
            timeout.cancel()
            recognition.cancel()
        }
        request.appendAudioSampleBuffer(first)
        while !Task.isCancelled, ContinuousClock.now < deadline, let buffer = output.copyNextSampleBuffer() {
            request.appendAudioSampleBuffer(buffer)
        }
        request.endAudio()
        guard reader.status == .completed, !Task.isCancelled else { return nil }
        var iterator = transcripts.makeAsyncIterator()
        return await iterator.next()
    }

    private static func frameGenerator(_ asset: AVAsset, maxSize: CGFloat) -> AVAssetImageGenerator {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxSize, height: maxSize)
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 20)
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 20)
        return generator
    }

    private static func sampleFrames(_ asset: AVAsset, range: CMTimeRange) async -> [MiraClipFinderFrame] {
        let generator = frameGenerator(asset, maxSize: 480)
        let length = range.duration.seconds
        let count = Int(min(16, max(5, ceil(length))))
        var frames: [MiraClipFinderFrame] = []
        for index in 0..<count {
            guard !Task.isCancelled else { return [] }
            let seconds = (Double(index) + 0.5) * length / Double(count)
            let time = range.start + CMTime(seconds: seconds, preferredTimescale: 600)
            guard let image = try? await generator.image(at: time).image,
                let framing = framing(image) else { continue }
            let neighborTime = CMTimeMinimum(range.end - CMTime(value: 1, timescale: 30),
                time + CMTime(value: 6, timescale: 25))
            let neighbor = try? await generator.image(at: neighborTime).image
            let motion = neighbor.flatMap { motionBetween(image, $0) } ?? 1
            frames.append(MiraClipFinderFrame(time: seconds, framing: framing, motion: motion))
        }
        return frames
    }

    private static func framing(_ image: CGImage) -> MiraClipFinderFraming? {
        let pose = VNDetectHumanBodyPoseRequest()
        let faces = VNDetectFaceRectanglesRequest()
        let people = VNDetectHumanRectanglesRequest()
        people.upperBodyOnly = true
        let handler = VNImageRequestHandler(cgImage: image)
        do { try handler.perform([pose, faces, people]) } catch { return nil }
        let face = faces.results?.max { $0.boundingBox.height < $1.boundingBox.height }
        if let face, face.boundingBox.height >= 0.36 { return .face }
        if let body = pose.results?.first,
            let points = try? body.recognizedPoints(.all) {
            let shoulders = [.leftShoulder, .rightShoulder].contains { (points[$0]?.confidence ?? 0) >= 0.25 }
            let ankles = [.leftAnkle, .rightAnkle].contains { (points[$0]?.confidence ?? 0) >= 0.25 }
            if shoulders && ankles { return .fullBody }
            if shoulders { return .chestUp }
        }
        if people.results?.isEmpty == false { return .chestUp }
        return face == nil ? .noPerson : .face
    }

    private static func motionBetween(_ first: CGImage, _ second: CGImage) -> Double? {
        let size = 24
        let count = size * size
        let colorSpace = CGColorSpaceCreateDeviceGray()
        let bitmapInfo = CGImageAlphaInfo.none.rawValue
        guard let a = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                bytesPerRow: size, space: colorSpace, bitmapInfo: bitmapInfo),
            let b = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                bytesPerRow: size, space: colorSpace, bitmapInfo: bitmapInfo),
            let aPixels = a.data?.assumingMemoryBound(to: UInt8.self),
            let bPixels = b.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: size, height: size)
        a.draw(first, in: rect)
        b.draw(second, in: rect)
        var difference = 0
        for i in 0..<count {
            difference += abs(Int(aPixels[i]) - Int(bPixels[i]))
        }
        return Double(difference) / Double(count * 255)
    }
}
