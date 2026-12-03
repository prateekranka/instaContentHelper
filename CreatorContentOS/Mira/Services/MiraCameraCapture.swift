@preconcurrency import AVFoundation
import Foundation
import Observation
import Photos
@preconcurrency import Speech
import UIKit

enum MiraCameraPermission: Equatable {
    case camera
    case microphone
    case speech

    var message: String {
        switch self {
        case .camera: "Camera access is off"
        case .microphone: "Microphone access is off"
        case .speech: "Speech access is off"
        }
    }
}

enum MiraCameraAccess: Equatable {
    case ready
    case denied(MiraCameraPermission)
    case unavailable

    var message: String {
        switch self {
        case .ready: ""
        case .denied(let permission): permission.message
        case .unavailable: "Mira could not open the camera. You can film with your camera and add the clips."
        }
    }
}

@MainActor @Observable
final class MiraCameraCapture {
    private(set) var session: AVCaptureSession?
    private(set) var fixtureFrame: UIImage?
    private(set) var supportsSpeech = false
    private(set) var position: AVCaptureDevice.Position = .front

    var canSwitchCamera: Bool {
        #if targetEnvironment(simulator)
        false
        #else
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) != nil
            && AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front) != nil
        #endif
    }
    var onFraming: ((MiraCameraFrameReport) -> Void)?
    var onWords: ((String) -> Void)?
    var onSpeechUnavailable: (() -> Void)?
    var onInterruption: ((URL?) -> Void)?

    private var pipeline: MiraCameraCapturePipeline?
    private var openAttempt: UUID?
    private static var closingSession: Task<Void, Never>?
    private var interrupting = false
    private var backgroundTime: UIBackgroundTaskIdentifier = .invalid
    private var previewSize: CGSize = .zero
    private var speechLocale: String?
    private var observations: [any NSObjectProtocol] = []
    private static var savedAudio: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?
    private var microphoneActive = false
    private var tipAudioActive = false
    private static var audioOwner: UUID?
    private let audioID = UUID()
    #if DEBUG && targetEnvironment(simulator)
    private var fixture: MiraCameraCaptureFixture?
    #endif

    static var showsCamera: Bool {
        #if targetEnvironment(simulator)
        Self.usesVideoFixture || Self.fixtureChoice == "denied"
        #else
        true
        #endif
    }

    var isFixture: Bool { Self.usesVideoFixture }

    private nonisolated static var usesVideoFixture: Bool {
        switch fixtureChoice {
        case "video", "early-words", "photos-library", "photos-denied", "photos-pending": true
        default: false
        }
    }

    func activateTipAudio() -> Bool {
        let audio = AVAudioSession.sharedInstance()
        guard !isFixture, Self.audioOwner == audioID, audio.category == .ambient else { return false }
        do {
            try audio.setActive(true)
            tipAudioActive = true
            return true
        } catch {
            return false
        }
    }

    private nonisolated static var fixtureChoice: String? {
        #if DEBUG && targetEnvironment(simulator)
        DebugLaunchConfiguration.value(for: "MCO_QA_CAMERA")
        #else
        nil
        #endif
    }

    func open(framing: MiraFrameType, guides: [MiraFramingGuide] = [], locale: String = "en-US", needsSpeech: Bool = true, position: AVCaptureDevice.Position = .front) async -> MiraCameraAccess {
        close()
        let id = UUID()
        openAttempt = id
        await Self.closingSession?.value
        guard isCurrent(id) else { return .unavailable }
        if Self.fixtureChoice == "denied" { return .denied(.camera) }

        let worker = MiraCameraCapturePipeline(
            framing: framing,
            guides: guides,
            onFraming: { [weak self] report in
                Task { @MainActor [weak self] in
                    guard self?.openAttempt == id else { return }
                    self?.onFraming?(report)
                }
            },
            onWords: { [weak self] words in
                Task { @MainActor [weak self] in
                    guard self?.openAttempt == id else { return }
                    self?.onWords?(words)
                }
            },
            onSpeechUnavailable: { [weak self] in
                Task { @MainActor [weak self] in
                    guard self?.openAttempt == id else { return }
                    self?.supportsSpeech = false
                    self?.onSpeechUnavailable?()
                }
            },
            onInterruption: { [weak self] in
                Task { @MainActor [weak self] in self?.interrupted(id) }
            }
        )
        worker.setPreviewSize(previewSize)
        #if DEBUG && targetEnvironment(simulator)
        if isFixture {
            guard let source = await MiraCameraCaptureFixture.open(pipeline: worker), isCurrent(id) else {
                return .unavailable
            }
            fixture = source
            pipeline = worker
            resetFraming()
            return .ready
        }
        #endif

        guard Self.showsCamera else { return .unavailable }
        guard await AVCaptureDevice.requestAccess(for: .video), isCurrent(id) else { return .denied(.camera) }
        guard await AVAudioApplication.requestRecordPermission(), isCurrent(id) else { return .denied(.microphone) }
        if needsSpeech {
            if await Self.speechAllowed(), isCurrent(id) {
                speechLocale = locale
                if let recognizer = SFSpeechRecognizer(locale: Locale(identifier: locale)) {
                    supportsSpeech = recognizer.supportsOnDeviceRecognition && recognizer.isAvailable
                }
            }
        }

        pipeline = worker
        guard await worker.open(position: position), isCurrent(id) else {
            if openAttempt == id && !interrupting { close() }
            return .unavailable
        }
        self.position = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position) != nil
            ? position : .front
        preparePreviewAudio()
        session = worker.session
        observeInterruptions(in: worker.session, attempt: id)
        return .ready
    }

    private func isCurrent(_ id: UUID) -> Bool {
        openAttempt == id && !interrupting && !Task.isCancelled
    }

    func setPreviewSize(_ size: CGSize) {
        previewSize = size
        pipeline?.setPreviewSize(size)
    }

    func resetFraming() {
        #if DEBUG && targetEnvironment(simulator)
        fixture?.play { [weak self] image, report in
            self?.fixtureFrame = UIImage(cgImage: image)
            self?.onFraming?(report)
        }
        if isFixture { return }
        #endif
        pipeline?.resumePreview()
    }

    func startRecording(to url: URL, words: String) async throws -> Bool {
        #if DEBUG && targetEnvironment(simulator)
        if let fixture {
            try fixture.startRecording(to: url)
            if Self.fixtureChoice == "early-words", !words.isEmpty {
                onWords?(words)
                return true
            }
            return false
        }
        #endif
        guard let id = openAttempt, let pipeline else { throw MiraCameraFailure.capture }
        do {
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.playAndRecord, mode: .videoRecording, options: .defaultToSpeaker)
            try audio.setActive(true)
            microphoneActive = true
            let active = try await pipeline.startRecording(to: url, speechLocale: words.isEmpty ? nil : speechLocale)
            guard isCurrent(id) else { throw MiraCameraFailure.interrupted }
            supportsSpeech = active
            return active
        } catch {
            if openAttempt == id { restorePreviewAudio() }
            throw error
        }
    }

    func stopRecording() async throws {
        #if DEBUG && targetEnvironment(simulator)
        if let fixture {
            _ = try await fixture.finishRecording()
            return
        }
        #endif
        guard let id = openAttempt, let pipeline else { throw MiraCameraFailure.recording }
        defer {
            if openAttempt == id { restorePreviewAudio() }
        }
        try await pipeline.stopRecording()
    }

    static func waitUntilClosed() async {
        await closingSession?.value
    }

    @concurrent nonisolated static func saveToPhotos(_ url: URL) async -> Bool {
        #if DEBUG && targetEnvironment(simulator)
        switch fixtureChoice {
        case "photos-pending":
            try? await Task.sleep(for: .seconds(120))
            return false
        case "photos-denied": return false
        case "video", "early-words": return FileManager.default.isReadableFile(atPath: url.path)
        default: break
        }
        #endif
        let access = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard access == .authorized || access == .limited,
            FileManager.default.isReadableFile(atPath: url.path) else { return false }

        do {
            try await PHPhotoLibrary.shared().performChanges { @Sendable in
                PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: url, options: nil)
            }
            return true
        } catch {
            return false
        }
    }

    func close() {
        endBackgroundTime()
        openAttempt = nil
        interrupting = false
        session = nil
        supportsSpeech = false
        speechLocale = nil
        for observation in observations { NotificationCenter.default.removeObserver(observation) }
        observations.removeAll()
        #if DEBUG && targetEnvironment(simulator)
        fixture?.close()
        fixture = nil
        fixtureFrame = nil
        #endif
        guard let worker = pipeline else { return }
        pipeline = nil
        let previous = Self.closingSession
        Self.closingSession = Task { [self] in
            await previous?.value
            await worker.close()
            restoreAudio()
        }
    }

    func toggleCamera() async {
        guard let id = openAttempt, let pipeline, !interrupting else { return }
        let target: AVCaptureDevice.Position = position == .front ? .back : .front
        guard await pipeline.switchCamera(to: target), isCurrent(id) else { return }
        position = target
    }

    static func orientPreview(_ connection: AVCaptureConnection?, mirrored: Bool = true) {
        MiraCameraCapturePipeline.orient(connection, mirrored: mirrored)
    }

    private func observeInterruptions(in session: AVCaptureSession, attempt: UUID) {
        let center = NotificationCenter.default
        for name in [AVCaptureSession.wasInterruptedNotification, AVCaptureSession.runtimeErrorNotification] {
            observations.append(center.addObserver(forName: name, object: session, queue: nil) { [weak self] _ in
                Task { @MainActor [weak self] in self?.interrupted(attempt) }
            })
        }
        observations.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: nil) {
            [weak self] notice in
            guard let interruption = notice.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                interruption == AVAudioSession.InterruptionType.began.rawValue else { return }
            Task { @MainActor [weak self] in
                guard self?.microphoneActive == true else { return }
                self?.interrupted(attempt)
            }
        })
    }

    func interrupt() {
        guard let openAttempt else { return }
        interrupted(openAttempt)
    }

    private func interrupted(_ attempt: UUID) {
        guard openAttempt == attempt, !interrupting else { return }
        interrupting = true
        backgroundTime = UIApplication.shared.beginBackgroundTask(withName: "Finish Mira take") { [weak self] in
            self?.endBackgroundTime()
        }
        Task {
            let url: URL?
            #if DEBUG && targetEnvironment(simulator)
            if let fixture {
                url = try? await fixture.finishRecording()
            } else {
                url = await pipeline?.finishInterruptedRecording()
            }
            #else
            url = await pipeline?.finishInterruptedRecording()
            #endif
            guard openAttempt == attempt else { return }
            onInterruption?(url)
            close()
        }
    }

    private func endBackgroundTime() {
        guard backgroundTime != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTime)
        backgroundTime = .invalid
    }

    private func preparePreviewAudio() {
        let audio = AVAudioSession.sharedInstance()
        if Self.audioOwner == nil { Self.savedAudio = (audio.category, audio.mode, audio.categoryOptions) }
        Self.audioOwner = audioID
        try? audio.setCategory(.ambient, mode: .default)
    }

    private func restorePreviewAudio() {
        guard Self.audioOwner == audioID else { return }
        let audio = AVAudioSession.sharedInstance()
        if microphoneActive || tipAudioActive {
            try? audio.setActive(false, options: .notifyOthersOnDeactivation)
            microphoneActive = false
            tipAudioActive = false
        }
        try? audio.setCategory(.ambient, mode: .default)
    }

    private func restoreAudio() {
        if Self.audioOwner == audioID {
            restorePreviewAudio()
            if let (category, mode, options) = Self.savedAudio {
                try? AVAudioSession.sharedInstance().setCategory(category, mode: mode, options: options)
            }
            Self.savedAudio = nil
            Self.audioOwner = nil
        }
        microphoneActive = false
        tipAudioActive = false
    }

    nonisolated private static func speechAllowed() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: true
        case .notDetermined:
            await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { @Sendable state in
                    continuation.resume(returning: state == .authorized)
                }
            }
        default: false
        }
    }
}

