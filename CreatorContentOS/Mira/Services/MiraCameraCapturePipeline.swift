@preconcurrency import AVFoundation
import Foundation
@preconcurrency import Speech

enum MiraCameraFailure: LocalizedError {
    case capture
    case recording
    case interrupted

    var errorDescription: String? {
        switch self {
        case .capture: "Mira could not start the camera. Try again."
        case .recording: "Mira could not save this take. Try again."
        case .interrupted: "The camera stopped."
        }
    }
}

final class MiraCameraCapturePipeline: NSObject, @unchecked Sendable {
    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.contenthelper.camera.session")
    private let videoQueue = DispatchQueue(label: "com.contenthelper.camera.video", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private let audioQueue = DispatchQueue(label: "com.contenthelper.camera.audio", qos: .userInitiated)
    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private let movieOutput = AVCaptureMovieFileOutput()
    private let framing: MiraCameraFramingAnalysis
    private let onFraming: @Sendable (MiraCameraFrameReport) -> Void
    private let onWords: @Sendable (String) -> Void
    private let onSpeechUnavailable: @Sendable () -> Void
    private let onInterruption: @Sendable () -> Void
    private var lastFrame = ContinuousClock.now
    private var videoInput: AVCaptureDeviceInput?
    private var cameraPosition: AVCaptureDevice.Position = .front
    private var microphone: AVCaptureDeviceInput?
    private var isClosing = false
    private var movieURL: URL?
    private var finishedURL: URL?
    private var interrupted = false
    private var interruptionContinuation: CheckedContinuation<URL?, Never>?
    private var startContinuation: CheckedContinuation<Bool, any Error>?
    private var stopContinuation: CheckedContinuation<Void, any Error>?
    private var actualSpeech = false
    private var recognizer: SFSpeechRecognizer?
    private var recognition: SFSpeechRecognitionTask?
    private var speechAttempt: UUID?
    private var request: SFSpeechAudioBufferRecognitionRequest?

    init(
        framing: MiraFrameType,
        guides: [MiraFramingGuide] = [],
        onFraming: @escaping @Sendable (MiraCameraFrameReport) -> Void,
        onWords: @escaping @Sendable (String) -> Void,
        onSpeechUnavailable: @escaping @Sendable () -> Void,
        onInterruption: @escaping @Sendable () -> Void
    ) {
        self.framing = MiraCameraFramingAnalysis(framing: framing, guides: guides)
        self.onFraming = onFraming
        self.onWords = onWords
        self.onSpeechUnavailable = onSpeechUnavailable
        self.onInterruption = onInterruption
    }

    func open(position: AVCaptureDevice.Position = .front) async -> Bool {
        await withCheckedContinuation { continuation in
            sessionQueue.async { [self] in
                guard !isClosing, configureCamera(position: position) else {
                    continuation.resume(returning: false)
                    return
                }
                session.startRunning()
                continuation.resume(returning: session.isRunning)
            }
        }
    }

    func switchCamera(to position: AVCaptureDevice.Position) async -> Bool {
        await withCheckedContinuation { continuation in
            sessionQueue.async { [self] in
                guard !isClosing, !interrupted, movieURL == nil,
                    let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position),
                    let newInput = try? AVCaptureDeviceInput(device: camera)
                else {
                    continuation.resume(returning: false)
                    return
                }
                session.beginConfiguration()
                let oldInput = videoInput
                if let oldInput { session.removeInput(oldInput) }
                guard session.canAddInput(newInput) else {
                    if let oldInput, session.canAddInput(oldInput) { session.addInput(oldInput) }
                    session.commitConfiguration()
                    continuation.resume(returning: false)
                    return
                }
                session.addInput(newInput)
                videoInput = newInput
                cameraPosition = position
                Self.orient(movieOutput.connection(with: .video), mirrored: false)
                Self.orient(videoOutput.connection(with: .video), mirrored: position == .front)
                session.commitConfiguration()
                continuation.resume(returning: true)
            }
        }
    }

