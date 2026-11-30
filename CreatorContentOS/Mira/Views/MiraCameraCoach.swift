import AVFoundation
import Observation
import UIKit

@MainActor @Observable
final class MiraCameraCoach {
    enum Stage: Equatable {
        case opening
        case preview
        case countdown(Int)
        case starting
        case recording
        case finishing
        case review
        case saving
        case photosFailed
        case fallback(String)
    }

    struct Take: Identifiable {
        let id = UUID()
        let url: URL
        let framing: Bool?
        let words: Bool?
        var score: Int { (framing == true ? 1 : 0) + (words == true ? 1 : 0) }
    }

    let capture = MiraCameraCapture()
    private(set) var stage: Stage = .opening
    private(set) var tip = ""
    private(set) var inFrame = false
    private(set) var wordsIndex = 0
    private(set) var takes: [Take] = []
    private(set) var selectedID: UUID?
    private(set) var error: String?
    private(set) var helpOpen = false
    private(set) var canRetake = true
    var voiceOn = true

    @ObservationIgnored private let speaker = AVSpeechSynthesizer()
    private let clock = ContinuousClock()
    private let shot: MiraShot
    private let words: [String]
    private let expectedWords: [String]
    private var countdown: Task<Void, Never>?
    private var recording: Task<Void, Never>?
    private var lastAction: ContinuousClock.Instant?
    private var lastTip: ContinuousClock.Instant?
    private var readySince: ContinuousClock.Instant?
    private var lastReadyFrame: ContinuousClock.Instant?
    private var countdownIsAutomatic = false
    private var recordingStart: ContinuousClock.Instant?
    private var lineFinished: ContinuousClock.Instant?
    private var allWordsHeard = false
    private var usesSpeech = false
    private var speechWasAvailable = false
    private var frames = 0
    private var framesInGuide = 0
    private var activeFile: URL?
    private var closed = false
    private var paused = false
    private var openingID = UUID()

    init(shot: MiraShot) {
        self.shot = shot
        let words = Self.scriptWords(shot).split(whereSeparator: \.isWhitespace).map(String.init)
        self.words = words
        expectedWords = words.map(Self.normalized).filter { !$0.isEmpty }
        speaker.usesApplicationAudioSession = true
    }

