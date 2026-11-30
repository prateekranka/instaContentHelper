@preconcurrency import AVFoundation
import Foundation
@preconcurrency import Speech
import Synchronization
import UIKit

actor MiraHistoryWatcher {
    static let shared = MiraHistoryWatcher()

    private static let workingDirectory = FileManager.default.temporaryDirectory
        .appending(path: "mira-history-watch", directoryHint: .isDirectory)
    private static let launchCleanup: Void = { try? clearTemporaryMedia() }()
    private var isWorking = false

    private struct Evidence {
        var frames: [String] = []
        var transcript: String?
    }

    static func cleanAtLaunch() {
        _ = launchCleanup
    }

    func watchNext(using service: MiraHistoryService, language: MiraLanguage) async -> Bool {
        guard !isWorking, !Task.isCancelled else { return false }
        isWorking = true
        defer { isWorking = false }
        do {
            try Self.clearTemporaryMedia()
            guard let reel = try await service.nextReel() else { return false }
            let origin = MiraHistoryMediaOrigin(service: service)
            let evidence: Evidence
            if let url = reel.mediaURL, reel.frameLimit > 0, origin.permits(url) {
                let speechLocale: String? = if origin.deniesSpeech { nil } else {
                    await MiraHistorySpeech.authorizedLocale(for: language)
                }
                try Task.checkCancellation()
                evidence = try await extract(
                    url, frameLimit: min(reel.frameLimit, 6),
                    speechLocale: speechLocale, origin: origin)
            } else {
                evidence = Evidence()
            }
            try Task.checkCancellation()
            try await service.submit(reel, frames: evidence.frames, transcript: evidence.transcript)
            return true
        } catch {
            return false
        }
    }

    private func extract(
        _ url: URL, frameLimit: Int, speechLocale: String?, origin: MiraHistoryMediaOrigin
    ) async throws -> Evidence {
        let directory = Self.workingDirectory
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: false,
            attributes: [.protectionKey: FileProtectionType.complete])
        defer { try? Self.clearTemporaryMedia() }

        let movie = directory.appending(path: "reel.mp4")
        guard try await download(url, to: movie, origin: origin) else {
            try Self.clearTemporaryMedia()
            return Evidence()
        }
        let sound = directory.appending(path: "reel.m4a")
        let frames = await pictures(from: movie, limit: frameLimit)
        try Task.checkCancellation()
        let hasSound = if speechLocale != nil { await extractAudio(from: movie, to: sound) } else { false }
        try FileManager.default.removeItem(at: movie)
        try Task.checkCancellation()
        let transcript: String? = if let speechLocale, hasSound {
            await MiraHistorySpeech.recognize(file: sound, locale: speechLocale)
        } else {
            nil
        }
        try Self.clearTemporaryMedia()
        return Evidence(frames: frames, transcript: transcript)
    }

    private static func clearTemporaryMedia() throws {
        do {
            try FileManager.default.removeItem(at: workingDirectory)
        } catch {
            let failure = error as NSError
            guard failure.domain == NSCocoaErrorDomain, failure.code == CocoaError.fileNoSuchFile.rawValue else {
                throw error
            }
        }
    }

    private func download(_ url: URL, to destination: URL, origin: MiraHistoryMediaOrigin) async throws -> Bool {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        configuration.allowsCellularAccess = true
        configuration.allowsConstrainedNetworkAccess = false
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 600
        guard FileManager.default.createFile(
            atPath: destination.path, contents: nil, attributes: [.protectionKey: FileProtectionType.complete]
        ) else { throw CocoaError(.fileWriteUnknown) }
        let file = try FileHandle(forWritingTo: destination)
        let pending = Mutex<(task: URLSessionDataTask?, cancelled: Bool)>((nil, false))
        let downloaded = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { completion in
                let delegate = MiraHistoryDownload(origin: origin, file: file, completion: completion)
                let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
                let task = session.dataTask(with: url)
                pending.withLock { state in
                    state.task = task
                    if state.cancelled { task.cancel() } else { task.resume() }
                }
            }
        } onCancel: {
            pending.withLock { state in
                state.cancelled = true
                state.task?.cancel()
            }
        }
        try Task.checkCancellation()
        return downloaded
    }

    private func pictures(from movie: URL, limit: Int) async -> [String] {
        let asset = AVURLAsset(url: movie)
        guard let duration = try? await asset.load(.duration).seconds, duration.isFinite, duration > 0 else { return [] }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 480, height: 480)
        let tolerance = CMTime(seconds: min(0.15, duration / Double(limit * 4)), preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        var frames: [String] = []
        for index in 0..<limit {
            guard !Task.isCancelled else { return [] }
            let seconds = duration * (Double(index) + 0.5) / Double(limit)
            let time = CMTime(seconds: seconds, preferredTimescale: 600)
            if let result = try? await generator.image(at: time),
                let jpeg = UIImage(cgImage: result.image).jpegData(compressionQuality: 0.65),
                jpeg.count <= 150_000 {
                frames.append(jpeg.base64EncodedString())
            }
        }
        return frames
    }

    private func extractAudio(from movie: URL, to sound: URL) async -> Bool {
        let asset = AVURLAsset(url: movie)
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio), !tracks.isEmpty,
            let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A)
        else { return false }
        do {
            try await exporter.export(to: sound, as: .m4a)
            return true
        } catch {
            return false
        }
    }
}