    func setPreviewSize(_ size: CGSize) {
        videoQueue.async { [self] in framing.previewSize = size }
    }

    #if DEBUG && targetEnvironment(simulator)
    func inspectFixture(_ landmarks: MiraCameraLandmarks, imageSize: CGSize) async -> MiraCameraFrameReport {
        await withCheckedContinuation { continuation in
            videoQueue.async { [self] in
                continuation.resume(returning: framing.report(for: landmarks, imageSize: imageSize))
            }
        }
    }
    #endif

    func startRecording(to url: URL, speechLocale: String?) async throws -> Bool {
        try await withCheckedThrowingContinuation { continuation in
            sessionQueue.async { [self] in
                guard !isClosing, !interrupted, movieURL == nil, session.isRunning, enableMicrophone() else {
                    continuation.resume(throwing: MiraCameraFailure.capture)
                    return
                }
                if let speechLocale, audioOutput.connection(with: .audio)?.isEnabled == true {
                    actualSpeech = audioQueue.sync { beginRecognition(locale: speechLocale) }
                }
                finishedURL = nil
                movieURL = url
                startContinuation = continuation
                movieOutput.startRecording(to: url, recordingDelegate: self)
            }
        }
    }

    func stopRecording() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            sessionQueue.async { [self] in
                guard !interrupted else {
                    continuation.resume(throwing: MiraCameraFailure.interrupted)
                    return
                }
                guard !isClosing, movieURL != nil, stopContinuation == nil else {
                    continuation.resume(throwing: MiraCameraFailure.recording)
                    return
                }
                stopContinuation = continuation
                if movieOutput.isRecording { movieOutput.stopRecording() }
            }
        }
    }

    func finishInterruptedRecording() async -> URL? {
        await withCheckedContinuation { continuation in
            sessionQueue.async { [self] in
                interrupted = true
                guard movieURL != nil else {
                    continuation.resume(returning: finishedURL)
                    return
                }
                interruptionContinuation = continuation
                if movieOutput.isRecording { movieOutput.stopRecording() }
            }
        }
    }

    func close() async {
        await withCheckedContinuation { continuation in
            sessionQueue.async { [self] in
                isClosing = true
                if movieOutput.isRecording { movieOutput.stopRecording() }
                session.stopRunning()
                disableMicrophone()
                videoOutput.setSampleBufferDelegate(nil, queue: nil)
                continuation.resume()
            }
        }
    }

    func resumePreview() {
        sessionQueue.async { [self] in
            guard !isClosing, !interrupted else { return }
            finishedURL = nil
            guard !session.isRunning else { return }
            session.startRunning()
            if !session.isRunning { onInterruption() }
        }
    }

    static func orient(_ connection: AVCaptureConnection?, mirrored: Bool = true) {
        guard let connection else { return }
        if connection.isVideoRotationAngleSupported(90) { connection.videoRotationAngle = 90 }
        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = mirrored
        }
    }

    private func configureCamera(position: AVCaptureDevice.Position) -> Bool {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.automaticallyConfiguresApplicationAudioSession = false
        if session.canSetSessionPreset(.hd1920x1080) { session.sessionPreset = .hd1920x1080 }
        let chosenPosition: AVCaptureDevice.Position
        let camera: AVCaptureDevice
        if let requested = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position) {
            camera = requested
            chosenPosition = position
        } else if let fallback = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front) {
            camera = fallback
            chosenPosition = .front
        } else {
            return false
        }
        guard let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input)
        else { return false }
        session.addInput(input)
        videoInput = input
        cameraPosition = chosenPosition

        guard session.canAddOutput(movieOutput) else { return false }
        session.addOutput(movieOutput)
        guard session.canAddOutput(videoOutput) else { return false }
        session.addOutput(videoOutput)
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
        Self.orient(movieOutput.connection(with: .video), mirrored: false)
        Self.orient(videoOutput.connection(with: .video), mirrored: chosenPosition == .front)
        return movieOutput.connection(with: .video) != nil && videoOutput.connection(with: .video) != nil
    }

    private func enableMicrophone() -> Bool {
        guard let device = AVCaptureDevice.default(for: .audio),
            let input = try? AVCaptureDeviceInput(device: device) else { return false }
        session.beginConfiguration()
        guard session.canAddInput(input) else {
            session.commitConfiguration()
            return false
        }
        session.addInput(input)
        microphone = input
        if session.canAddOutput(audioOutput) {
            session.addOutput(audioOutput)
            audioOutput.setSampleBufferDelegate(self, queue: audioQueue)
        }
        session.commitConfiguration()
        guard movieOutput.connection(with: .audio) != nil else {
            disableMicrophone()
            return false
        }
        return true
    }

    private func disableMicrophone() {
        audioQueue.sync { endRecognition() }
        guard let microphone else { return }
        session.beginConfiguration()
        if session.outputs.contains(audioOutput) {
            audioOutput.setSampleBufferDelegate(nil, queue: nil)
            session.removeOutput(audioOutput)
        }
        session.removeInput(microphone)
        self.microphone = nil
        session.commitConfiguration()
    }

    private func beginRecognition(locale: String) -> Bool {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: locale)),
            recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else { return false }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        let attempt = UUID()
        self.recognizer = recognizer
        self.request = request
        speechAttempt = attempt
        recognition = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let failed = error != nil
            let ended = failed || result?.isFinal == true
            guard let self else { return }
            audioQueue.async { [self] in
                guard speechAttempt == attempt else { return }
                if let text { onWords(text) }
                if ended {
                    endRecognition()
                    onSpeechUnavailable()
                }
            }
        }
        return true
    }

    private func endRecognition() {
        speechAttempt = nil
        request?.endAudio()
        recognition?.cancel()
        request = nil
        recognition = nil
        recognizer = nil
    }
}

