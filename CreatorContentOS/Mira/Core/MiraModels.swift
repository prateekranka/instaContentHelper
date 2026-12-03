import Foundation

enum MiraLanguage: String, Codable, CaseIterable, Sendable {
    case english = "English"
    case hindi = "Hindi"
    case hinglish = "Hinglish"
}
enum MiraWritingSystem: String, Codable, CaseIterable, Sendable {
    case devanagari = "Devanagari"
    case romanised = "Romanised"
}
enum MiraStyle: String, Codable, CaseIterable, Sendable {
    case talking = "Talking to camera"
    case voiceover = "Voiceover"
    case either = "Either"
}
struct MiraProfile: Codable, Equatable, Sendable {
    var name = ""
    var themes = ""
    var audience = ""
    var language: MiraLanguage = .english
    var writingSystem: MiraWritingSystem = .romanised
    var tone = "Conversational, everyday"
    var avoid = ""
    var samples = ""
    var solo = true
}
struct MiraConstraints: Codable, Equatable, Sendable {
    var filmingMinutes = 20
    var location = "Home"
    var style: MiraStyle = .either
    var reelSeconds = 30
    var equipment = "Phone; no tripod assumed"
    mutating func populate(from text: String) {
        let lower = text.lowercased()
        if let match = lower.range(
            of: #"\b\d{1,3}\s*(minutes?|mins?|मिनट)"#, options: .regularExpression),
            let number = Int(lower[match].prefix(while: { $0.isNumber })), (1...180).contains(number)
        {
            filmingMinutes = number
        }
        let explicitHome = lower.contains("ghar") || lower.contains("home") || lower.contains("घर")
        let gymNegated = lower.contains("cannot") || lower.contains("can't") || lower.contains("not at the gym")
            || lower.contains("no gym") || lower.contains("gym nahi") || lower.contains("not gym")
        if lower.contains("gym") && !gymNegated && !explicitHome {
            location = "Gym"
        }
        if explicitHome {
            location = "Home"
        }
        if lower.contains("kitchen") || lower.contains("रसोई") { location = "Kitchen at home" }
        if lower.contains("outside") || lower.contains("outdoor") || lower.contains("park") { location = "Outside" }
        if lower.contains("no tripod") || lower.contains("tripod nahi") {
            equipment = "Phone on a stable shelf or table; no tripod"
        }
    }
}
struct MiraIdea: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var title: String
    var hook: String
    var visual: String
    var fit: String
    var filmingMinutes: Int
    var setup: String
}
struct MiraScript: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var hook: String
    var spoken: String
    var caption: String
    var durationSeconds: Int
    var language: String
}
enum MiraFrameType: String, Codable, Sendable {
    case face, headShoulders, halfBody, fullBody, side, closeUp

    var label: String {
        switch self {
        case .face: "face"
        case .headShoulders: "head and shoulders"
        case .halfBody: "half body"
        case .fullBody: "full body"
        case .side: "side view"
        case .closeUp: "close-up"
        }
    }