private struct MiraHistoryMediaOrigin: Sendable {
    private let fixtureURL: URL?
    let deniesSpeech: Bool
    init(service: MiraHistoryService) {
        #if DEBUG
        fixtureURL = MiraHistoryService.fixtureSession == service.session ? service.session.projectURL : nil
        deniesSpeech = fixtureURL != nil && DebugLaunchConfiguration.isEnabled("MCO_QA_HISTORY_SPEECH_DENIED")
        #else
        fixtureURL = nil
        deniesSpeech = false
        #endif
    }

    func permits(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host?.lowercased(),
            url.user == nil, url.password == nil, url.fragment == nil
        else { return false }
        if let fixtureURL { return host == fixtureURL.host?.lowercased() && url.port == fixtureURL.port }
        return url.port == nil && (host.hasSuffix(".cdninstagram.com") || host.hasSuffix(".fbcdn.net"))
    }
}

private final class MiraHistoryDownload: NSObject, URLSessionDataDelegate {
    private static let maximumBytes = 100 * 1024 * 1024
    private let origin: MiraHistoryMediaOrigin
    private let file: FileHandle
    private let completion: CheckedContinuation<Bool, any Error>
    private let state = Mutex<(bytes: Int, retryError: (any Error)?)>((0, nil))

    init(origin: MiraHistoryMediaOrigin, file: FileHandle, completion: CheckedContinuation<Bool, any Error>) {
        self.origin = origin
        self.file = file
        self.completion = completion
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(request.url.map(origin.permits) == true ? request : nil)
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        if let http = response as? HTTPURLResponse,
            [408, 425, 429].contains(http.statusCode) || (500..<600).contains(http.statusCode) {
            state.withLock { $0.retryError = URLError(.resourceUnavailable) }
            completionHandler(.cancel)
            return
        }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
            let url = http.url, origin.permits(url), http.expectedContentLength <= Self.maximumBytes
        else {
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let shouldContinue = state.withLock { state in
            guard state.retryError == nil, data.count <= Self.maximumBytes - state.bytes else { return false }
            do {
                try file.write(contentsOf: data)
                state.bytes += data.count
                return true
            } catch {
                state.retryError = error
                return false
            }
        }
        if !shouldContinue { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        defer { session.finishTasksAndInvalidate() }
        do {
            try file.close()
            let written = state.withLock { $0 }
            if let retryError = written.retryError { throw retryError }
            if let error {
                let failure = error as NSError
                if failure.domain == NSURLErrorDomain {
                    let network = URLError(.init(rawValue: failure.code), userInfo: failure.userInfo)
                    let transient: [URLError.Code] = [
                        .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost,
                        .dnsLookupFailed, .notConnectedToInternet, .internationalRoamingOff,
                        .callIsActive, .dataNotAllowed, .resourceUnavailable,
                    ]
                    if transient.contains(network.code) || network.networkUnavailableReason != nil {
                        throw error
                    }
                }
            }
            completion.resume(returning: error == nil && written.bytes > 0)
        } catch {
            completion.resume(throwing: error)
        }
    }
}

@MainActor
private enum MiraHistorySpeech {
    static func authorizedLocale(for language: MiraLanguage) async -> String? {
        let choices = language == .english ? ["en-IN", "en-US"] : ["hi-IN"]
        guard let locale = choices.first(where: { identifier in
            let recognizer = SFSpeechRecognizer(locale: Locale(identifier: identifier))
            return recognizer?.supportsOnDeviceRecognition == true
        }) else { return nil }
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            return locale
        case .notDetermined:
            let authorized = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { @Sendable status in
                    continuation.resume(returning: status == .authorized)
                }
            }
            return authorized ? locale : nil
        default:
            return nil
        }
    }

    static func recognize(file: URL, locale: String) async -> String? {
        guard !Task.isCancelled, SFSpeechRecognizer.authorizationStatus() == .authorized,
            let recognizer = SFSpeechRecognizer(locale: Locale(identifier: locale)),
            recognizer.isAvailable, recognizer.supportsOnDeviceRecognition
        else { return nil }
        let request = SFSpeechURLRecognitionRequest(url: file)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        let (results, output) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let task = recognizer.recognitionTask(with: request) { @Sendable result, error in
            if let result, result.isFinal {
                output.yield(result.bestTranscription.formattedString)
                output.finish()
            } else if error != nil {
                output.finish()
            }
        }
        let timeout = Task {
            do {
                try await Task.sleep(for: .seconds(20))
                output.finish()
            } catch {}
        }
        defer {
            timeout.cancel()
            task.cancel()
        }
        for await text in results {
            return String(decoding: text.utf16.prefix(3_500), as: UTF16.self).nilIfBlank
        }
        return nil
    }
}