extension MiraCameraCapturePipeline: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === videoOutput {
            let now = ContinuousClock.now
            guard lastFrame.duration(to: now) >= .milliseconds(240), let buffer = sampleBuffer.imageBuffer else { return }
            lastFrame = now
            onFraming(framing.report(for: buffer))
        } else {
            request?.appendAudioSampleBuffer(sampleBuffer)
        }
    }
}

extension MiraCameraCapturePipeline: AVCaptureFileOutputRecordingDelegate {
    func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo url: URL, from connections: [AVCaptureConnection]) {
        sessionQueue.async { [self] in
            guard movieURL == url else { return }
            if isClosing || interrupted || stopContinuation != nil {
                if movieOutput.isRecording { movieOutput.stopRecording() }
            } else {
                startContinuation?.resume(returning: actualSpeech)
                startContinuation = nil
            }
        }
    }

    func fileOutput(
        _ output: AVCaptureFileOutput, didFinishRecordingTo url: URL,
        from connections: [AVCaptureConnection], error: (any Error)?
    ) {
        let successful = error == nil || (error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool == true
        sessionQueue.async { [self] in
            guard movieURL == url else { return }
            movieURL = nil
            actualSpeech = false
            disableMicrophone()

            let unexpected = startContinuation == nil && stopContinuation == nil
            interrupted = interrupted || unexpected
            finishedURL = successful && !isClosing ? url : nil
            if let startContinuation {
                startContinuation.resume(throwing: interrupted ? MiraCameraFailure.interrupted : .capture)
            }
            if let stopContinuation {
                if interrupted {
                    stopContinuation.resume(throwing: MiraCameraFailure.interrupted)
                } else if finishedURL != nil {
                    session.stopRunning()
                    stopContinuation.resume()
                } else {
                    stopContinuation.resume(throwing: MiraCameraFailure.recording)
                }
            }
            if let interruptionContinuation {
                interruptionContinuation.resume(returning: finishedURL)
                self.interruptionContinuation = nil
            } else if unexpected && !isClosing {
                onInterruption()
            }
            if finishedURL == nil { try? FileManager.default.removeItem(at: url) }
            startContinuation = nil
            stopContinuation = nil
        }
    }
}