    static func forFraming(_ framing: String) -> Self {
        let text = framing.lowercased().replacingOccurrences(of: "-", with: " ")
        if ["side", "profile view"].contains(where: text.contains) { return .side }
        if ["full body", "whole body", "head to toe", "head to feet"].contains(where: text.contains) {
            return .fullBody
        }
        if ["shoulder", "chest up"].contains(where: text.contains) { return .headShoulders }
        if ["hands", "bowl", "food", "plate", "object"].contains(where: text.contains) { return .closeUp }
        if ["face", "head only"].contains(where: text.contains) { return .face }
        if ["close up", "closeup"].contains(where: text.contains) { return .closeUp }
        return .halfBody
    }
}
struct MiraFramingGuide: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable {
        case subject, prop, horizon
    }

    var id = UUID()
    var label: String
    var kind: Kind = .prop
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    init(id: UUID = UUID(), label: String, kind: Kind = .prop, x: Double, y: Double, width: Double, height: Double) {
        self.id = id
        self.label = label
        self.kind = kind
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    private enum CodingKeys: String, CodingKey {
        case id, label, kind, x, y, width, height
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        label = try values.decode(String.self, forKey: .label)
        kind = try values.decodeIfPresent(Kind.self, forKey: .kind) ?? .prop
        x = try values.decode(Double.self, forKey: .x)
        y = try values.decode(Double.self, forKey: .y)
        width = try values.decode(Double.self, forKey: .width)
        height = try values.decode(Double.self, forKey: .height)
    }

    var normalizedRect: CGRect {
        let clampedX = min(max(0, x), 0.95)
        let clampedY = min(max(0, y), 0.95)
        let clampedW = min(max(0.05, width), 1.0 - clampedX)
        let clampedH = min(max(0.05, height), 1.0 - clampedY)
        return CGRect(x: clampedX, y: clampedY, width: clampedW, height: clampedH)
    }
}

