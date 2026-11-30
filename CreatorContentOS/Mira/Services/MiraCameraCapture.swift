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
    var onFraming: ((MiraCameraCue?) -> Void)?
    var onWords: ((String) -> Void)?
    var onSpeechUnavailable: (() -> Void)?
    var onInterruption: (() -> Void)?

    private var pipeline: MiraCameraCapturePipeline?
    private var openAttempt: UUID?
    private var closeTask: Task<Void, Never>?
    private var previewSize: CGSize = .zero
    private var speechLocale: String?
    private var observations: [any NSObjectProtocol] = []
    private var savedAudio: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?
    private var microphoneActive = false
    private static var audioOwner: UUID?
    private let audioID = UUID()
    #if DEBUG && targetEnvironment(simulator)
    private var fixture: MiraCameraCaptureFixture?
    #endif

    static var showsCamera: Bool {
        #if targetEnvironment(simulator)
        Self.fixtureChoice == "video" || Self.fixtureChoice == "denied"
        #else
        true
        #endif
    }

    var isFixture: Bool { Self.fixtureChoice == "video" }

    private static var fixtureChoice: String? {
        #if DEBUG && targetEnvironment(simulator)
        DebugLaunchConfiguration.value(for: "MCO_QA_CAMERA")
        #else
        nil
        #endif
    }

    func open(framing: MiraFrameType, locale: String = "en-US", needsSpeech: Bool = true) async -> MiraCameraAccess {
        close()
        let id = UUID()
        openAttempt = id
        await closeTask?.value
        guard isCurrent(id) else { return .unavailable }
        if Self.fixtureChoice == "denied" { return .denied(.camera) }

        let worker = MiraCameraCapturePipeline(
            framing: framing,
            onFraming: { [weak self] cue in
                Task { @MainActor [weak self] in
                    guard self?.openAttempt == id else { return }
                    self?.onFraming?(cue)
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
            guard await Self.speechAllowed(), isCurrent(id) else { return .denied(.speech) }
            speechLocale = locale
            if let recognizer = SFSpeechRecognizer(locale: Locale(identifier: locale)) {
                supportsSpeech = recognizer.supportsOnDeviceRecognition && recognizer.isAvailable
            }
        }

        pipeline = worker
        guard await worker.open(), isCurrent(id) else {
            if openAttempt == id { close() }
            return .unavailable
        }
        preparePreviewAudio()
        session = worker.session
        observeInterruptions(in: worker.session, attempt: id)
        return .ready
    }

    private func isCurrent(_ id: UUID) -> Bool {
        openAttempt == id && !Task.isCancelled
    }

    func setPreviewSize(_ size: CGSize) {
        previewSize = size
        pipeline?.setPreviewSize(size)
    }

    func resetFraming() {
        #if DEBUG && targetEnvironment(simulator)
        fixture?.play { [weak self] image, cue in
            self?.fixtureFrame = UIImage(cgImage: image)
            self?.onFraming?(cue)
        }
        if isFixture { return }
        #endif
        pipeline?.resumePreview()
    }

    func startRecording(to url: URL, recognizeWords: Bool) async throws -> Bool {
        #if DEBUG && targetEnvironment(simulator)
        if let fixture {
            try fixture.startRecording(to: url)
            return false
        }
        #endif
        guard let id = openAttempt, let pipeline else { throw MiraCameraFailure.capture }
        do {
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.playAndRecord, mode: .videoRecording, options: .defaultToSpeaker)
            try audio.setActive(true)
            microphoneActive = true
            let active = try await pipeline.startRecording(to: url, speechLocale: recognizeWords ? speechLocale : nil)
            guard isCurrent(id) else { throw CancellationError() }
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
            try await fixture.stopRecording()
            return
        }
        #endif
        guard let id = openAttempt, let pipeline else { throw MiraCameraFailure.recording }
        defer {
            if openAttempt == id { restorePreviewAudio() }
        }
        try await pipeline.stopRecording()
    }

    func saveToPhotos(_ url: URL) async -> Bool {
        if isFixture { return true }
        let access = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard access == .authorized || access == .limited else { return false }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: url, options: nil)
            }
            return true
        } catch {
            return false
        }
    }

    func close() {
        openAttempt = nil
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
        closeTask = Task { [self] in
            await worker.close()
            restoreAudio()
        }
    }

    static func orientPreview(_ connection: AVCaptureConnection?) {
        MiraCameraCapturePipeline.orient(connection)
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

    private func interrupted(_ attempt: UUID) {
        guard openAttempt == attempt else { return }
        close()
        onInterruption?()
    }

    private func preparePreviewAudio() {
        let audio = AVAudioSession.sharedInstance()
        savedAudio = (audio.category, audio.mode, audio.categoryOptions)
        Self.audioOwner = audioID
        try? audio.setCategory(.ambient, mode: .default)
    }

    private func restorePreviewAudio() {
        guard Self.audioOwner == audioID else { return }
        let audio = AVAudioSession.sharedInstance()
        if microphoneActive {
            try? audio.setActive(false, options: .notifyOthersOnDeactivation)
            microphoneActive = false
        }
        try? audio.setCategory(.ambient, mode: .default)
    }

    private func restoreAudio() {
        if Self.audioOwner == audioID {
            restorePreviewAudio()
            if let (category, mode, options) = savedAudio {
                try? AVAudioSession.sharedInstance().setCategory(category, mode: mode, options: options)
            }
            Self.audioOwner = nil
        }
        savedAudio = nil
        microphoneActive = false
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
