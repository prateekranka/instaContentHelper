import Foundation

enum MiraFixtures {
    static var mamta: MiraProfile {
        var profile = MiraProfile()
        profile.name = "Mamta"
        profile.themes = "Training after 60, healthy Indian eating, everyday mindset"
        profile.audience = "People building a sustainable routine"
        profile.language = .hinglish
        profile.avoid = "Big motivational claims and miracle health promises"
        return profile
    }
    static func output(for input: MiraGenerationInput) -> MiraOutput {
        switch input.operation {
        case .brandDoc:
            return MiraOutput(brandDoc: MiraBrandDocument(
                pillars: ["Training after 60", "Everyday food", "Small habits"],
                tone: "Warm and direct", audience: "People building a sustainable routine",
                dos: [input.brandInput?.instagramSummary == nil ? "Show simple steps" : "Build on your Instagram results"],
                donts: ["Avoid health promises"], goals: ["Share more training Reels"]))
        case .pickIdea:
            var fixture = input
            fixture.operation = .todayIdea
            fixture.brief = input.dealChecklist?.validationBrief
            let used = input.recentIdeas + (input.avoid ?? [])
            let angles = [
                ("A short", "A quick movement break"), ("A food", "My simple breakfast"),
                ("A personal", "A small pause in my day"),
            ]
            let unused = angles.first { !used.contains($0.1) }
            fixture.angle = unused?.0 ?? "A short"
            var result = output(for: fixture)
            if unused == nil {
                var count = used.count + 1
                while used.contains("Another movement break \(count)") { count += 1 }
                result.ideas?[0].title = "Another movement break \(count)"
            }
            if input.bestPostPatterns?.isEmpty == false {
                result.reason = "Your early-morning training Reels reach the most people."
            } else {
                result.reason = input.brandDoc == nil ? "You can film this on your own in the time you have."
                    : "This fits the themes you confirmed in My Brand."
            }
            return result
        case .todayIdea:
            let angle = input.angle ?? ""
            let title: String
            let hook: String
            let action: String
            let framing: String
            if angle.hasPrefix("A short") {
                title = "A quick movement break"
                hook = "Here's a movement I do between tasks."
                action = "Show the movement from start to finish."
                framing = "Full body"
            } else if angle.hasPrefix("A food") {
                title = "My simple breakfast"
                hook = "This is the breakfast I make when I'm short on time."
                action = "Put the ingredients into a bowl."
                framing = "Your hands and the bowl"
            } else {
                title = "A small pause in my day"
                hook = "This is how I give myself a moment to pause."
                action = "Sit at the table and take one quiet breath."
                framing = "Side view"
            }
            let script = MiraScript(
                hook: hook, spoken: "\(hook) I make time for one small thing and then get on with my day.",
                caption: "One small thing from my day.", durationSeconds: min(input.constraints.reelSeconds, 30),
                language: input.profile.language.rawValue)
            var storyboardInput = input
            storyboardInput.operation = .storyboard
            storyboardInput.script = script
            guard var board = output(for: storyboardInput).storyboard else { return MiraOutput() }
            board.shots[1].purpose = title
            board.shots[1].action = action
            board.shots[1].framing = framing
            board.shots[1].frameType = .forFraming(framing)
            let idea = MiraIdea(
                title: title, hook: hook, visual: action, fit: "You can film this on your own.",
                filmingMinutes: min(10, input.constraints.filmingMinutes), setup: input.constraints.location)
            return MiraOutput(ideas: [idea], script: script, storyboard: board)
        case .ideas:
            let minutes = min(input.constraints.filmingMinutes, 15)
            if !input.recentIdeas.isEmpty {
                let options = [
                    ("What I keep by the door", "Show the one thing you put where you will remember it."),
                    (
                        "A kitchen shortcut I actually use",
                        "Demonstrate one preparation step with ingredients already at home."
                    ),
                    (
                        "A quiet pause before the next task",
                        "Show a brief everyday pause without giving motivational advice."
                    ),
                ]
                return MiraOutput(
                    ideas: options.map { title, visual in
                        MiraIdea(
                            title: title, hook: "One small thing from my day.", visual: visual,
                            fit: "One familiar action and one fixed phone position.",
                            filmingMinutes: min(minutes, 10),
                            setup: "\(input.constraints.location); phone on a stable surface")
                    })
            }
            return MiraOutput(ideas: [
                MiraIdea(
                    title: "One breakfast I actually make",
                    hook: input.profile.language == .english
                        ? "My simple breakfast today." : "Aaj ka simple breakfast.",
                    visual: "Show ingredients, prepare your usual plate, then talk to camera.",
                    fit: "An everyday routine, filmed with your phone at home.", filmingMinutes: minutes,
                    setup: "\(input.constraints.location); phone on a stable shelf; your usual breakfast"),
                MiraIdea(
                    title: "My two-minute movement break", hook: "A small break between everyday tasks.",
                    visual: "Show one gentle movement you already practise, then explain when you do it.",
                    fit:
                        "One fixed phone position and a familiar movement. No exercise or health claims needed.",
                    filmingMinutes: min(minutes, 10),
                    setup: "\(input.constraints.location); clear floor space; stable phone placement"),
                MiraIdea(
                    title: "One thing I prepare the night before",
                    hook: "This saves me one decision in the morning.",
                    visual: "Lay out your usual water bottle, shoes or breakfast ingredients.",
                    fit: "A simple visual story with optional voiceover and no other person needed.",
                    filmingMinutes: min(minutes, 10),
                    setup: "\(input.constraints.location); tabletop; one object you already own"),
            ])
        case .script, .reviseScript:
            let short = input.request.localizedCaseInsensitiveContains("short")
            let hook: String
            var spoken: String
            let caption: String
            switch input.profile.language {
            case .english:
                hook = "Here is one small part of my day."
                spoken =
                    short
                    ? "I keep it simple, with things I already have. This is what works for my routine."
                    : "I keep this part of my routine simple. I use what I already have at home, and give myself a little time. Some days it looks different, and that is fine. This is how I am doing it today."
                caption = "An everyday part of my routine. What do you keep simple?"
            case .hindi:
                hook =
                    input.profile.writingSystem == .devanagari
                    ? "आज की मेरी छोटी सी दिनचर्या।" : "Aaj ki meri chhoti si dincharya."
                spoken =
                    input.profile.writingSystem == .devanagari
                    ? "मैं इसे आसान रखती हूँ। घर में जो है, उसी से शुरुआत करती हूँ। हर दिन एक जैसा नहीं होता। आज मेरे लिए इतना ठीक है।"
                    : "Main ise aasaan rakhti hoon. Ghar mein jo hai, usi se shuruaat karti hoon. Har din ek jaisa nahi hota. Aaj mere liye itna theek hai."
                caption =
                    input.profile.writingSystem == .devanagari
                    ? "मेरी रोज़ की एक छोटी सी बात।" : "Meri roz ki ek chhoti si baat."
            case .hinglish:
                hook =
                    input.profile.writingSystem == .devanagari
                    ? "आज कुछ simple रखते हैं।" : "Aaj kuch simple rakhte hain."
                spoken =
                    input.profile.writingSystem == .devanagari
                    ? "घर पर जो है, उसी से शुरू करती हूँ। कोई perfect routine नहीं है। आज मेरे पास थोड़ा time है, तो इतना कर लेती हूँ। बस, यही मेरा तरीका है।"
                    : "Ghar par jo hai, usi se shuru karti hoon. Koi perfect routine nahi hai. Aaj mere paas thoda time hai, toh itna kar leti hoon. Bas, yahi mera tareeka hai."
                caption =
                    input.profile.writingSystem == .devanagari
                    ? "आज का छोटा सा routine।" : "Aaj ka chhota sa routine."
            }
            if input.operation == .reviseScript, let original = input.script?.spoken, spoken == original {
                let parts = spoken.components(separatedBy: ". ")
                if parts.count > 1 { spoken = parts.dropLast().joined(separator: ". ") + "." }
            }
            return MiraOutput(
                script: MiraScript(
                    hook: hook, spoken: spoken, caption: caption,
                    durationSeconds: short ? 18 : min(30, input.constraints.reelSeconds),
                    language: input.profile.language.rawValue))
        case .storyboard, .reviseShot, .reviseStoryboard:
            guard let script = input.script else {
                return MiraOutput(conflicts: ["Choose and approve a script first."])
            }
            let seconds = script.durationSeconds
            let remaining = script.spoken.hasPrefix(script.hook)
                ? String(script.spoken.dropFirst(script.hook.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                : script.spoken
            var shots =
                (input.operation == .storyboard ? nil : input.storyboard?.shots) ?? [
                    MiraShot(
                        purpose: "Introduce the idea", editedSeconds: 5, recordingSeconds: 12,
                        location: input.constraints.location, props: "Phone and a stable shelf",
                        placement: "Stand the phone on a steady shelf at eye level.",
                        distance: "One arm’s length", framing: "Head and shoulders",
                        action: "Look at the lens and say the opening line. Pause before and after.",
                        words: script.hook, voiceover: false, onScreenText: "",
                        simplerAlternative: "Sit at a table with the phone supported by heavy books."),
                    MiraShot(
                        purpose: "Show your routine", editedSeconds: max(1, seconds - 10),
                        recordingSeconds: max(18, seconds), location: input.constraints.location,
                        props: "One familiar object from your routine",
                        placement: "Prop the phone up on a steady table.",
                        distance: "One arm’s length", framing: "Your hands and the object",
                        action:
                            "Film one simple action with your hands. Record the voiceover separately in a quiet place.",
                        words: remaining, voiceover: true, onScreenText: "My everyday routine",
                        simplerAlternative: "Keep the camera still and point to the object while seated."),
                    MiraShot(
                        purpose: "Close the thought", editedSeconds: 5, recordingSeconds: 10,
                        location: input.constraints.location, props: "Same setup as the opening",
                        placement: "Return to the same eye-level phone position.",
                        distance: "One arm’s length", framing: "Head and shoulders",
                        action: "Give a natural closing look, or hold the final scene for five seconds.",
                        words: "", voiceover: false, onScreenText: "",
                        simplerAlternative: "Use a still view of the finished setup."),
                ]
            let movesHome = input.request.localizedCaseInsensitiveContains("home")
            let revisedIndices: [Int]
            if input.operation == .reviseShot {
                guard let index = shots.firstIndex(where: { $0.id == input.targetShotID }) else {
                    return MiraOutput(conflicts: ["Choose the shot you want to change."])
                }
                shots[index].placement = "Prop the phone up against heavy books on a steady table."
                shots[index].action = "Stay seated. Film the same action in one fixed view."
                revisedIndices = [index]
            } else {
                revisedIndices = Array(shots.indices)
            }
            for index in revisedIndices {
                if movesHome { shots[index].location = "Home" }
                if shots[index].distance.isEmpty { shots[index].distance = "One arm’s length" }
                if shots[index].framing.isEmpty {
                    shots[index].framing = shots[index].voiceover ? "Your hands and the object" : "Head and shoulders"
                }
            }
            if input.operation == .reviseStoryboard {
                for index in shots.indices {
                    if shots[index].voiceover {
                        shots[index].words = remaining
                    } else if index == 0 {
                        shots[index].words = script.hook
                    }
                }
                let total = shots.reduce(0) { $0 + $1.editedSeconds }
                if let longest = shots.indices.max(by: { shots[$0].editedSeconds < shots[$1].editedSeconds }) {
                    shots[longest].editedSeconds = max(1, shots[longest].editedSeconds + seconds - total)
                    shots[longest].recordingSeconds = max(
                        shots[longest].recordingSeconds, shots[longest].editedSeconds)
                }
            }
            if input.operation == .storyboard {
                for index in shots.indices { shots[index].frameType = .forFraming(shots[index].framing) }
            }
            let board = MiraStoryboard(
                sourceScriptID: script.id, requirementsRevision: input.brief?.revision ?? 0, shots: shots,
                mappings: [])
            return MiraOutput(
                storyboard: board,
                conflicts: input.brief?.requirements.isEmpty == false
                    ? [
                        "The demo cannot verify a brand mapping. Review the brief manually or use live generation."
                    ] : [])
        case .requirements:
            let original = input.brief?.original ?? ""
            var brief = MiraBrief()
            brief.original = original
            for line in original.split(separator: "\n").map(String.init) where line.contains(":") {
                let parts = line.split(separator: ":", maxSplits: 1).map(String.init)
                brief.requirements.append(
                    MiraRequirement(
                        kind: parts[0], value: parts[1].trimmingCharacters(in: .whitespaces), excerpt: line))
            }
            brief.unresolved = [
                "Demo extraction only reads labelled lines. Confirm every requirement against the original; missing codes and claims remain unresolved."
            ]
            return MiraOutput(brief: brief)
        }
    }
}

final class MiraFixtureRefusals: @unchecked Sendable {
    private let lock = NSLock()
    private var refused: [UUID: Int] = [:]
    func refuse(_ id: UUID, times: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let count = refused[id, default: 0]
        refused[id] = count + 1
        return count < times
    }
}

struct MiraFixtureGenerationService: MiraGenerationService {
    static let retryPhaseRequest = "Demo server retry"
    static let busyRequest = "Demo busy server"
    static let unknownStopRequest = "Demo stop unknown"
    static let permissionRequest = "Demo permission withdrawn while waiting"
    private static let refusals = MiraFixtureRefusals()
    var failTodayCard = false
    var slowTodayCards = false
    var slowShotUpdate = false
    var rejectFirstShotUpdate = false
    var isFixtureSession = false
    var creatorID: UUID?
    func start(_ job: MiraJob) async throws -> MiraJobResponse {
        try Task.checkCancellation()
        var result = job
        let request = job.input.request
        if job.input.operation == .todayIdea, request == Self.permissionRequest, isFixtureSession {
            if job.input.angle?.hasPrefix("A personal") != true { return MiraJobResponse(job: job) }
            if Self.refusals.refuse(job.id, times: 1) { throw MiraError.busy }
            throw AIConsentRequired()
        }
        if request == Self.retryPhaseRequest, job.input.operation == .todayIdea {
            return MiraJobResponse(job: job, phase: "waiting_to_retry")
        }
        if job.input.operation == .todayIdea, [Self.busyRequest, Self.unknownStopRequest].contains(request) {
            let last = job.input.angle?.hasPrefix("A personal") == true
            if last && (request == Self.unknownStopRequest || Self.refusals.refuse(job.id, times: 2)) {
                throw MiraError.busy
            }
            if request == Self.busyRequest && !last { return MiraJobResponse(job: result) }
        }
        if slowTodayCards, job.input.operation == .todayIdea { return MiraJobResponse(job: result) }
        if slowShotUpdate, job.input.operation == .reviseStoryboard { return MiraJobResponse(job: result) }
        if failTodayCard, job.input.operation == .todayIdea, job.input.angle?.hasPrefix("A food") == true {
            result.state = .failed
            return MiraJobResponse(job: result)
        }
        result.output = MiraFixtures.output(for: job.input)
        if job.input.operation == .reviseStoryboard, isFixtureSession {
            if rejectFirstShotUpdate, let scriptID = job.input.script?.id, Self.refusals.refuse(scriptID, times: 1) {
                result.output = MiraOutput(conflicts: ["The brief changed while this shot update was running."])
            } else if request == "Replace the first shot words with sugar." {
                result.output?.storyboard?.shots[0].words = "Add the sugar."
            }
        }
        result.state = .succeeded
        try MiraValidation.validate(result.output!, for: job.input.operation, input: job.input)
        return MiraJobResponse(job: result)
    }
    func status(_ job: MiraJob) async throws -> MiraJobResponse {
        if job.input.request == Self.unknownStopRequest, job.input.angle?.hasPrefix("A personal") == true {
            throw MiraError.notFound
        }
        if slowShotUpdate, job.input.operation == .reviseStoryboard {
            try await Task.sleep(for: .seconds(18))
            return try await MiraFixtureGenerationService(
                rejectFirstShotUpdate: rejectFirstShotUpdate, isFixtureSession: isFixtureSession,
                creatorID: creatorID).start(job)
        }
        if [Self.busyRequest, Self.permissionRequest].contains(job.input.request), job.input.operation == .todayIdea {
            try await Task.sleep(for: .seconds(job.input.angle?.hasPrefix("A short") == true ? 12 : 24))
            var result = job
            result.output = MiraFixtures.output(for: job.input)
            result.state = .succeeded
            return MiraJobResponse(job: result)
        }
        if slowTodayCards, job.input.operation == .todayIdea {
            let angle = job.input.angle ?? ""
            let wait = angle.hasPrefix("A short") ? 2 : angle.hasPrefix("A food") ? 8 : 14
            try await Task.sleep(for: .seconds(wait))
            return try await MiraFixtureGenerationService(
                isFixtureSession: isFixtureSession, creatorID: creatorID).start(job)
        }
        return try await start(job)
    }
    func cancel(_ job: MiraJob) async throws -> MiraJobResponse {
        if job.input.request == Self.unknownStopRequest { throw MiraError.notFound }
        var result = job
        result.state = .cancelled
        return MiraJobResponse(job: result)
    }
}

#if DEBUG
extension MiraDocument {
    static var tf2ProfileFixture: Self {
        var document = Self()
        document.profile = MiraProfile(
            name: "Mamta Sharma", themes: "Strength and fitness", audience: "Women who train",
            language: .hinglish, writingSystem: .devanagari, tone: "Friendly and calm", avoid: "No quick fixes",
            samples: "One small step at a time", solo: false)
        return document
    }

    static func tf1Fixture(_ seed: String) -> Self {
        var document = Self()
        document.deals = MiraDeliveryFixture.sampleDocument(singleShot: true).deals
        document.projects = (1...5).map { index in
            let title = "Sample Reel \(index)"
            let idea = MiraIdea(title: title, hook: "Start here", visual: "Set the scene",
                                fit: "", filmingMinutes: 10, setup: "")
            var project = MiraProject()
            project.id = UUID(uuidString: "0F1F1000-0000-4000-8000-00000000000\(index)") ?? project.id
            project.title = title
            project.ideas = [idea]
            project.selectedIdeaID = idea.id
            project.updatedAt = Date(timeIntervalSince1970: TimeInterval(100 - index))
            project.isDemo = true
            return project
        }
        if seed == "legacy-request" {
            let input = MiraGenerationInput(
                operation: .todayIdea, profile: document.profile, constraints: MiraConstraints(),
                request: MiraFixtureGenerationService.unknownStopRequest, recentIdeas: [], angle: "A personal story")
            document.projects[0].todayCards = [MiraTodayCard(job: MiraJob(inputRevision: 0, input: input))]
        }
        if seed == "legacy-deals", let last = document.projects.last {
            document.navigation = MiraNavigation(tab: .deals, projects: [.project(last.id)])
            document.position = MiraPosition(projectID: last.id)
        }
        document.projects.reverse()
        return document
    }
}
#endif