    static func scriptWords(_ shot: MiraShot) -> String {
        (shot.voiceover ? "" : shot.words).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var bestTake: Take? { takes.max { $0.score < $1.score } }
    var selectedTake: Take? { takes.first { $0.id == selectedID } }

    func open(language: MiraLanguage) async {
        closed = false
        paused = false
        let run = UUID()
        openingID = run
        capture.onFraming = { [weak self] cue in self?.receive(cue) }
        capture.onWords = { [weak self] transcript in self?.receive(transcript) }
        capture.onSpeechUnavailable = { [weak self] in self?.usesSpeech = false }
        capture.onInterruption = { [weak self] in self?.interrupted() }
        let access = await capture.open(
            framing: shot.pictureType, locale: language == .english ? "en-IN" : "hi-IN",
            needsSpeech: !words.isEmpty
        )
        guard !closed, openingID == run, !Task.isCancelled else { return }
        stage = access == .ready ? .preview : .fallback(access.message)
    }

    func close() {
        closed = true
        countdown?.cancel()
        recording?.cancel()
        speaker.stopSpeaking(at: .immediate)
        capture.close()
        if let activeFile { try? FileManager.default.removeItem(at: activeFile) }
        for take in takes { try? FileManager.default.removeItem(at: take.url) }
    }

    func pause() {
        paused = true
        speaker.stopSpeaking(at: .immediate)
        readySince = nil
        inFrame = false
        if case .countdown = stage { cancelCountdown() }
    }

    func resume() {
        paused = false
    }

    func setHelp(_ shown: Bool) {
        helpOpen = shown
        if shown {
            pause()
        } else {
            capture.resetFraming()
            resume()
        }
    }

    func backgrounded() {
        pause()
        interrupted()
    }

    func recordTapped() {
        guard stage == .preview, acceptTap() else { return }
        beginCountdown(automatic: false)
    }

    func stopTapped() {
        guard stage == .recording, acceptTap() else { return }
        recording?.cancel()
        recording = Task { await finishTake() }
    }

    func retry() {
        guard stage == .review, canRetake, acceptTap() else { return }
        tip = ""
        error = nil
        readySince = nil
        inFrame = false
        wordsIndex = 0
        stage = .preview
        capture.resetFraming()
    }

    func select(_ take: Take) {
        guard stage == .review else { return }
        selectedID = take.id
        error = nil
    }

    func beginSaving() -> Bool {
        guard stage == .review || stage == .photosFailed, acceptTap() else { return false }
        stage = .saving
        error = nil
        return true
    }

    func saveFailed(_ message: String) {
        error = message
        stage = .review
    }

    func photosFailed() {
        stage = .photosFailed
    }

    private func acceptTap() -> Bool {
        if let lastAction, lastAction.duration(to: clock.now) < .milliseconds(600) { return false }
        lastAction = clock.now
        return true
    }

    private func receive(_ cue: MiraCameraCue?) {
        guard !closed else { return }
        let now = clock.now
        lastReadyFrame = cue == .ready ? now : nil
        if stage == .recording {
            guard let cue else { return }
            frames += 1
            inFrame = cue == .ready
            if inFrame { framesInGuide += 1 }
            return
        }
        guard !paused else { return }
        if case .countdown = stage {
            if countdownIsAutomatic, cue != .ready { cancelCountdown() }
            return
        }
        guard stage == .preview else { return }
        guard let cue else {
            readySince = nil
            inFrame = false
            return
        }
        if cue == .ready {
            if readySince == nil { readySince = now }
            guard let readySince, readySince.duration(to: now) >= .milliseconds(650) else { return }
            inFrame = true
            tip = "Ready"
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            speak("Perfect. Hold it.")
            beginCountdown(automatic: true)
        } else {
            readySince = nil
            inFrame = false
            guard lastTip.map({ $0.duration(to: now) >= .seconds(3) }) ?? true else { return }
            tip = cue.tip
            speak(cue.tip)
        }
    }

    private func speak(_ text: String) {
        let now = clock.now
        guard lastTip.map({ $0.duration(to: now) >= .seconds(3) }) ?? true else { return }
        lastTip = now
        guard voiceOn, !capture.isFixture else { return }
        let line = AVSpeechUtterance(string: text)
        line.voice = AVSpeechSynthesisVoice(language: "en-US")
        line.volume = 0.65
        speaker.speak(line)
    }

    private func beginCountdown(automatic: Bool) {
        countdownIsAutomatic = automatic
        stage = .countdown(3)
        countdown = Task {
            do {
                for number in [2, 1] {
                    try await Task.sleep(for: .seconds(1))
                    stage = .countdown(number)
                }
                try await Task.sleep(for: .seconds(1))
                await startTake()
            } catch {}
        }
    }

    private func cancelCountdown() {
        countdown?.cancel()
        readySince = nil
        inFrame = false
        tip = ""
        stage = .preview
    }

    private func startTake() async {
        guard !closed, !paused else { return }
        if countdownIsAutomatic, !(lastReadyFrame.map { $0.duration(to: clock.now) < .seconds(1) } ?? false) {
            cancelCountdown()
            return
        }
        stage = .starting
        speaker.stopSpeaking(at: .immediate)
        wordsIndex = 0
        lineFinished = nil
        allWordsHeard = false
        frames = 0
        framesInGuide = 0
        usesSpeech = false
        speechWasAvailable = false
        error = nil
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("mira-take-\(UUID().uuidString).mov")
        activeFile = file
        do {
            usesSpeech = try await capture.startRecording(to: file, recognizeWords: !words.isEmpty)
            guard !closed else { return }
            speechWasAvailable = usesSpeech
            recordingStart = clock.now
            stage = .recording
            recording = Task { await followTake() }
        } catch {
            guard !closed, stage == .starting else { return }
            discardFailedTake(file)
        }
    }

    private func receive(_ transcript: String) {
        guard stage == .recording || stage == .starting, !expectedWords.isEmpty else { return }
        let heard = transcript.split(whereSeparator: \.isWhitespace)
            .map { Self.normalized(String($0)) }.filter { !$0.isEmpty }
        var matched = 0
        for word in heard where matched < expectedWords.count {
            if word == expectedWords[matched] { matched += 1 }
        }
        if matched == expectedWords.count { allWordsHeard = true }

        var progress = 0
        for (offset, word) in heard.enumerated() where progress < expectedWords.count {
            if word == expectedWords[progress] {
                progress += 1
            } else if offset + 1 < heard.count,
                let next = expectedWords.indices.dropFirst(progress + 1).prefix(4).first(where: {
                    $0 + 1 < expectedWords.count && word == expectedWords[$0]
                        && heard[offset + 1] == expectedWords[$0 + 1]
                }) {
                progress = next + 1
            }
        }
        if usesSpeech { wordsIndex = max(wordsIndex, matched, progress) }
        let ending = expectedWords.suffix(3)
        let reachedEnding = progress == expectedWords.count && heard.suffix(ending.count).elementsEqual(ending)
        if (allWordsHeard || reachedEnding), lineFinished == nil {
            lineFinished = clock.now
        }
    }

    private static func normalized(_ word: String) -> String {
        String(word.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    private func followTake() async {
        guard let recordingStart else { return }
        let planned = max(1, max(shot.recordingSeconds, shot.editedSeconds))
        let minimum = max(1, shot.editedSeconds)
        while !Task.isCancelled && stage == .recording {
            let now = clock.now
            let elapsed = recordingStart.duration(to: now)
            if !usesSpeech {
                let seconds = Double(elapsed.components.seconds)
                    + Double(elapsed.components.attoseconds) / 1e18
                wordsIndex = max(wordsIndex, Int(min(1, seconds / Double(planned)) * Double(words.count)))
            }
            let completed = lineFinished.map { $0.duration(to: now) >= .milliseconds(700) } ?? false
            let limit = usesSpeech ? planned + 5 : planned
            if (completed && elapsed >= .seconds(minimum)) ||
                elapsed >= .seconds(limit) + .milliseconds(700) {
                await finishTake()
                return
            }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        }
    }

    private func finishTake() async {
        guard stage == .recording, let file = activeFile else { return }
        stage = .finishing
        do {
            try await capture.stopRecording()
            guard !closed, stage == .finishing else {
                try? FileManager.default.removeItem(at: file)
                return
            }
            let frameVerdict = frames >= 3 ? framesInGuide * 4 >= frames * 3 : nil
            let checkedWords = speechWasAvailable && (usesSpeech || lineFinished != nil)
            let wordsVerdict: Bool? = allWordsHeard ? true : (checkedWords ? false : nil)
            takes.append(Take(url: file, framing: frameVerdict, words: wordsVerdict))
            activeFile = nil
            selectedID = bestTake?.id
            stage = .review
        } catch {
            guard !closed, stage == .finishing else { return }
            discardFailedTake(file)
        }
    }

    private func discardFailedTake(_ file: URL) {
        try? FileManager.default.removeItem(at: file)
        activeFile = nil
        error = "Mira could not record this take. Try again."
        tip = ""
        readySince = nil
        inFrame = false
        stage = takes.isEmpty ? .preview : .review
    }

    private func interrupted() {
        guard !closed else { return }
        switch stage {
        case .preview, .countdown, .starting, .recording, .finishing:
            countdown?.cancel()
            recording?.cancel()
            speaker.stopSpeaking(at: .immediate)
            if let activeFile { try? FileManager.default.removeItem(at: activeFile) }
            activeFile = nil
            capture.close()
            canRetake = false
            if takes.isEmpty {
                stage = .fallback("The camera stopped. You can film with your camera.")
            } else {
                error = "The camera stopped. You can keep an earlier take."
                stage = .review
            }
        default: break
        }
    }
}