struct MiraShot: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var purpose: String
    var editedSeconds: Int
    var recordingSeconds: Int
    var location: String
    var props: String
    var placement: String
    var distance = ""
    var framing = ""
    var frameType: MiraFrameType?
    var framingGuides: [MiraFramingGuide]? = nil
    var targetPitchDegrees: Double? = nil
    var pictureType: MiraFrameType { frameType ?? .forFraming(framing) }
    var action: String
    var words: String
    var voiceover: Bool
    var onScreenText: String
    var simplerAlternative: String
    func sameContent(as other: MiraShot) -> Bool {
        var copy = self
        copy.id = other.id
        copy.frameType = other.frameType
        return copy == other
    }

    var resolvedTargetPitchDegrees: Double? {
        if let targetPitchDegrees { return targetPitchDegrees }
        let combined = "\(placement) \(framing)".lowercased()
        if ["overhead", "top-down", "top down", "flat lay", "flat-lay", "from above", "bird"]
            .contains(where: combined.contains) {
            return 90
        }
        if ["45", "tabletop", "counter", "angled down", "tilted down", "desk"]
            .contains(where: combined.contains) {
            return 45
        }
        if ["eye level", "eye-level", "chest", "straight on", "upright", "shelf", "tripod"]
            .contains(where: combined.contains) {
            return 0
        }
        return pictureType == .closeUp ? 45 : 0
    }

    var targetPitchLabel: String? {
        guard let pitch = resolvedTargetPitchDegrees else { return nil }
        let rounded = Int(pitch.rounded())
        if rounded >= 75 { return "\(rounded)° Overhead" }
        if rounded >= 25 { return "\(rounded)° Tabletop" }
        return "\(rounded)° Eye-level"
    }

    var resolvedFramingGuides: [MiraFramingGuide] {
        if let framingGuides, !framingGuides.isEmpty { return framingGuides }
        let propNames = Self.extractedProps(from: props)
        guard !propNames.isEmpty else { return [] }
        let isCloseUp = pictureType == .closeUp
        let count = propNames.count
        return propNames.enumerated().map { index, label in
            let slotWidth: Double = count == 1 ? 0.44 : (count == 2 ? 0.36 : 0.27)
            let gap: Double = 0.04
            let totalWidth = Double(count) * slotWidth + Double(max(0, count - 1)) * gap
            let startX = (1.0 - totalWidth) / 2.0
            let x = startX + Double(index) * (slotWidth + gap)
            let y: Double = isCloseUp ? (index % 2 == 0 ? 0.34 : 0.44) : 0.56
            let height: Double = isCloseUp ? 0.24 : 0.18
            return MiraFramingGuide(label: label, kind: .prop, x: x, y: y, width: slotWidth, height: height)
        }
    }

    private static func extractedProps(from raw: String) -> [String] {
        let ignored: Set<String> = [
            "none", "no props", "nothing", "n/a", "na", "phone", "tripod", "phone only",
            "just your phone", "camera", "ring light", "window light",
            "shelf", "stable shelf", "a stable shelf", "phone stand", "stand", "prop up",
        ]
        let normalized = raw
            .replacingOccurrences(of: " and ", with: ",", options: .caseInsensitive)
            .replacingOccurrences(of: "&", with: ",")
            .replacingOccurrences(of: ";", with: ",")
            .replacingOccurrences(of: "·", with: ",")
        var seen: Set<String> = []
        return normalized
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { item in
                let lower = item.lowercased()
                guard !lower.isEmpty, lower.count <= 26, !ignored.contains(lower),
                      !lower.hasPrefix("no "), !lower.hasPrefix("none") else { return false }
                return seen.insert(lower).inserted
            }
            .prefix(3)
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
    }
}
extension MiraShot {
    private enum CodingKeys: String, CodingKey {
        case id, purpose, editedSeconds, recordingSeconds, location, props, placement, distance, framing,
            frameType, framingGuides, targetPitchDegrees, action, words, voiceover, onScreenText, simplerAlternative
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        purpose = try values.decode(String.self, forKey: .purpose)
        editedSeconds = try values.decode(Int.self, forKey: .editedSeconds)
        recordingSeconds = try values.decode(Int.self, forKey: .recordingSeconds)
        location = try values.decode(String.self, forKey: .location)
        props = try values.decode(String.self, forKey: .props)
        placement = try values.decode(String.self, forKey: .placement)
        distance = try values.decodeIfPresent(String.self, forKey: .distance) ?? ""
        framing = try values.decodeIfPresent(String.self, forKey: .framing) ?? ""
        frameType = try values.decodeIfPresent(MiraFrameType.self, forKey: .frameType)
        framingGuides = try values.decodeIfPresent([MiraFramingGuide].self, forKey: .framingGuides)
        targetPitchDegrees = try values.decodeIfPresent(Double.self, forKey: .targetPitchDegrees)
        action = try values.decode(String.self, forKey: .action)
        words = try values.decode(String.self, forKey: .words)
        voiceover = try values.decode(Bool.self, forKey: .voiceover)
        onScreenText = try values.decode(String.self, forKey: .onScreenText)
        simplerAlternative = try values.decode(String.self, forKey: .simplerAlternative)
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(purpose, forKey: .purpose)
        try values.encode(editedSeconds, forKey: .editedSeconds)
        try values.encode(recordingSeconds, forKey: .recordingSeconds)
        try values.encode(location, forKey: .location)
        try values.encode(props, forKey: .props)
        try values.encode(placement, forKey: .placement)
        try values.encodeIfPresent(distance.isEmpty ? nil : distance, forKey: .distance)
        try values.encodeIfPresent(framing.isEmpty ? nil : framing, forKey: .framing)
        try values.encodeIfPresent(frameType, forKey: .frameType)
        try values.encodeIfPresent(framingGuides?.isEmpty == false ? framingGuides : nil, forKey: .framingGuides)
        try values.encodeIfPresent(targetPitchDegrees, forKey: .targetPitchDegrees)
        try values.encode(action, forKey: .action)
        try values.encode(words, forKey: .words)
        try values.encode(voiceover, forKey: .voiceover)
        try values.encode(onScreenText, forKey: .onScreenText)
        try values.encode(simplerAlternative, forKey: .simplerAlternative)
    }
}
struct MiraRequirement: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var kind: String
    var value: String
    var excerpt: String
}
struct MiraBrief: Codable, Equatable, Sendable {
    var original = ""
    var requirements: [MiraRequirement] = []
    var unresolved: [String] = []
    var confirmed = false
    var revision = 0
}
struct MiraRequirementMapping: Codable, Equatable, Sendable {
    var requirementID: UUID
    var shotIDs: [UUID]
    var scriptExcerpt: String
}
struct MiraStoryboard: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var sourceScriptID: UUID
    var requirementsRevision: Int
    var shots: [MiraShot]
    var mappings: [MiraRequirementMapping]
}