enum MiraCameraVoiceCommand: String, Equatable, Sendable {
    case record, stop, keep, retake

    var displayLabel: String {
        switch self {
        case .record: "Record"
        case .stop: "Stop"
        case .keep: "Keep"
        case .retake: "Retake"
        }
    }

    static func parse(_ transcript: String) -> Self? {
        let words = transcript
            .lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
        guard let last = words.last else { return nil }
        let lastTwo = words.count >= 2 ? "\(words[words.count - 2]) \(last)" : last
        switch lastTwo {
        case "start recording", "begin recording", "mira record": return .record
        case "stop recording", "mira stop": return .stop
        case "try again", "shoot again", "mira retake": return .retake
        case "next shot", "save clip", "mira keep": return .keep
        default: break
        }
        switch last {
        case "record", "action", "shoot": return .record
        case "stop", "cut": return .stop
        case "retake", "retry": return .retake
        case "keep", "save": return .keep
        default: return nil
        }
    }
}

@MainActor @Observable
final class MiraCameraVoiceCommandListener {
    private(set) var isListening = false
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognition: SFSpeechRecognitionTask?
    private var tapInstalled = false
    private var attemptID: UUID?
    private var onCommand: ((MiraCameraVoiceCommand) -> Void)?

    func start(locale: String, isFixture: Bool, onCommand: @escaping (MiraCameraVoiceCommand) -> Void) {
        stop()
        let id = UUID()
        attemptID = id
        self.onCommand = onCommand
        #if DEBUG && targetEnvironment(simulator)
        if isFixture {
            isListening = true
            return
        }
        #endif
        Task { @MainActor [weak self] in
            guard let self, self.attemptID == id else { return }
            let speechOK = await Self.speechAllowed()
            guard self.attemptID == id, speechOK else { return }
            let micOK = await AVAudioApplication.requestRecordPermission()
            guard self.attemptID == id, micOK else { return }
            self.beginAudioCapture(locale: locale, id: id)
        }
    }

