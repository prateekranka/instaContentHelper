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
        case fallback(String)
    }

    private enum Action {
        case record, stop, retry, keep
    }

    struct Take: Identifiable {
        let id: UUID
        let url: URL
        let framing: Bool?
        let words: Bool?
        var score: Int { (framing == true ? 1 : 0) + (words == true ? 1 : 0) }
    }

    let capture = MiraCameraCapture()
    let framingGuides: [MiraFramingGuide]
    private(set) var stage: Stage = .opening {
        didSet { syncVoiceCommands() }
    }
    private(set) var tip = ""
    private(set) var inFrame = false
    private(set) var alignedGuideIDs: Set<UUID> = []
    private(set) var wordsIndex = 0
    private(set) var takes: [Take] = []
    private(set) var selectedID: UUID?
    private(set) var error: String?
    private(set) var helpOpen = false
    private(set) var canRetake = true
    private(set) var lastVoiceCommand: String?
    var voiceOn = true
    var handsFreeOn = false {
        didSet { syncVoiceCommands() }
    }
    var onVoiceKeep: (() -> Void)?
    var isListeningForCommands: Bool {
        handsFreeOn && (voiceCommands.isListening || (stage == .recording && usesSpeech))
    }

    @ObservationIgnored private let speaker = AVSpeechSynthesizer()
    private let voiceCommands = MiraCameraVoiceCommandListener()
    private var voiceCommandClearTask: Task<Void, Never>?
    private var voiceLocale = "en-IN"
    private let clock = ContinuousClock()
    private static var draftOwners: [URL: UUID] = [:]
    private let ownerID = UUID()
    private let drafts: MiraCameraDrafts
    private var language: MiraLanguage = .english
    private var writingSystem: MiraWritingSystem = .romanised
    private var cameraOpen = false
    private var interruptionPending = false
    private let shot: MiraShot
    private let words: [String]
    private let expectedWords: [String]
    private var countdown: Task<Void, Never>?
    private var recording: Task<Void, Never>?
    private var lastAction: (action: Action, time: ContinuousClock.Instant)?
    private var lastTip: ContinuousClock.Instant?
    private var readySince: ContinuousClock.Instant?
    private var lastReadyFrame: ContinuousClock.Instant?
    private var countdownIsAutomatic = false
    private var recordingStart: ContinuousClock.Instant?
    private var lineFinished: ContinuousClock.Instant?
    private var allWordsHeard = false
    private var usesSpeech = false
    private var speechWasAvailable = false
    private var timedStart: ContinuousClock.Instant?
    private var timedStartIndex = 0
    private var frames = 0
    private var checkedFrames = 0
    private var framesInGuide = 0
    private var activeFile: URL?
    private var closed = false
    private var paused = false
    private var openingID = UUID()

    init(shot: MiraShot, projectID: UUID, boardID: UUID, mediaDirectory: URL, assignedClipID: UUID?) {
        self.shot = shot
        self.framingGuides = shot.resolvedFramingGuides
        drafts = MiraCameraDrafts(
            mediaDirectory: mediaDirectory, projectID: projectID, boardID: boardID,
            shotID: shot.id, assignedClipID: assignedClipID
        )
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

    func open(language: MiraLanguage, writingSystem: MiraWritingSystem = .romanised) async {
        guard Self.draftOwners[drafts.shotDirectory] == nil || Self.draftOwners[drafts.shotDirectory] == ownerID else {
            stage = .fallback("Finish this shot in the other window first.")
            return
        }
        Self.draftOwners[drafts.shotDirectory] = ownerID
        closed = false
        self.language = language
        self.writingSystem = writingSystem
        do {
            (takes, selectedID) = try drafts.restore()
            if !takes.isEmpty {
                stage = .review
                return
            }
        } catch {
            stage = .fallback("Mira could not open your saved takes. Try again when your phone has more space.")
            return
        }
        await openCamera()
    }

    private func openCamera() async {
        guard !closed else { return }
        stage = .opening
        let run = UUID()
        openingID = run
        capture.onFraming = { [weak self] report in self?.receive(report) }
        capture.onWords = { [weak self] transcript in self?.receive(transcript) }
        capture.onSpeechUnavailable = { [weak self] in self?.startTimedWords() }
        capture.onInterruption = { [weak self] file in self?.interrupted(file) }
        let locale = (language == .english || (language == .hinglish && writingSystem == .romanised)) ? "en-IN" : "hi-IN"
        voiceLocale = locale
        let preferredPosition: AVCaptureDevice.Position = shot.pictureType == .closeUp ? .back : .front
        let access = await capture.open(
            framing: shot.pictureType, guides: framingGuides, locale: locale,
            needsSpeech: !words.isEmpty || handsFreeOn,
            position: preferredPosition
        )
        guard !closed, openingID == run, !Task.isCancelled else { return }
        cameraOpen = access == .ready
        if cameraOpen {
            stage = .preview
        } else if takes.isEmpty {
            stage = .fallback(access.message)
        } else {
            error = access.message + ". You can keep an earlier take."
            canRetake = false
            stage = .review
        }
    }

    func close() {
        closed = true
        countdown?.cancel()
        recording?.cancel()
        voiceCommandClearTask?.cancel()
        voiceCommands.stop()
        speaker.stopSpeaking(at: .immediate)
        capture.close()
        if let activeFile { try? FileManager.default.removeItem(at: activeFile) }
        cameraOpen = false
        if Self.draftOwners[drafts.shotDirectory] == ownerID {
            Self.draftOwners[drafts.shotDirectory] = nil
        }
    }

    func discardDrafts() {
        guard Self.draftOwners[drafts.shotDirectory] == ownerID else { return }
        drafts.discard()
        for take in takes where !drafts.contains(take.url) {
            try? FileManager.default.removeItem(at: take.url)
        }
    }

    func pause() {
        paused = true
        voiceCommands.stop()
        speaker.stopSpeaking(at: .immediate)
        readySince = nil
        inFrame = false
        alignedGuideIDs = []
        if case .countdown = stage { cancelCountdown() }
    }

    func resume() {
        paused = false
        syncVoiceCommands()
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
        switch stage {
        case .starting, .recording, .finishing:
            interruptionPending = true
            recording?.cancel()
            capture.interrupt()
        case .review, .saving:
            cameraOpen = false
            capture.close()
        case .opening, .countdown, .preview:
            interrupted(nil)
            capture.close()
        default: break
        }
    }

    func flipCamera() async {
        guard stage == .preview else { return }
        readySince = nil
        inFrame = false
        tip = ""
        await capture.toggleCamera()
    }

    func recordTapped() {
        guard stage == .preview, acceptTap(.record) else { return }
        beginCountdown(automatic: false)
    }

    func stopTapped() {
        guard stage == .recording, acceptTap(.stop) else { return }
        recording?.cancel()
        recording = Task { await finishTake() }
    }

    func retry() {
        guard stage == .review, canRetake, acceptTap(.retry) else { return }
        tip = ""
        error = nil
        readySince = nil
        inFrame = false
        wordsIndex = 0
        if cameraOpen {
            stage = .preview
            capture.resetFraming()
        } else {
            stage = .opening
            Task { await openCamera() }
        }
    }

    func select(_ take: Take) {
        guard stage == .review else { return }
        selectedID = take.id
        error = nil
        saveDraftIndex()
    }

    func beginSaving() -> Bool {
        guard stage == .review, acceptTap(.keep) else { return false }
        stage = .saving
        error = nil
        return true
    }

    func saveFailed(_ message: String) {
        error = message
        stage = .review
    }

    private func acceptTap(_ action: Action) -> Bool {
        let now = clock.now
        if let lastAction, lastAction.action == action, lastAction.time.duration(to: now) < .milliseconds(600) {
            return false
        }
        lastAction = (action, now)
        return true
    }

    private func syncVoiceCommands() {
        guard handsFreeOn, !closed, !paused, (stage == .preview || stage == .review) else {
            voiceCommands.stop()
            return
        }
        guard !voiceCommands.isListening else { return }
        voiceCommands.start(locale: voiceLocale, isFixture: capture.isFixture) { [weak self] command in
            self?.handleVoiceCommand(command)
        }
    }

    func handleVoiceCommand(_ command: MiraCameraVoiceCommand) {
        guard handsFreeOn, !closed, !paused else { return }
        switch (stage, command) {
        case (.preview, .record):
            flashVoiceCommand(command)
            recordTapped()
        case (.recording, .stop):
            flashVoiceCommand(command)
            stopTapped()
        case (.review, .retake):
            flashVoiceCommand(command)
            retry()
        case (.review, .keep):
            flashVoiceCommand(command)
            onVoiceKeep?()
        default:
            break
        }
    }

    private func flashVoiceCommand(_ command: MiraCameraVoiceCommand) {
        lastVoiceCommand = command.displayLabel
        voiceCommandClearTask?.cancel()
        voiceCommandClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.lastVoiceCommand = nil
        }
    }

    private func receive(_ report: MiraCameraFrameReport) {
        guard !closed else { return }
        let cue = report.cue
        alignedGuideIDs = report.alignedGuideIDs
        let now = clock.now
        lastReadyFrame = cue == .ready ? now : nil
        if stage == .recording {
            frames += 1
            guard let cue else {
                inFrame = false
                return
            }
            checkedFrames += 1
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
        guard voiceOn, capture.activateTipAudio() else { return }
        let line = AVSpeechUtterance(string: text)
        let voiceLocale = language == .hindi ? "hi-IN" : "en-IN"
        line.voice = AVSpeechSynthesisVoice(language: voiceLocale) ?? AVSpeechSynthesisVoice(language: "en-US")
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
        checkedFrames = 0
        framesInGuide = 0
        interruptionPending = false
        usesSpeech = false
        speechWasAvailable = false
        timedStart = nil
        timedStartIndex = 0
        error = nil
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("mira-take-\(UUID().uuidString).mov")
        activeFile = file
        do {
            let activeSpeech = try await capture.startRecording(to: file, words: Self.scriptWords(shot))
            guard !closed, !interruptionPending, stage == .starting else { return }
            speechWasAvailable = activeSpeech
            usesSpeech = activeSpeech && timedStart == nil
            recordingStart = clock.now
            stage = .recording
            recording = Task { await followTake() }
        } catch MiraCameraFailure.interrupted {
            return
        } catch {
            guard !closed, !interruptionPending, stage == .starting else { return }
            discardFailedTake(file)
        }
    }

    private func receive(_ transcript: String) {
        guard stage == .recording || stage == .starting else { return }
        if handsFreeOn, stage == .recording, MiraCameraVoiceCommand.parse(transcript) == .stop {
            handleVoiceCommand(.stop)
            return
        }
        guard !expectedWords.isEmpty else { return }
        let heard = transcript.split(whereSeparator: \.isWhitespace)
            .map { Self.normalized(String($0)) }.filter { !$0.isEmpty }
        var matched = 0
        for word in heard where matched < expectedWords.count {
            if word == expectedWords[matched] { matched += 1 }
        }
        allWordsHeard = matched == expectedWords.count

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
        wordsIndex = max(wordsIndex, matched, progress)
        let ending = expectedWords.suffix(3)
        let reachedEnding = heard.suffix(ending.count).elementsEqual(ending)
            && (progress == expectedWords.count || !Self.hasEarlierEnding(expectedWords, ending: ending))
        if allWordsHeard || reachedEnding {
            lineFinished = lineFinished ?? clock.now
        } else {
            lineFinished = nil
        }
    }

    private static func hasEarlierEnding(_ words: [String], ending: ArraySlice<String>) -> Bool {
        let lastStart = words.count - ending.count
        return (0..<lastStart).contains { start in
            words[start..<(start + ending.count)].elementsEqual(ending)
        }
    }

    private static func normalized(_ word: String) -> String {
        String(word.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    private func startTimedWords() {
        guard stage == .starting || stage == .recording, timedStart == nil else { return }
        usesSpeech = false
        timedStartIndex = wordsIndex
        timedStart = clock.now
    }

    private func followTake() async {
        guard let recordingStart else { return }
        let planned = max(1, max(shot.recordingSeconds, shot.editedSeconds))
        let earliestAutoStop = recordingStart.advanced(by: .seconds(shot.editedSeconds))
        while !Task.isCancelled && stage == .recording {
            let now = clock.now
            var timedOut = false
            if !usesSpeech {
                let timed = (timedStart ?? recordingStart).duration(to: now).components
                let seconds = Double(timed.seconds) + Double(timed.attoseconds) / 1e18
                let rate = Double(words.count) / Double(planned)
                let remaining = words.count - timedStartIndex
                wordsIndex = max(wordsIndex, timedStartIndex + Int(min(Double(remaining), seconds * rate)))
                let length = rate > 0 ? Double(remaining) / rate : Double(planned)
                timedOut = seconds >= length + 1.5
            }
            let completed = lineFinished.map { $0.duration(to: now) >= .milliseconds(700) } ?? false
            if now >= earliestAutoStop && (completed || timedOut) {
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
            guard !closed, stage == .finishing else { return }
            appendTake(file)
        } catch MiraCameraFailure.interrupted {
            return
        } catch {
            guard !closed, !interruptionPending, stage == .finishing else { return }
            discardFailedTake(file)
        }
    }

    private func appendTake(_ file: URL) {
        guard Self.draftOwners[drafts.shotDirectory] == ownerID, activeFile == file else { return }
        let id = UUID()
        let url: URL
        do {
            url = try drafts.retain(file, id: id)
        } catch {
            url = file
            self.error = "Keep this take before you leave. Mira could not save it for later."
        }
        let frameVerdict: Bool? = checkedFrames >= 3 && checkedFrames * 2 > frames
            ? framesInGuide * 4 >= frames * 3 : nil
        let checkedWords = speechWasAvailable && (usesSpeech || lineFinished != nil)
        let wordsVerdict: Bool? = allWordsHeard ? true : (checkedWords ? false : nil)
        takes.append(Take(id: id, url: url, framing: frameVerdict, words: wordsVerdict))
        activeFile = nil
        selectedID = bestTake?.id
        saveDraftIndex()
        stage = .review
    }

    private func saveDraftIndex() {
        do {
            try drafts.save(takes, selectedID: selectedID)
        } catch {
            self.error = "Keep this take before you leave. Mira could not save your take details."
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

    private func interrupted(_ file: URL?) {
        guard !closed else { return }
        openingID = UUID()
        cameraOpen = false
        interruptionPending = false
        countdown?.cancel()
        recording?.cancel()
        speaker.stopSpeaking(at: .immediate)
        if let file, file == activeFile {
            appendTake(file)
        } else if let activeFile {
            try? FileManager.default.removeItem(at: activeFile)
            self.activeFile = nil
        }
        switch stage {
        case .saving: break
        default:
            if takes.isEmpty {
                stage = .fallback("The camera stopped. You can film with your camera.")
            } else {
                error = "The camera stopped. You can keep a take or try again."
                stage = .review
            }
        }
    }
}

private struct MiraCameraDrafts {
    private struct Entry: Codable {
        let id: UUID
        let framing: Bool?
        let words: Bool?
    }

    private struct Index: Codable {
        let entries: [Entry]
        let selectedID: UUID?
    }

    let shotDirectory: URL
    let directory: URL
    private let root: URL
    private var indexURL: URL { directory.appendingPathComponent("takes.json") }
    private let files = FileManager.default

    init(mediaDirectory: URL, projectID: UUID, boardID: UUID, shotID: UUID, assignedClipID: UUID?) {
        root = mediaDirectory.appendingPathComponent("CameraTakes", isDirectory: true)
        shotDirectory = root.appendingPathComponent(projectID.uuidString, isDirectory: true)
            .appendingPathComponent(boardID.uuidString, isDirectory: true)
            .appendingPathComponent(shotID.uuidString, isDirectory: true)
        directory = shotDirectory.appendingPathComponent(assignedClipID?.uuidString ?? "unassigned", isDirectory: true)
    }

    @MainActor func restore() throws -> ([MiraCameraCoach.Take], UUID?) {
        guard files.fileExists(atPath: directory.path) else { return ([], nil) }
        let urls = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let index = (try? Data(contentsOf: indexURL)).flatMap { try? JSONDecoder().decode(Index.self, from: $0) }
        var movies = Dictionary(uniqueKeysWithValues: urls.compactMap { url -> (UUID, URL)? in
            guard url.pathExtension == "mov", let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent)
            else { return nil }
            return (id, url)
        })
        var takes = (index?.entries ?? []).compactMap { entry -> MiraCameraCoach.Take? in
            guard let url = movies.removeValue(forKey: entry.id) else { return nil }
            return .init(id: entry.id, url: url, framing: entry.framing, words: entry.words)
        }
        for (id, url) in movies.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            takes.append(.init(id: id, url: url, framing: nil, words: nil))
        }
        let selected = takes.first { $0.id == index?.selectedID } ?? takes.max { $0.score < $1.score }
        return (takes, selected?.id)
    }

    func retain(_ source: URL, id: UUID) throws -> URL {
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        var backupRoot = root
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try backupRoot.setResourceValues(flags)
        let url = directory.appendingPathComponent(id.uuidString).appendingPathExtension("mov")
        try files.moveItem(at: source, to: url)
        return url
    }

    @MainActor func save(_ takes: [MiraCameraCoach.Take], selectedID: UUID?) throws {
        let entries = takes.filter { contains($0.url) }
            .map { Entry(id: $0.id, framing: $0.framing, words: $0.words) }
        try JSONEncoder().encode(Index(entries: entries, selectedID: selectedID)).write(to: indexURL, options: .atomic)
    }

    func contains(_ file: URL) -> Bool {
        file.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path
    }

    func discard() {
        try? files.removeItem(at: directory)
    }
}