struct MiraShotPictureSource: Codable, Equatable, Sendable {
    let jobID: UUID
    var shotIDs: [UUID: UUID]
}
enum MiraOperation: String, Codable, Sendable {
    case ideas, todayIdea, script, storyboard, reviseScript, reviseShot, reviseStoryboard, requirements
    case brandDoc, pickIdea
}
enum MiraGenerationState: String, Codable, Sendable {
    case idle, working, failed, cancelled, succeeded
}
struct MiraGenerationInput: Codable, Equatable, Sendable {
    var operation: MiraOperation
    var profile: MiraProfile
    var constraints: MiraConstraints
    var request: String
    var recentIdeas: [String]
    var idea: MiraIdea?
    var script: MiraScript?
    var storyboard: MiraStoryboard?
    var brief: MiraBrief?
    var targetShotID: UUID?
    var angle: String?
    var brandDoc: MiraBrandDocument?
    var bestPostPatterns: [String]?
    var dealChecklist: MiraDealChecklist?
    var avoid: [String]?
    var brandInput: MiraBrandJobInput?
}
struct MiraOutput: Codable, Equatable, Sendable {
    var ideas: [MiraIdea]?
    var script: MiraScript?
    var storyboard: MiraStoryboard?
    var brief: MiraBrief?
    var conflicts: [String] = []
    var brandDoc: MiraBrandDocument?
    var reason: String?
    init(
        ideas: [MiraIdea]? = nil, script: MiraScript? = nil, storyboard: MiraStoryboard? = nil,
        brief: MiraBrief? = nil, conflicts: [String] = [], brandDoc: MiraBrandDocument? = nil, reason: String? = nil
    ) {
        self.ideas = ideas
        self.script = script
        self.storyboard = storyboard
        self.brief = brief
        self.conflicts = conflicts
        self.brandDoc = brandDoc
        self.reason = reason
    }

    private enum CodingKeys: String, CodingKey {
        case ideas, script, storyboard, brief, conflicts, brandDoc, reason
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            ideas: try values.decodeIfPresent([MiraIdea].self, forKey: .ideas),
            script: try values.decodeIfPresent(MiraScript.self, forKey: .script),
            storyboard: try values.decodeIfPresent(MiraStoryboard.self, forKey: .storyboard),
            brief: try values.decodeIfPresent(MiraBrief.self, forKey: .brief),
            conflicts: try values.decodeIfPresent([String].self, forKey: .conflicts) ?? [],
            brandDoc: try values.decodeIfPresent(MiraBrandDocument.self, forKey: .brandDoc),
            reason: try values.decodeIfPresent(String.self, forKey: .reason))
    }
}
struct MiraJob: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var inputRevision: Int
    var input: MiraGenerationInput
    var state: MiraGenerationState = .working
    var output: MiraOutput?
    var error: String?
    var creatorID: UUID?
}
struct MiraTodayCard: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var job: MiraJob
    var previousOutput: MiraOutput?
    var output: MiraOutput? { job.output ?? previousOutput }
    var ready: Bool { job.state == .succeeded && job.output?.ideas?.count == 1 }
}
struct MiraPosition: Codable, Equatable, Sendable {
    var projectID: UUID?
    var screen = "project"
    var shotIndex = 0
}
enum MiraTab: String, Codable, Hashable, Sendable { case today, projects, deals }
enum MiraProjectScreen: String, Codable, CaseIterable, Sendable {
    case ideas, script, shots, shooting, todayCards, words
}
enum MiraRoute: Codable, Hashable, Sendable {
    case project(UUID)
    case shooting(UUID)
    case todayCards(UUID)
    case words(UUID)
    case done(UUID)
    var projectID: UUID {
        switch self {
        case .project(let id), .shooting(let id), .todayCards(let id), .words(let id), .done(let id): id
        }
    }
}
struct MiraNavigation: Codable, Equatable, Sendable {
    var tab: MiraTab = .today
    var today: [MiraRoute] = []
    var projects: [MiraRoute] = []
    var activePath: [MiraRoute] { tab == .today ? today : projects }
}
struct MiraUndo: Codable, Equatable, Sendable {
    struct CardSelection: Codable, Equatable, Sendable {
        var title: String
        var ideaID: UUID?
        var constraints: MiraConstraints
    }