    func stop() {
        attemptID = nil
        onCommand = nil
        isListening = false
        engine.stop()
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        request?.endAudio()
        recognition?.cancel()
        request = nil
        recognition = nil
    }

    private func beginAudioCapture(locale: String, id: UUID) {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: locale)),
              recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else { return }
        do {
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker, .duckOthers])
            try audio.setActive(true)
            let req = SFSpeechAudioBufferRecognitionRequest()
            req.requiresOnDeviceRecognition = true
            req.shouldReportPartialResults = true
            request = req
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                req.append(buffer)
            }
            tapInstalled = true
            recognition = recognizer.recognitionTask(with: req) { [weak self] result, error in
                let text = result?.bestTranscription.formattedString
                let ended = error != nil || result?.isFinal == true
                Task { @MainActor [weak self] in
                    guard let self, self.attemptID == id else { return }
                    if let text, let command = MiraCameraVoiceCommand.parse(text) {
                        self.onCommand?(command)
                    }
                    if ended {
                        self.stop()
                    }
                }
            }
            engine.prepare()
            try engine.start()
            isListening = true
        } catch {
            stop()
        }
    }

    nonisolated private static func speechAllowed() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: true
        case .notDetermined:
            await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { @Sendable state in
                    continuation.resume(returning: state == .authorized)
                }
            }
        default: false
        }
    }
}