    var scriptID: UUID?
    var storyboardID: UUID?
    var brief: MiraBrief
    var filmed: [UUID]
    var review: [UUID]
    var shotIndex: Int?
    var startedFilming: Bool?
    var approvedScriptID: UUID?
    var cardSelection: CardSelection?
}
struct MiraProject: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var title = "Untitled Reel"
    var createdAt = Date()
    var updatedAt = Date()
    var archived = false
    var request = ""
    var constraints = MiraConstraints()
    var ideas: [MiraIdea] = []
    var selectedIdeaID: UUID?
    var scripts: [MiraScript] = []
    var activeScriptID: UUID?
    var approvedScriptID: UUID?
    var storyboards: [MiraStoryboard] = []
    var activeStoryboardID: UUID?
    var brief = MiraBrief()
    var filmed: [UUID] = []
    var needsReview: [UUID] = []
    var shotIndex = 0
    var startedFilming = false
    var inputRevision = 0
    var job: MiraJob?
    var undo: [MiraUndo] = []
    var todayCards: [MiraTodayCard]?
    var dealID: UUID?
    var delivery: MiraDelivery?
    var shotPictureSources: [UUID: MiraShotPictureSource]?
    var hasWorkingCards: Bool { todayCards?.contains { $0.job.state == .working } == true }
    var isDemo = false
    var lastScreen: MiraProjectScreen?
    var script: MiraScript? { scripts.first { $0.id == activeScriptID } }
    var storyboard: MiraStoryboard? { storyboards.first { $0.id == activeStoryboardID } }
    var idea: MiraIdea? { ideas.first { $0.id == selectedIdeaID } }
    var briefState: MiraBriefState { MiraBriefState(saved: brief) }
    var effectiveBriefRevision: Int { briefState.confirmedRecord?.revision ?? 0 }
    var isApproved: Bool { script != nil && approvedScriptID == activeScriptID }
    var canFilm: Bool { isApproved && storyboard != nil && !shotsNeedUpdate }
    var shotsNeedUpdate: Bool {
        guard let storyboard else { return false }
        guard let script else { return true }
        return storyboardIsStale || !MiraValidation.matchesDialogue(storyboard, script: script)
    }
    func editorScreen(remembering lastScreen: MiraProjectScreen?) -> MiraProjectScreen {
        guard idea != nil else { return .ideas }
        if storyboard != nil && (lastScreen == nil || lastScreen == .shots || lastScreen == .shooting) {
            return .shots
        }
        return .script
    }
    func todayResumePath(remembering lastScreen: MiraProjectScreen?) -> [MiraRoute] {
        guard todayCards?.isEmpty == false else { return resumePath(remembering: lastScreen) }
        if case .approving = stage { return [.todayCards(id), .words(id)] }
        if lastScreen == .words, script != nil { return [.todayCards(id), .words(id)] }
        if lastScreen == .shooting, storyboard != nil, !storyboardIsStale {
            return [.todayCards(id), isApproved ? .shooting(id) : .words(id)]
        }
        return [.todayCards(id)]
    }
    func resumePath(remembering lastScreen: MiraProjectScreen?) -> [MiraRoute] {
        var path: [MiraRoute] = [.project(id)]
        if case .approving = stage { return [.project(id), .words(id)] }
        if lastScreen == .words, script != nil { return [.project(id), .words(id)] }
        if lastScreen == .shooting, storyboard != nil, !storyboardIsStale {
            path.append(isApproved ? .shooting(id) : .words(id))
        }
        return path
    }
    var storyboardIsStale: Bool {
        guard let board = storyboard else { return false }
        return board.sourceScriptID != activeScriptID
            || board.requirementsRevision != effectiveBriefRevision
    }
    var stage: MiraReelProgress { MiraReelProgress.choosing.handle(.workChanged(self)) }
    var nextAction: String { stage.nextAction.title }
    mutating func touch() {
        updatedAt = Date()
        inputRevision += 1
    }
    mutating func receive(_ result: MiraJob) throws -> Bool {
        guard let pending = job, pending.id == result.id, pending.state != .cancelled else {
            return false
        }
        guard result.inputRevision == pending.inputRevision, result.input == pending.input else {
            throw MiraError.invalid("Generation result does not match the saved request.")
        }
        if result.state == .succeeded && result.output == nil {
            throw MiraError.invalid(
                "Generation finished without an artifact. Your saved work is unchanged.")
        }
        if let output = result.output {
            try MiraValidation.validate(output, for: pending.input.operation, input: pending.input)
        }
        job = result
        return result.state == .succeeded && result.inputRevision == inputRevision
    }
    mutating func select(_ idea: MiraIdea) {
        if selectedIdeaID != idea.id {
            activeScriptID = nil
            approvedScriptID = nil
            activeStoryboardID = nil
            startedFilming = false
        }
        selectedIdeaID = idea.id
        title = idea.title
        touch()
    }
    mutating func editScript(_ value: MiraScript) {
        guard value != script else { return }
        checkpoint()
        var revised = value
        revised.id = UUID()
        scripts.append(revised)
        activeScriptID = revised.id
        approvedScriptID = nil
        touch()
    }
    mutating func checkpoint(cardSelection: MiraUndo.CardSelection? = nil) {
        undo.append(
            MiraUndo(
                scriptID: activeScriptID, storyboardID: activeStoryboardID, brief: brief, filmed: filmed,
                review: needsReview, shotIndex: shotIndex, startedFilming: startedFilming,
                approvedScriptID: approvedScriptID, cardSelection: cardSelection))
        if undo.count > 30 { undo.removeFirst() }
    }
    mutating func undoLastChange() {
        guard let old = undo.popLast() else { return }
        let sameStoryboard = activeStoryboardID == old.storyboardID
        activeScriptID = old.scriptID
        activeStoryboardID = old.storyboardID
        brief = old.brief
        approvedScriptID = old.approvedScriptID
        if !sameStoryboard {
            filmed = old.filmed
            needsReview = old.review
            shotIndex = min(old.shotIndex ?? shotIndex, max(0, (storyboard?.shots.count ?? 0) - 1))
            startedFilming = old.startedFilming ?? startedFilming
        }
        if let selection = old.cardSelection {
            title = selection.title
            selectedIdeaID = selection.ideaID
            constraints = selection.constraints
        }
        touch()
    }
    mutating func apply(_ output: MiraOutput, operation: MiraOperation) throws {
        try MiraValidation.validate(output, for: operation, input: job?.input)
        guard output.conflicts.isEmpty else {
            throw MiraError.invalid("Resolve the proposed conflicts before applying this plan.")
        }
        if let board = output.storyboard {
            guard let current = output.script ?? script, board.sourceScriptID == current.id,
                board.requirementsRevision == effectiveBriefRevision
            else {
                throw MiraError.invalid(
                    "Shot list belongs to an older script or brief. Generate an updated proposal.")
            }
        }
        checkpoint()
        if let options = output.ideas {
            for var idea in options {
                if ideas.contains(where: { $0.id == idea.id }) { idea.id = UUID() }
                ideas.append(idea)
            }
        }
        var newScriptID: UUID?
        if var script = output.script {
            script.id = UUID()
            newScriptID = script.id
            scripts.append(script)
            activeScriptID = script.id
            approvedScriptID = nil
        }
        if var board = output.storyboard {
            if let newScriptID { board.sourceScriptID = newScriptID }
            installStoryboard(board)
        }
        if let brief = output.brief, let next = briefState.handle(.extracted(brief)) {
            self.brief = next.record
        }
        touch()
    }
    mutating func makeTodayCard(_ cardID: UUID) -> Bool {
        guard let card = todayCards?.first(where: { $0.id == cardID }), card.ready else { return false }
        return installIdea(from: card.job, pictureSource: card.output?.storyboard.flatMap { shotPictureSources?[$0.id] })
    }

    mutating func installIdea(from job: MiraJob, pictureSource: MiraShotPictureSource?) -> Bool {
        guard var idea = job.output?.ideas?.first, var script = job.output?.script,
            var board = job.output?.storyboard, board.requirementsRevision == effectiveBriefRevision
        else { return false }
        checkpoint(cardSelection: .init(title: title, ideaID: selectedIdeaID, constraints: constraints))
        if ideas.contains(where: { $0.id == idea.id }) { idea.id = UUID() }
        ideas.append(idea)
        selectedIdeaID = idea.id
        title = idea.title
        script.id = UUID()
        scripts.append(script)
        activeScriptID = script.id
        approvedScriptID = nil
        board.sourceScriptID = script.id
        constraints = job.input.constraints
        if pictureSource != nil && shotPictureSources == nil { shotPictureSources = [:] }
        installStoryboard(board, pictureSource: pictureSource)
        shotIndex = 0
        startedFilming = false
        touch()
        return true
    }

    private mutating func installStoryboard(_ value: MiraStoryboard, pictureSource: MiraShotPictureSource? = nil) {
        var board = value
        let old = storyboard
        var preserved: [UUID] = []
        var review: [UUID] = []
        var matched = Set<UUID>()
        let oldIDs = Set(old?.shots.map(\.id) ?? [])
        var replacements: [UUID: UUID] = [:]
        for index in board.shots.indices {
            let shot = board.shots[index]
            if let unchanged = old?.shots.first(where: {
                !matched.contains($0.id) && $0.sameContent(as: shot)
            }) {
                matched.insert(unchanged.id)
                board.shots[index].id = unchanged.id
                replacements[shot.id] = unchanged.id
                if filmed.contains(unchanged.id) { preserved.append(unchanged.id) }
                if needsReview.contains(unchanged.id) { review.append(unchanged.id) }
            } else if old != nil {
                if oldIDs.contains(shot.id) { board.shots[index].id = UUID() }
                replacements[shot.id] = board.shots[index].id
                if startedFilming || !filmed.isEmpty { review.append(board.shots[index].id) }
            }
        }
        for index in board.mappings.indices {
            board.mappings[index].shotIDs = board.mappings[index].shotIDs.map { replacements[$0] ?? $0 }
        }
        board.id = UUID()
        if var pictureSource {
            pictureSource.shotIDs = Dictionary(
                pictureSource.shotIDs.map { (replacements[$0.key] ?? $0.key, $0.value) },
                uniquingKeysWith: { first, _ in first })
            shotPictureSources?[board.id] = pictureSource
        }
        storyboards.append(board)
        activeStoryboardID = board.id
        filmed = preserved
        needsReview = review
        shotIndex = min(shotIndex, max(0, board.shots.count - 1))
    }
}
enum MiraError: Error, LocalizedError, Equatable {
    case invalid(String)
    case storage(String)
    case offline, newerVersion, busy, notFound, anotherAccount, unknownAccount
    var errorDescription: String? {
        switch self {
        case .busy:
            "Mira is busy or this request conflicts with an earlier job. Wait, then reconnect the saved request."
        case .notFound: "The Mira generation endpoint or job is unavailable. Your saved work is safe."
        case .invalid(let text), .storage(let text): text
        case .offline: "New generation needs a connection. Your saved work is still available."
        case .newerVersion: "This library was saved by a newer Mira version. It has not been changed."
        case .anotherAccount: "This belongs to another account"
        case .unknownAccount: "This saved request has no account. Your words are still saved."
        }
    }
}
