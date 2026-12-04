import Foundation
import Observation

struct AIConsentRequired: LocalizedError {
    var errorDescription: String? {
        "Allow AI to write ideas first\nYou can also allow this later in Profile → Review AI data permission"
    }
}

protocol MiraGenerationService: Sendable {
    var creatorID: UUID? { get }
    func start(_ job: MiraJob) async throws -> MiraJobResponse
    func status(_ job: MiraJob) async throws -> MiraJobResponse
    func cancel(_ job: MiraJob) async throws -> MiraJobResponse
    func pictureStatus(_ jobID: UUID) async throws -> MiraJobResponse?
}

extension MiraGenerationService {
    var creatorID: UUID? { nil }
    func pictureStatus(_ jobID: UUID) async throws -> MiraJobResponse? { nil }
}

@MainActor @Observable
final class MiraStore {
    var document = MiraDocument()
    private(set) var location = MiraLocationState(document: MiraDocument())
    private(set) var library = MiraLibraryState.unopened
    private(set) var brandInterview = MiraBrandInterview.idle
    private(set) var brandDocumentState = MiraBrandDocumentState.empty
    private(set) var pickState = MiraPickState.idle
    private(set) var dailyNoteState = MiraDailyNoteState.idle
    private(set) var homeInsightsState = MiraHomeInsightsState.unopened
    private var brandTask: Task<Void, Never>?
    private var pickTask: Task<Void, Never>?
    private var dailyNoteTask: Task<Void, Never>?
    private let repository: any MiraProjectRepository
    private var saveTask: Task<Void, Never>?
    private var clipImports: Set<UUID> = []
    private var reelJoins: [UUID: MiraReelJoinState] = [:]
    private var deliveryRequests: Set<UUID> = []
    private var dealBriefTask: Task<Void, Never>?
    private var wordsStates: [UUID: MiraWordsState] = [:]
    private var requestStates: [UUID: MiraAIRequest] = [:]
    private var generationTasks: [UUID: Task<Void, Never>] = [:]
    private var pictureTasks: [UUID: Task<Void, Never>] = [:]
    private var editingDrafts: [UUID: UUID] = [:]
    private struct WaitingStart {
        var projectID: UUID
        var cardID: UUID?
        var service: any MiraGenerationService
    }
    private var waitingStarts: [UUID: WaitingStart] = [:]
    private var waitingTimer: Task<Void, Never>?
    private let removeMedia: @Sendable ([String], [UUID]) -> Void
    init(
        repository: any MiraProjectRepository,
        removeMedia: @escaping @Sendable ([String], [UUID]) -> Void = { _, _ in }
    ) {
        self.repository = repository
        self.removeMedia = removeMedia
    }
    @discardableResult
    private func transitionLibrary(_ event: MiraLibraryEvent) -> Bool {
        guard let next = library.handle(event) else { return false }
        library = next
        return true
    }

    func load(fixture: MiraDocument? = nil) async {
        guard transitionLibrary(.open) else { return }
        do {
            document = try await repository.load()
            #if DEBUG
            if document == MiraDocument(), let fixture {
                try await repository.save(fixture)
                document = try await repository.load()
            }
            #endif
            sendBrandDocument(.read(document.brandDoc))
            location = MiraLocationState(document: document)
            transitionLibrary(.opened)
            if let draft = document.dealBriefDraft, !MiraDealBriefInput.hasText(draft.text) {
                document.dealBriefDraft = nil
                save()
            }
        } catch MiraError.newerVersion {
            transitionLibrary(.openFailed(.newerVersion))
        } catch let failure as MiraLibraryOpenFailure {
            transitionLibrary(.openFailed(failure))
        } catch {
            transitionLibrary(.openFailed(.unavailable(error.localizedDescription)))
        }
    }

    func reportError(_ message: String) { transitionLibrary(.reportError(message)) }
    func dismissError() { transitionLibrary(.dismissError) }

    func project(_ id: UUID) -> MiraProject? { document.projects.first { $0.id == id } }
    func requestState(_ job: MiraJob?) -> MiraAIRequest {
        guard let job else { return .idle }
        return requestStates[job.id] ?? MiraAIRequest(saved: job)
    }

    func cardState(_ card: MiraTodayCard, in project: MiraProject) -> MiraTodayCardState {
        MiraTodayCardState.needsUpdate(nil).handle(
            .workChanged(card, requestState(card.job), briefRevision: project.effectiveBriefRevision)
        ) ?? .needsUpdate(card.output)
    }

    @discardableResult
    private func transitionRequest(_ job: MiraJob, _ event: MiraAIRequestEvent) -> MiraAIRequest? {
        transitionRequest(job.id, from: requestState(job), event)
    }

    @discardableResult
    private func transitionRequest(_ jobID: UUID, from state: MiraAIRequest, _ event: MiraAIRequestEvent) -> MiraAIRequest? {
        guard let next = state.handle(event) else { return nil }
        requestStates[jobID] = next
        return next
    }

    func update(
        _ id: UUID, immediate: Bool = true, screen: MiraProjectScreen? = nil,
        _ change: (inout MiraProject) -> Void
    ) {
        guard case .loaded = library, let index = document.projects.firstIndex(where: { $0.id == id }) else { return }
        let oldJob = document.projects[index].job?.id
        change(&document.projects[index])
        if let oldJob, oldJob != document.projects[index].job?.id { requestStates[oldJob] = nil }
        if let screen {
            location = location.handle(.remember(id, screen, makeCurrent: false))
        }
        save(immediate: immediate)
    }

    @discardableResult
    func editBrief(_ id: UUID, _ event: MiraBriefEvent, immediate: Bool = false) -> Bool {
        guard let next = project(id)?.briefState.handle(event) else { return false }
        update(id, immediate: immediate) {
            $0.brief = next.record
            $0.touch()
        }
        return true
    }

    func navigate(_ event: MiraLocationEvent, persist: Bool = true) {
        switch event {
        case .selectTab(let tab) where tab == location.tab: return
        case .setPath(let tab, let path) where path == location.presentedPath(tab): return
        default: break
        }
        location = location.handle(event)
        if let current = location.current, let project = project(current.projectID) {
            let screen = current.screen(in: project, remembering: location.rememberedScreen(project.id))
            location = location.handle(.remember(project.id, screen, makeCurrent: true))
        }
        if persist { save() }
        if case .words(let id) = location.current { advanceWordsIfVisible(id) }
    }

    func open(_ id: UUID, tab: MiraMainTab) {
        guard let project = project(id) else { return }
        let previous = location.rememberedScreen(id, in: tab)
        if project.canFilm && (project.delivery != nil || (previous == .shooting && project.stage == .complete)) {
            navigate(.open(tab, [.project(id), .done(id)]))
            return
        }
        let path = tab == .home
            ? project.todayResumePath(remembering: previous)
            : project.resumePath(remembering: previous)
        navigate(.open(tab, path))
    }

    var homeFeed: MiraHomeFeed {
        MiraHomeFeed.empty.handle(.workChanged(document.projects, deals: deals))
    }

    func continueReel(_ id: UUID) {
        guard let project = project(id), homeFeed.contains(id) else { return }
        let editor: [MiraRoute] = [.project(id)]
        if project.canFilm && project.deliveryNextAction(deal: deliveryDeal(for: project)) != nil {
            navigate(.open(.home, editor + [.done(id)]))
            return
        }
        let hasCards = project.todayCards?.isEmpty == false
        let path: [MiraRoute]
        var screen: MiraProjectScreen?
        switch project.stage {
        case .choosing:
            path = hasCards ? [.todayCards(id)] : editor
        case .writing:
            path = editor
        case .planning(let hasShots):
            screen = hasShots ? .shots : .script
            path = editor
        case .approving:
            path = (hasCards ? [.todayCards(id)] : editor) + [.words(id)]
        case .ready:
            screen = .shots
            path = editor
        case .filming:
            path = editor + [.shooting(id)]
        case .complete:
            path = editor + [.done(id)]
        }
        navigate(.open(.home, path, remembering: screen))
    }

    func taskStep(_ location: MiraLocation, in project: MiraProject, tab: MiraMainTab? = nil) -> MiraTaskStep {
        MiraTaskStep.idea.handle(
            .opened(location, editorSection: editorScreen(project, tab: tab), progress: project.stage,
                approved: project.isApproved, hasExport: project.currentReelExport != nil))
    }

    func editorScreen(_ project: MiraProject, tab: MiraMainTab? = nil) -> MiraProjectScreen {
        project.editorScreen(remembering: location.rememberedScreen(project.id, in: tab))
    }

    func visit(_ id: UUID, screen: MiraProjectScreen, tab: MiraMainTab? = nil) {
        location = location.handle(.remember(id, screen, makeCurrent: true, tab: tab))
        save()
    }

    private func encodeLocation() {
        document.navigation = MiraNavigation(
            tab: location.savedTab, today: location.path(.home), projects: location.path(.myBrand))
        for index in document.projects.indices {
            let screen = location.rememberedScreen(document.projects[index].id, in: .myBrand)
            if document.projects[index].lastScreen != screen {
                document.projects[index].lastScreen = screen
            }
        }
        if let id = location.lastProject, let project = project(id) {
            let savedTab: MiraMainTab = location.savedTab == .today ? .home : .myBrand
            document.position = MiraPosition(
                projectID: id, screen: location.rememberedScreen(id, in: savedTab)?.rawValue ?? "project",
                shotIndex: project.shotIndex)
        } else {
            document.position = MiraPosition()
        }
    }

    func moveShot(_ id: UUID, to index: Int) {
        guard let project = project(id), project.canFilm, let board = project.storyboard else { return }
        update(id) {
            $0.shotIndex = min(max(0, index), max(0, board.shots.count - 1))
        }
    }
    func startFilming(_ id: UUID, tab: MiraMainTab) {
        guard let project = project(id), project.canFilm else { return }
        update(id) { $0.startedFilming = true }
        visit(id, screen: .shooting, tab: tab)
    }
    func toggleFilmed(_ id: UUID, shotID: UUID) {
        guard let project = project(id), project.canFilm,
            project.storyboard?.shots.contains(where: { $0.id == shotID }) == true
        else { return }
        update(id) {
            if $0.filmed.contains(shotID) {
                $0.filmed.removeAll { $0 == shotID }
            } else {
                $0.filmed.append(shotID)
                $0.needsReview.removeAll { $0 == shotID }
            }
            $0.updatedAt = Date()
        }
    }
    func approveScript(_ id: UUID) {
        guard let project = project(id), project.script != nil, !project.isApproved else { return }
        update(id) {
            $0.checkpoint()
            $0.approvedScriptID = $0.activeScriptID
            $0.touch()
        }
    }
    func wordsState(_ project: MiraProject) -> MiraWordsState {
        (wordsStates[project.id] ?? .reviewing).presentation(for: project, request: requestState(project.job))
    }

    func sendWords(
        _ id: UUID, _ event: MiraWordsEvent, service: (Bool) throws -> any MiraGenerationService
    ) {
        guard let project = project(id), project.script != nil else { return }
        let current = wordsStates[id] ?? .reviewing
        if case .appeared = event {
            if let (next, _) = current.handle(event) { wordsStates[id] = next }
            if case .needsReconnect = requestState(project.job) {
                sendWords(id, .reconnect, service: service)
            }
            advanceWordsIfVisible(id)
            return
        }
        guard let (next, effect) = wordsState(project).handle(event) else { return }
        wordsStates[id] = next
        do {
            switch effect {
            case .approve:
                guard !project.isApproved else { return }
                approveScript(id)
                if project.storyboard == nil || project.shotsNeedUpdate {
                    sendWords(id, .retry, service: service)
                } else {
                    sendWords(id, .reviewPlan, service: service)
                }
            case .generate(let operation, let text, let target, let language):
                if let jobID = generate(id, operation: operation, request: text, target: target, language: language,
                                        service: try service(true)),
                    let (settled, _) = next.handle(.requestStarted(operation == .reviseStoryboard ? jobID : nil)) {
                    wordsStates[id] = settled
                }
            case .openPlan:
                guard project.canFilm else { wordsStates[id] = current; return }
                navigate(.showPlan(id))
            case .applyWords:
                applyProposal(id, keepWordsScreen: true)
            case .clearProposal:
                update(id) { $0.job = nil }
            case .reconnect:
                reconnect(id, service: try service(false))
            case .stop:
                let generation = try service(false)
                Task { await cancel(id, service: generation) }
            case .applyShots, nil: break
            }
        } catch { reportError(error.localizedDescription) }
    }

    private func advanceWordsIfVisible(_ id: UUID) {
        guard location.current == .words(id), let project = project(id),
            let (next, effect) = wordsState(project).handle(.received),
            case .applyShots(let job) = effect
        else { return }
        wordsStates[id] = next
        applyProposal(id, keepWordsScreen: true, matching: job.id)
        if let updated = self.project(id), updated.job == nil, updated.canFilm,
            let (opening, _) = next.handle(.shotsApplied) {
            wordsStates[id] = opening
            navigate(.showPlan(id))
        } else if let (failed, _) = next.handle(.shotsRejected) {
            wordsStates[id] = failed
        }
    }
    func rename(_ id: UUID, to title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        update(id) {
            $0.title = title
            $0.updatedAt = Date()
        }
    }
    @discardableResult
    func setArchived(_ ids: [UUID], to archived: Bool) -> [UUID] {
        let selected = Set(ids)
        let indices = document.projects.indices.filter {
            selected.contains(document.projects[$0].id) && document.projects[$0].archived != archived
        }
        guard !indices.isEmpty else { return [] }
        for index in indices { document.projects[index].archived = archived }
        save()
        return indices.map { document.projects[$0].id }
    }
    func chooseIdea(_ id: UUID, ideaID: UUID) {
        guard let idea = project(id)?.ideas.first(where: { $0.id == ideaID }) else { return }
        update(id, screen: .script) { $0.select(idea) }
    }
    func chooseAnotherIdea(_ id: UUID) {
        update(id, screen: .ideas) {
            $0.selectedIdeaID = nil
            $0.touch()
        }
    }
    func writeScriptManually(_ id: UUID) {
        guard let project = project(id), project.idea != nil, project.script == nil else { return }
        let language = project.isDemo ? MiraFixtures.mamta.language : document.profile.language
        update(id, screen: .script) {
            let script = MiraScript(
                hook: $0.idea?.hook ?? "", spoken: "", caption: "",
                durationSeconds: $0.constraints.reelSeconds, language: language.rawValue)
            $0.scripts.append(script)
            $0.activeScriptID = script.id
            $0.touch()
        }
    }
    func restoreScript(_ id: UUID, revisionID: UUID) {
        guard project(id)?.scripts.contains(where: { $0.id == revisionID }) == true else { return }
        update(id, screen: .script) {
            $0.checkpoint()
            $0.activeScriptID = revisionID
            $0.approvedScriptID = nil
            $0.touch()
        }
    }
    func save(immediate: Bool = true) {
        guard case .loaded = library else { return }
        encodeLocation()
        document.sequence += 1
        let snapshot = document
        saveTask?.cancel()
        saveTask = Task {
            if !immediate { do { try await Task.sleep(for: .milliseconds(450)) } catch { return } }
            do {
                try await repository.save(snapshot)
                if document.sequence == snapshot.sequence { transitionLibrary(.saved) }
            } catch {
                if document.sequence == snapshot.sequence {
                    transitionLibrary(.saveFailed("Changes are in memory but could not be saved. \(error.localizedDescription)"))
                }
            }
        }
    }
    @discardableResult func flush() async -> Bool {
        guard case .loaded = library else { return false }
        saveTask?.cancel()
        encodeLocation()
        document.sequence += 1
        let snapshot = document
        do {
            try await repository.save(snapshot)
            if document.sequence == snapshot.sequence { transitionLibrary(.saved) }
            return true
        } catch {
            if document.sequence == snapshot.sequence { transitionLibrary(.saveFailed(error.localizedDescription)) }
            return false
        }
    }
    func newProject(briefText: String = "", id: UUID = UUID()) -> UUID {
        var project = MiraProject(id: id)
        if let brief = project.briefState.handle(.textChanged(briefText)), !briefText.isEmpty {
            project.brief = brief.record
        }
        document.projects.insert(project, at: 0)
        location = location.handle(.remember(project.id, nil, makeCurrent: true))
        save()
        return project.id
    }
    func addDemo() -> UUID {
        var project = MiraProject()
        project.isDemo = true
        project.title = "Mamta — demo Reel"
        project.request = "Aaj 15 minutes hain. Ghar pe kuch simple shoot karna hai."
        project.constraints.filmingMinutes = 15
        document.projects.insert(project, at: 0)
        location = location.handle(.remember(project.id, nil, makeCurrent: true))
        save()
        return project.id
    }
    func delete(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        let deletedProjects = document.projects.filter { ids.contains($0.id) }
        guard !deletedProjects.isEmpty else { return }
        let remainingProjects = document.projects.filter { !ids.contains($0.id) }
        for project in deletedProjects {
            for job in [project.job].compactMap({ $0 }) + (project.todayCards ?? []).map(\.job) {
                generationTasks[job.id]?.cancel()
                requestStates[job.id] = nil
                waitingStarts[job.id] = nil
            }
            for jobID in Set(([project.job].compactMap { $0?.id }) + (project.todayCards ?? []).map(\.job.id) + (project.shotPictureSources?.values.map(\.jobID) ?? [])) {
                generationTasks[jobID] = nil
                pictureTasks[jobID]?.cancel()
                pictureTasks[jobID] = nil
            }
            reelJoins[project.id] = nil
            editingDrafts[project.id] = nil
            wordsStates[project.id] = nil
            navigate(.remove(project.id), persist: false)
        }
        let retainedMedia = Set(remainingProjects.flatMap(Self.ownedMediaFilenames(in:)))
        let orphanedMedia = Set(deletedProjects.flatMap(Self.ownedMediaFilenames(in:))).subtracting(retainedMedia)
        document.projects.removeAll { ids.contains($0.id) }
        save()
        removeMedia(Array(orphanedMedia), deletedProjects.map(\.id))
    }

    private static func ownedMediaFilenames(in project: MiraProject) -> [String] {
        guard let delivery = project.delivery else { return [] }
        let clips = delivery.clips.filter { $0.photoTrim == nil }.map(\.filename)
        let exports = delivery.plans.values.compactMap { $0.export?.filename }
        let voiceovers = delivery.plans.values.compactMap { $0.voiceover?.filename }
        return clips + exports + voiceovers
    }
    func setConstraint<T>(_ path: WritableKeyPath<MiraConstraints, T>, to value: T, in id: UUID) {
        guard let project = project(id) else { return }
        if !project.isDemo {
            var defaults = document.defaultConstraints ?? MiraConstraints()
            defaults[keyPath: path] = value
            document.defaultConstraints = defaults
        }
        update(id) {
            $0.constraints[keyPath: path] = value
            $0.touch()
        }
    }
    func remember(_ preference: String) {
        document.profile.tone = preference
        save()
    }
    func editScript<T: Equatable>(_ id: UUID, field: WritableKeyPath<MiraScript, T>, value: T) {
        guard var project = project(id), var script = project.script, script[keyPath: field] != value
        else {
            return
        }
        if editingDrafts[id] != script.id || project.approvedScriptID == script.id
            || project.storyboard?.sourceScriptID == script.id
        {
            project.checkpoint()
            script.id = UUID()
            project.scripts.append(script)
            project.activeScriptID = script.id
            editingDrafts[id] = script.id
        }
        script[keyPath: field] = value
        if let index = project.scripts.firstIndex(where: { $0.id == script.id }) {
            project.scripts[index] = script
        }
        project.approvedScriptID = nil
        project.touch()
        update(id, immediate: false) { $0 = project }
    }
    @discardableResult
    func generate(
        _ id: UUID, operation: MiraOperation, request: String = "", target: UUID? = nil,
        language: MiraLanguage? = nil, service: any MiraGenerationService
    ) -> UUID? {
        guard let project = project(id) else { return nil }
        if requestState(project.job).pending {
            reportError("A saved request is already running. Reconnect or cancel it first.")
            return nil
        }
        var profile = project.isDemo ? MiraFixtures.mamta : document.profile
        if operation != .ideas && operation != .script,
            let currentLanguage = project.script.flatMap({ MiraLanguage(rawValue: $0.language) })
        {
            profile.language = currentLanguage
        }
        if let language { profile.language = language }
        if [.storyboard, .reviseShot, .reviseStoryboard].contains(operation), project.script == nil {
            reportError("Choose a script first.")
            return nil
        }
        if operation == .script && project.idea == nil {
            reportError("Choose an idea before generating a script.")
            return nil
        }
        if operation == .requirements
            && project.brief.original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            reportError("Paste the original brand requirements first.")
            return nil
        }
        if operation == .reviseShot && project.storyboardIsStale {
            reportError("Update the full shot list to your current script before changing one shot.")
            return nil
        }
        let input = MiraGenerationInput(
            operation: operation, profile: profile, constraints: project.constraints,
            request: request.isEmpty ? project.request : request,
            recentIdeas: Array(project.ideas.suffix(30).map(\.title)), idea: project.idea,
            script: project.script, storyboard: project.storyboard,
            brief: operation == .requirements ? project.brief : project.briefState.confirmedRecord,
            targetShotID: target)
        let job = MiraJob(inputRevision: project.inputRevision, input: input, creatorID: service.creatorID)
        update(id) { $0.job = job }
        run(id, job: job, service: service)
        return job.id
    }
    func reconnect(_ id: UUID, service: any MiraGenerationService) {
        guard let job = project(id)?.job, job.state == .working else { return }
        run(id, job: job, service: service)
    }
    func startToday(
        request: String, demo: Bool = false, projectID: UUID? = nil, service: any MiraGenerationService
    ) -> UUID {
        let profile = demo ? MiraFixtures.mamta : document.profile
        var project = projectID.flatMap { self.project($0) } ?? MiraProject()
        project.isDemo = demo
        project.title = demo ? "Today’s demo Reel" : "Today’s Reel"
        project.request = request
        project.constraints = document.defaultConstraints ?? MiraConstraints()
        project.constraints.populate(from: request)
        let recent = document.projects.filter { $0.isDemo == demo }.flatMap { project in
            project.ideas.map(\.title) + (project.todayCards ?? []).compactMap { $0.output?.ideas?.first?.title }
        }
        let themes = profile.themes.components(separatedBy: CharacterSet(charactersIn: ",;\n/"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let formats = ["A short exercise or skill to demonstrate", "A food idea or simple daily habit", "A personal story or mindset tip"]
        project.todayCards = formats.enumerated().map { index, format in
            let angle = index < themes.count ? "\(format). Theme: \(themes[index])" : format
            let input = MiraGenerationInput(
                operation: .todayIdea, profile: profile, constraints: project.constraints, request: request,
                recentIdeas: Array(recent.prefix(30)), angle: angle)
            return MiraTodayCard(job: MiraJob(
                inputRevision: project.inputRevision, input: input, creatorID: service.creatorID))
        }
        if let index = document.projects.firstIndex(where: { $0.id == project.id }) {
            document.projects[index] = project
        } else {
            document.projects.insert(project, at: 0)
        }
        location = location.handle(.remember(project.id, .todayCards, makeCurrent: true))
        save()
        reconnectCards(project.id, service: service)
        return project.id
    }

    func reconnectCards(_ id: UUID, service: any MiraGenerationService) {
        guard let project = project(id) else { return }
        for card in project.todayCards ?? [] {
            if card.job.state == .working {
                run(id, job: card.job, cardID: card.id, service: service)
            }
            if let board = card.output?.storyboard {
                watchPictures(in: project, boardID: board.id, service: service)
            }
        }
    }

    func watchPictures(in project: MiraProject, boardID: UUID, service: any MiraGenerationService) {
        guard let jobID = project.shotPictureSources?[boardID]?.jobID,
            pictureRequest(jobID).pictures.isEmpty || picturesNeedStatus(jobID)
        else { return }
        pollPictures(jobID, service: service)
    }

    func picture(in project: MiraProject, boardID: UUID, shotID: UUID) -> MiraShotPictureState? {
        guard let source = project.shotPictureSources?[boardID], let originalID = source.shotIDs[shotID] else {
            return nil
        }
        return pictureRequest(source.jobID).pictures[originalID]
    }

    func refreshPicture(
        in project: MiraProject, boardID: UUID, shotID: UUID, url: URL, service: any MiraGenerationService
    ) {
        guard let source = project.shotPictureSources?[boardID], let originalID = source.shotIDs[shotID],
            transitionRequest(source.jobID, from: pictureRequest(source.jobID), .pictureLoadFailed(originalID, url, at: Date())) != nil
        else { return }
        if picturesNeedStatus(source.jobID) { pollPictures(source.jobID, service: service) }
    }

    private func pictureRequest(_ jobID: UUID) -> MiraAIRequest {
        requestStates[jobID] ?? .done(pictures: [:])
    }

    private func picturesNeedStatus(_ jobID: UUID) -> Bool {
        pictureRequest(jobID).pictures.values.contains {
            switch $0 {
            case .pending, .refreshing: true
            case .ready, .failed: false
            }
        }
    }

    private func pollPictures(_ jobID: UUID, service: any MiraGenerationService) {
        guard pictureTasks[jobID] == nil else { return }
        pictureTasks[jobID] = Task {
            defer { pictureTasks[jobID] = nil }
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(300))
            var misses = 0
            repeat {
                do {
                    guard let response = try await service.pictureStatus(jobID) else { return }
                    if response.job.id == jobID, response.job.state == .succeeded, let pictures = response.pictures,
                        transitionRequest(jobID, from: pictureRequest(jobID), .picturesReceived(pictures)) != nil
                    {
                        misses = 0
                        if !picturesNeedStatus(jobID) { return }
                    } else {
                        misses += 1
                    }
                } catch {
                    misses += 1
                }
                guard misses < 3 else { return }
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            } while clock.now < deadline
        }
    }

    func retryCard(
        _ id: UUID, cardID: UUID, request: String? = nil, language: MiraLanguage? = nil,
        service: any MiraGenerationService
    ) {
        guard let project = project(id), let cards = project.todayCards,
            let index = cards.firstIndex(where: { $0.id == cardID }),
            cardState(cards[index], in: project).handle(.retry) != nil
        else { return }
        let card = cards[index]
        if let creatorID = service.creatorID, card.job.creatorID != creatorID {
            reportError((card.job.creatorID == nil ? MiraError.unknownAccount : MiraError.anotherAccount).localizedDescription)
            return
        }
        requestStates[card.job.id] = nil
        var input = card.job.input
        if let request {
            input.request = request
            input.idea = card.output?.ideas?.first
            input.constraints.populate(from: request)
        }
        if let language { input.profile.language = language }
        input.brief = project.briefState.confirmedRecord
        var recentIdeas = cards.filter { $0.id != cardID }.compactMap { $0.output?.ideas?.first?.title }
        recentIdeas.append(contentsOf: input.recentIdeas)
        input.recentIdeas = Array(recentIdeas.prefix(30))
        let job = MiraJob(inputRevision: project.inputRevision, input: input, creatorID: service.creatorID)
        update(id) {
            $0.todayCards?[index].previousOutput = card.output
            $0.todayCards?[index].job = job
        }
        run(id, job: job, cardID: cardID, service: service)
    }

    func makeTodayCard(_ id: UUID, cardID: UUID) -> Bool {
        guard var project = project(id) else { return false }
        guard let card = project.todayCards?.first(where: { $0.id == cardID }),
            cardState(card, in: project).handle(.make) != nil, project.makeTodayCard(cardID)
        else {
            reportError("This card needs an update before you can film it.")
            return false
        }
        update(id, screen: .words) { $0 = project }
        return true
    }

    private func run(_ id: UUID, job: MiraJob, cardID: UUID? = nil, service: any MiraGenerationService) {
        guard generationTasks[job.id] == nil, transitionRequest(job, .send) != nil else { return }
        generationTasks[job.id] = Task {
            defer { generationTasks[job.id] = nil }
            guard await flush(), !Task.isCancelled else {
                guard !Task.isCancelled else { return }
                if waitingStarts[job.id] != nil {
                    wait(id, job: job, cardID: cardID, service: service)
                } else {
                    transitionRequest(job, .saveFailed)
                }
                return
            }
            await perform(id, job: job, cardID: cardID, service: service)
        }
    }

    private func currentJob(_ id: UUID, cardID: UUID?, matching jobID: UUID) -> MiraJob? {
        guard let project = project(id) else { return nil }
        let job = cardID.flatMap { id in project.todayCards?.first { $0.id == id }?.job }
            ?? (cardID == nil ? project.job : nil)
        return job?.id == jobID && job?.state == .working ? job : nil
    }

    private func validateReply(_ reply: MiraJob, for job: MiraJob) throws {
        guard reply.id == job.id, reply.inputRevision == job.inputRevision, reply.input == job.input else {
            throw MiraError.invalid("Could not match this reply.")
        }
    }

    private func perform(_ id: UUID, job: MiraJob, cardID: UUID?, service: any MiraGenerationService) async {
        do {
            if let owner = job.creatorID, service.creatorID != owner { throw MiraError.anotherAccount }
            var response: MiraJobResponse
            do {
                if service.creatorID != nil, job.creatorID == nil {
                    do { response = try await service.status(job) }
                    catch MiraError.notFound { throw MiraError.unknownAccount }
                } else {
                    response = try await service.start(job)
                }
            } catch MiraError.busy {
                guard !Task.isCancelled, currentJob(id, cardID: cardID, matching: job.id) != nil else { return }
                wait(id, job: job, cardID: cardID, service: service)
                return
            }
            try Task.checkCancellation()
            try validateReply(response.job, for: job)
            guard currentJob(id, cardID: cardID, matching: job.id) != nil,
                transitionRequest(job, .accepted(response)) != nil
            else { return }
            waitingStarts[job.id] = nil
            for _ in 0..<45 {
                try Task.checkCancellation()
                guard currentJob(id, cardID: cardID, matching: job.id) != nil else { return }
                if response.job.state != .working { break }
                try await Task.sleep(for: .seconds(3))
                response = try await service.status(job)
                try Task.checkCancellation()
                try validateReply(response.job, for: job)
                guard currentJob(id, cardID: cardID, matching: job.id) != nil,
                    transitionRequest(job, .progress(response)) != nil else { return }
            }
            try Task.checkCancellation()
            var result = response.job
            result.creatorID = job.creatorID ?? service.creatorID
            guard let project = project(id), currentJob(id, cardID: cardID, matching: job.id) != nil else { return }
            if let cardID {
                receiveCard(id, cardID: cardID, pending: job, result: result)
                if let project = self.project(id),
                    let board = project.todayCards?.first(where: { $0.id == cardID && $0.job.id == job.id })?.job.output?.storyboard {
                    watchPictures(in: project, boardID: board.id, service: service)
                }
            } else {
                if result.state == .working {
                    result.error = "Still working. Reconnect this saved request later; it will keep the same job ID."
                }
                var reconciled = project
                _ = try reconciled.receive(result)
                transitionRequest(job, .received(result))
                update(id) { $0 = reconciled }
                if result.state == .succeeded, result.output?.conflicts.isEmpty == true,
                    project.inputRevision == job.inputRevision
                {
                    let initial =
                        job.input.operation == .ideas || (job.input.operation == .script && project.script == nil)
                        || (job.input.operation == .storyboard && project.storyboard == nil)
                    if initial { applyProposal(id) }
                }
                advanceWordsIfVisible(id)
            }
            if result.state != .working { sendWaiting() }
        } catch is AIConsentRequired {
            guard !Task.isCancelled, currentJob(id, cardID: cardID, matching: job.id) != nil else { return }
            waitingStarts[job.id] = nil
            transitionRequest(job, .startBlocked)
            stopped(id, cardID: cardID, job: job, message: "AI permission is off. Your words are saved.")
        } catch {
            guard !Task.isCancelled, currentJob(id, cardID: cardID, matching: job.id) != nil else { return }
            waitingStarts[job.id] = nil
            let accountError = (error as? MiraError).map { $0 == .anotherAccount || $0 == .unknownAccount } == true
            let message = cardID == nil || accountError
                ? error.localizedDescription : "Could not check this idea. Reconnect to keep your place."
            needsReconnect(id, cardID: cardID, job: job, message: message)
            if cardID == nil { reportError(message) }
        }
    }

    private func needsReconnect(_ id: UUID, cardID: UUID?, job: MiraJob, message: String) {
        transitionRequest(job, .reconnect(message))
        update(id) { project in
            if let cardID, let index = project.todayCards?.firstIndex(where: { $0.id == cardID && $0.job.id == job.id }) {
                project.todayCards?[index].job.error = message
            } else if cardID == nil, project.job?.id == job.id {
                project.job?.error = message
            }
        }
    }

    private func wait(_ id: UUID, job: MiraJob, cardID: UUID?, service: any MiraGenerationService) {
        switch transitionRequest(job, .refused) {
        case .waitingToStart:
            waitingStarts[job.id] = WaitingStart(projectID: id, cardID: cardID, service: service)
            scheduleWaiting()
        case .needsReconnect(let reason):
            waitingStarts[job.id] = nil
            if let reason { needsReconnect(id, cardID: cardID, job: job, message: reason) }
        default: break
        }
    }

    private func scheduleWaiting() {
        guard waitingTimer == nil else { return }
        waitingTimer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
            self?.waitingTimer = nil
            self?.sendWaiting()
        }
    }

    private func sendWaiting() {
        for (jobID, waiting) in waitingStarts {
            guard let job = currentJob(waiting.projectID, cardID: waiting.cardID, matching: jobID) else {
                waitingStarts[jobID] = nil
                continue
            }
            run(waiting.projectID, job: job, cardID: waiting.cardID, service: waiting.service)
        }
    }

    private func stopped(_ id: UUID, cardID: UUID?, job: MiraJob, message: String? = nil) {
        var result = job
        result.state = .cancelled
        result.error = message
        finishStop(id, cardID: cardID, pending: job, result: result)
    }

    private func finishStop(_ id: UUID, cardID: UUID?, pending: MiraJob, result: MiraJob) {
        guard currentJob(id, cardID: cardID, matching: pending.id) != nil else { return }
        if let cardID {
            receiveCard(id, cardID: cardID, pending: pending, result: result)
        } else {
            transitionRequest(pending, .received(result))
            update(id) { $0.job = result }
            advanceWordsIfVisible(id)
        }
        sendWaiting()
    }

    private func receiveCard(_ id: UUID, cardID: UUID, pending: MiraJob, result: MiraJob) {
        guard currentJob(id, cardID: cardID, matching: pending.id) != nil,
            let cards = project(id)?.todayCards, let index = cards.firstIndex(where: { $0.id == cardID })
        else { return }
        guard result.id == pending.id, result.inputRevision == pending.inputRevision, result.input == pending.input else {
            needsReconnect(id, cardID: cardID, job: pending,
                           message: "Could not match this reply. Reconnect to check this idea.")
            return
        }
        var result = result
        if result.state == .succeeded {
            do {
                guard let output = result.output, let idea = output.ideas?.first else {
                    throw MiraError.invalid("The idea was missing.")
                }
                try MiraValidation.validate(output, for: .todayIdea, input: pending.input)
                let title = idea.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !cards.contains(where: { card in
                    card.id != cardID && card.output?.ideas?.first?.title
                        .trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == title
                }) else { throw MiraError.invalid("This idea matches another card.") }
            } catch {
                result.state = .failed
                result.output = nil
            }
        }
        if result.state == .working { result.error = "Still working. Reconnect to check this idea again." }
        transitionRequest(pending, .received(result))
        update(id) {
            $0.todayCards?[index].job = result
            if result.state == .succeeded, let board = result.output?.storyboard {
                let shotIDs = Dictionary(uniqueKeysWithValues: board.shots.map { ($0.id, $0.id) })
                var sources = $0.shotPictureSources ?? [:]
                sources[board.id] = MiraShotPictureSource(jobID: result.id, shotIDs: shotIDs)
                $0.shotPictureSources = sources
                $0.todayCards?[index].previousOutput = nil
            }
        }
    }

    func cancelCard(_ id: UUID, cardID: UUID, service: any MiraGenerationService) async {
        guard let card = project(id)?.todayCards?.first(where: { $0.id == cardID }) else { return }
        await stop(id, cardID: cardID, job: card.job, service: service)
    }

    private func stop(_ id: UUID, cardID: UUID?, job: MiraJob, service: any MiraGenerationService) async {
        guard transitionRequest(job, .stop) != nil else { return }
        waitingStarts[job.id] = nil
        generationTasks[job.id]?.cancel()
        await generationTasks[job.id]?.value
        guard currentJob(id, cardID: cardID, matching: job.id) != nil else { return }
        do {
            if let owner = job.creatorID, owner != service.creatorID { throw MiraError.anotherAccount }
            var result: MiraJob
            if job.creatorID == nil, service.creatorID != nil {
                result = try await service.status(job).job
                try validateReply(result, for: job)
                if result.state == .working { result = try await service.cancel(job).job }
            } else {
                result = try await service.cancel(job).job
            }
            try validateReply(result, for: job)
            result.creatorID = job.creatorID ?? service.creatorID
            finishStop(id, cardID: cardID, pending: job, result: result)
        } catch MiraError.notFound where job.creatorID == nil && service.creatorID != nil {
            needsReconnect(id, cardID: cardID, job: job, message: MiraError.unknownAccount.localizedDescription)
        } catch MiraError.notFound {
            stopped(id, cardID: cardID, job: job)
        } catch MiraError.anotherAccount {
            needsReconnect(id, cardID: cardID, job: job, message: MiraError.anotherAccount.localizedDescription)
        } catch {
            guard currentJob(id, cardID: cardID, matching: job.id) != nil else { return }
            let message = cardID == nil
                ? "Cancellation is not confirmed. Reconnect to reconcile the saved request."
                : "Could not confirm the stop. Reconnect to check this idea."
            needsReconnect(id, cardID: cardID, job: job, message: message)
            if cardID == nil { reportError(error.localizedDescription) }
        }
    }

    func applyProposal(_ id: UUID, keepWordsScreen: Bool = false, matching jobID: UUID? = nil) {
        guard let project = project(id), let job = project.job, let output = job.output else { return }
        if let jobID {
            guard job.id == jobID, let script = project.script, let board = output.storyboard,
                MiraValidation.matchesDialogue(board, script: script)
            else {
                reportError("Mira needs to update the shots.")
                return
            }
        }
        guard project.inputRevision == job.inputRevision else {
            reportError("Your work changed while Mira was generating. The proposal is preserved. Generate a new proposal from your current work.")
            return
        }
        do {
            var copy = project
            try copy.apply(output, operation: job.input.operation)
            copy.job = nil
            let screen: MiraProjectScreen?
            if keepWordsScreen { screen = .words }
            else if output.storyboard != nil { screen = .shots }
            else { screen = output.script != nil ? .script : nil }
            update(id, screen: screen) { $0 = copy }
        } catch { reportError(error.localizedDescription) }
    }
    func cancel(_ id: UUID, service: any MiraGenerationService) async {
        guard let job = project(id)?.job else { return }
        await stop(id, cardID: nil, job: job, service: service)
    }
}

extension MiraStore {
    @discardableResult
    func sendBrandInterview(_ event: MiraBrandInterviewEvent) -> Bool {
        guard let next = brandInterview.handle(event) else { return false }
        brandInterview = next
        return true
    }

    @discardableResult
    func sendBrandDocument(_ event: MiraBrandDocumentEvent) -> Bool {
        guard let next = brandDocumentState.handle(event) else { return false }
        brandDocumentState = next
        if case .confirm = event, case .confirmed(let value) = next {
            document.brandDoc = value
            pickTask?.cancel()
            sendPick(.reset)
            save()
        }
        return true
    }

    @discardableResult
    private func sendPick(_ event: MiraPickEvent) -> Bool {
        guard let next = pickState.handle(event) else { return false }
        pickState = next
        return true
    }

    func saveInstagramResultsPermission(_ allowed: Bool, creatorID: UUID) {
        document.instagramResultsPermission = .init(creatorID: creatorID, allowed: allowed)
        save()
    }

    func resetE2Session() {
        brandTask?.cancel()
        pickTask?.cancel()
        dealBriefTask?.cancel()
        dealBriefTask = nil
        for task in pictureTasks.values { task.cancel() }
        pictureTasks.removeAll()
        sendBrandInterview(.reset)
        sendBrandDocument(.read(document.brandDoc))
        sendPick(.reset)
    }

    func generateBrandDocument(instagram: MiraInstagramSummary?, service: any MiraGenerationService) {
        let answers: MiraInterviewAnswers
        let previous: MiraJob?
        switch brandInterview {
        case .answering(let value):
            answers = value
            previous = nil
        case .failed(let value, let job, _):
            answers = value
            previous = job
        default:
            return
        }
        let input = MiraGenerationInput.interview(profile: document.profile, answers: answers, instagram: instagram)
        let job = e2Job(input, previous: previous, service: service)
        guard sendBrandInterview(.generate(job)) else { return }
        brandTask = Task {
            do {
                let result = try await completeE2Job(job, service: service).job
                guard let draft = result.output?.brandDoc, sendBrandInterview(.received(result.id)) else { return }
                sendBrandDocument(.draft(draft))
            } catch {
                guard !Task.isCancelled else { return }
                let failure = e2Failure(error, job: job)
                sendBrandInterview(.failed(failure.job, failure.message))
            }
        }
    }

    func startPick(
        request: String, demo: Bool, patterns: [String]?, postPattern: String? = nil,
        service: any MiraGenerationService
    ) {
        let previous: MiraJob?
        let skipped: [String]
        let prompt: String
        switch pickState {
        case .idle:
            previous = nil
            prompt = request
            skipped = []
        case .ready(let context, let last, _):
            previous = nil
            if request.isEmpty {
                prompt = last.input.request
                skipped = (last.output?.ideas ?? []).map(\.title) + context.skippedTitles
            } else {
                prompt = request
                skipped = []
            }
        case .failed(let context, let last, _, _):
            previous = request.isEmpty ? last : nil
            prompt = request.isEmpty ? last.input.request : request
            skipped = request.isEmpty ? context.skippedTitles : []
        case .working:
            return
        }

        let checklist = activeDealChecklist
        let context = MiraPickContext(dealID: checklist == nil ? nil : activeDeal?.id, isDemo: demo,
                                      skippedTitles: Array(skipped.prefix(30)), postPattern: postPattern)
        var constraints = document.defaultConstraints ?? MiraConstraints()
        constraints.populate(from: prompt)
        let recent = document.projects.filter { $0.isDemo == demo }.flatMap { project in
            project.ideas.map(\.title) + (project.todayCards ?? []).compactMap { $0.output?.ideas?.first?.title }
        }
        let avoid = context.skippedTitles.map(MiraBrandDocument.trimmed).filter {
            !$0.isEmpty && $0.utf16.count <= 240
        }
        let excluded = context.skippedTitles.filter { $0.utf16.count > 240 } + recent
        let input = MiraGenerationInput(
            operation: .pickIdea, profile: demo ? MiraFixtures.mamta : document.profile, constraints: constraints,
            request: String(decoding: prompt.utf16.prefix(12000), as: UTF16.self),
            recentIdeas: Array(excluded.filter { $0.utf16.count <= 12000 }.prefix(30)), brandDoc: document.brandDoc,
            bestPostPatterns: patterns, dealChecklist: checklist, avoid: avoid)
        let job = e2Job(input, previous: previous, service: service)
        guard sendPick(.start(context, job)) else { return }
        pickTask = Task {
            do {
                let result = try await completeE2Job(job, service: service) { response in
                    self.sendPick(.progress(job.id, response.step))
                }
                if sendPick(.received(result)) {
                    pollPickPictures(job.id, service: service)
                }
            } catch {
                guard !Task.isCancelled else { return }
                let failure = e2Failure(error, job: job)
                sendPick(.failed(failure.job, failure.message))
            }
        }
    }

    private func pollPickPictures(_ jobID: UUID, service: any MiraGenerationService) {
        guard pictureTasks[jobID] == nil else { return }
        pictureTasks[jobID] = Task {
            defer { pictureTasks[jobID] = nil }
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(300))
            var misses = 0
            repeat {
                do {
                    guard let response = try await service.pictureStatus(jobID) else { return }
                    if response.job.id == jobID, response.job.state == .succeeded, let pictures = response.pictures {
                        misses = 0
                        _ = sendPick(.pictures(jobID, pictures))
                        _ = transitionRequest(jobID, from: pictureRequest(jobID), .picturesReceived(pictures))
                        let stillPending = pictures.contains { $0.status == .pending }
                        if !stillPending { return }
                    } else {
                        misses += 1
                    }
                } catch {
                    misses += 1
                }
                guard misses < 3 else { return }
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            } while clock.now < deadline
        }
    }

    func makePick() {
        guard case .ready(let context, let job, let pictures) = pickState, let board = job.output?.storyboard else { return }
        var reel = MiraProject()
        if let checklist = job.input.dealChecklist {
            guard let deal = activeDeal, deal.id == context.dealID, checklist == activeDealChecklist else {
                sendPick(.reset)
                reportError("The active deal changed. Ask Mira for a new idea.")
                return
            }
            reel.dealID = deal.id
            reel.brief = checklist.validationBrief
            reel.brief.original = deal.source
            reel.brief.unresolved = deal.terms.unresolved
        }
        reel.request = job.input.request
        reel.isDemo = context.isDemo
        let source = MiraShotPictureSource(jobID: job.id, shotIDs: Dictionary(
            uniqueKeysWithValues: board.shots.map { ($0.id, $0.id) }))
        guard reel.installIdea(from: job, pictureSource: source), sendPick(.make) else { return }
        if !pictures.isEmpty { transitionRequest(job, .picturesReceived(pictures)) }
        if let index = document.projects.firstIndex(where: { $0.id == reel.id }) {
            document.projects[index] = reel
        } else {
            document.projects.insert(reel, at: 0)
        }
        navigate(.open(.home, [.project(reel.id), .words(reel.id)]))
    }

    private func e2Job(
        _ input: MiraGenerationInput, previous: MiraJob?, service: any MiraGenerationService
    ) -> MiraJob {
        if let previous, previous.state == .working, previous.input == input, previous.creatorID == service.creatorID {
            return previous
        }
        return MiraJob(inputRevision: 0, input: input, creatorID: service.creatorID)
    }

    private func completeE2Job(
        _ job: MiraJob, service: any MiraGenerationService, onProgress: (MiraJobResponse) -> Void = { _ in }
    ) async throws -> MiraJobResponse {
        var response = try await service.start(job)
        for _ in 0..<45 {
            try Task.checkCancellation()
            try validateReply(response.job, for: job)
            if response.job.state != .working {
                guard response.job.state == .succeeded else {
                    throw E2TerminalError("Mira couldn’t finish this request. Try again.")
                }
                guard let output = response.job.output else {
                    throw E2TerminalError("Mira returned an incomplete result. Try again.")
                }
                do { try MiraValidation.validate(output, for: job.input.operation, input: job.input) }
                catch { throw E2TerminalError(error.localizedDescription) }
                return response
            }
            onProgress(response)
            try await Task.sleep(for: .seconds(3))
            response = try await service.status(job)
        }
        throw MiraError.invalid("Mira is still working. Try again to check the same request.")
    }

    private struct E2TerminalError: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }

    private func e2Failure(_ error: any Error, job: MiraJob) -> (job: MiraJob, message: String) {
        guard let terminal = error as? E2TerminalError else { return (job, error.localizedDescription) }
        var failed = job
        failed.state = .failed
        return (failed, terminal.message)
    }
}

extension MiraStore {
    var dailyNoteWork: MiraDailyNoteWork {
        let reels: [MiraContinueReel]
        let deals: [MiraDeal]
        switch homeFeed {
        case .empty: (reels, deals) = ([], [])
        case .deals(let open): (reels, deals) = ([], open)
        case .continuing(let unfinished, let open): (reels, deals) = (unfinished, open)
        }
        return MiraDailyNoteWork(
            reels: reels.map { .init(id: $0.id, title: $0.title, fallback: "Untitled Reel") },
            deals: deals.map { .init(id: $0.id, title: $0.terms.brand, fallback: "Untitled deal") })
    }

    func sendHomeInsights(_ event: MiraHomeInsightsEvent) {
        guard let next = homeInsightsState.handle(event) else { return }
        homeInsightsState = next
    }

    @discardableResult
    private func sendDailyNote(_ event: MiraDailyNoteEvent) -> Bool {
        guard let next = dailyNoteState.handle(event) else { return false }
        dailyNoteState = next
        return true
    }

    func resetHomeInsights() {
        dailyNoteTask?.cancel()
        sendDailyNote(.reset)
        sendHomeInsights(.reset)
    }

    func startDailyNote(scope: MiraDailyNoteScope, snapshots: [MiraInsightSnapshot],
                        service: any MiraDailyNoteService, canSend: @escaping @MainActor () -> Bool) {
        let requestID = UUID()
        guard sendDailyNote(.start(scope, requestID)) else { return }
        dailyNoteTask?.cancel()
        let work = dailyNoteWork
        let input = MiraDailyNoteInput(language: document.profile.language, writingSystem: document.profile.writingSystem,
                                       snapshots: snapshots, openReels: Array(work.reels.prefix(20)),
                                       openDeals: Array(work.deals.prefix(20)))
        dailyNoteTask = Task {
            do {
                guard canSend(), scope.day == MiraDailyNoteScope.utcDay else {
                    sendDailyNote(.failed(requestID))
                    return
                }
                var reply = try await service.dailyNote(id: requestID, input: input)
                let admittedID = reply.id
                let admittedInput = reply.input
                let admittedRevision = reply.inputRevision
                guard admittedID != requestID || (admittedRevision == 0 && admittedInput == input) else {
                    sendDailyNote(.failed(requestID))
                    return
                }
                for _ in 0..<30 {
                    try Task.checkCancellation()
                    guard scope.day == MiraDailyNoteScope.utcDay, reply.id == admittedID, reply.input == admittedInput,
                        reply.inputRevision == admittedRevision, admittedRevision >= 0,
                        reply.input.operation == "dailyNote" else { break }
                    if reply.state != .working {
                        if let note = reply.note {
                            sendDailyNote(.received(requestID, note, usesInstagram: !reply.input.snapshots.isEmpty))
                            return
                        }
                        break
                    }
                    try await Task.sleep(for: .seconds(3))
                    reply = try await service.dailyNote(id: admittedID, input: nil)
                }
            } catch {
                guard !Task.isCancelled else { return }
            }
            sendDailyNote(.failed(requestID))
        }
    }
}

protocol MiraDealBriefService: Sendable {
    var creatorID: UUID? { get }
    func readDealBrief(_ job: MiraDealBriefJob, start: Bool) async throws -> MiraDealBriefReply
}

extension MiraStore {
    var deals: [MiraDeal] { document.deals ?? [] }

    private var activeDeal: MiraDeal? {
        deals.first { $0.tracker.paidAt == nil }
    }

    var activeDealChecklist: MiraDealChecklist? { activeDeal?.checklist }

    var dealBriefState: MiraDealBriefState {
        MiraDealBriefState(record: document.dealBriefDraft, running: dealBriefTask != nil)
    }

    var proposedDeal: MiraDealCardState? {
        guard case .reviewing(let draft) = dealBriefState, let terms = draft.terms else { return nil }
        return .reviewing(draft, terms)
    }

    @discardableResult
    func beginDealBrief(id: UUID = UUID(), text: String) -> Bool {
        guard transitionDealBrief(.begin(id, text)) else { return false }
        save(immediate: false)
        return true
    }

    func editDealBrief(_ text: String) {
        if dealBriefState.record == nil {
            beginDealBrief(text: text)
        } else if transitionDealBrief(.edit(text)) {
            save(immediate: document.dealBriefDraft == nil)
        }
    }

    @discardableResult
    private func transitionDealBrief(_ event: MiraDealBriefEvent) -> Bool {
        guard case .loaded = library, let next = dealBriefState.handle(event) else { return false }
        document.dealBriefDraft = next.record
        return true
    }

    func readDealBrief(using service: any MiraDealBriefService) {
        guard dealBriefTask == nil, let draft = dealBriefState.record else { return }
        let job: MiraDealBriefJob
        let resume: Bool
        if let pending = draft.job {
            guard service.creatorID == pending.creatorID else {
                reportError(MiraError.anotherAccount.localizedDescription)
                return
            }
            job = pending
            resume = true
        } else {
            job = MiraDealBriefJob(id: UUID(),
                input: MiraDealBriefInput(text: draft.text, profile: document.profile), creatorID: service.creatorID)
            resume = false
        }
        guard transitionDealBrief(resume ? .resume : .read(job)) else { return }
        dealBriefTask = Task {
            defer { dealBriefTask = nil }
            guard await flush() else {
                transitionDealBrief(.interrupted("Could not save this brief. Reconnect to try again."))
                return
            }
            do {
                var reply: MiraDealBriefReply
                if resume {
                    do { reply = try await service.readDealBrief(job, start: false) }
                    catch MiraError.notFound { reply = try await service.readDealBrief(job, start: true) }
                } else {
                    reply = try await service.readDealBrief(job, start: true)
                }
                for _ in 0..<45 {
                    guard reply.matches(job) else { throw MiraError.invalid("Could not match this brief to the request.") }
                    if reply.state != .working { break }
                    try await Task.sleep(for: .seconds(3))
                    reply = try await service.readDealBrief(job, start: false)
                }
                if !transitionDealBrief(.received(reply)) {
                    transitionDealBrief(.interrupted("Mira could not finish checking this request. Reconnect to check again."))
                }
            } catch {
                transitionDealBrief(.interrupted(error.localizedDescription))
            }
            save()
        }
    }

    func saveBriefAsReel() -> UUID? {
        guard let draft = dealBriefState.record, project(draft.id) == nil,
            transitionDealBrief(.saveAsReel) else { return nil }
        return newProject(briefText: draft.text.trimmingCharacters(in: .whitespacesAndNewlines), id: draft.id)
    }

    func confirmDeal() -> UUID? {
        guard let proposedDeal,
            case .saved(let deal) = proposedDeal.handle(.confirm(at: Date())),
            !deals.contains(where: { $0.id == deal.id }),
            transitionDealBrief(.confirmed)
        else { return nil }
        document.deals = [deal] + deals
        save()
        return deal.id
    }

    func trackDeal(_ id: UUID, _ event: MiraDealTrackerEvent) {
        guard case .loaded = library, let index = deals.firstIndex(where: { $0.id == id }),
            case .saved(let deal) = MiraDealCardState.saved(deals[index]).handle(.track(event))
        else { return }
        document.deals?[index] = deal
        save()
    }
}

protocol MiraDeliveryService: Sendable {
    var creatorID: UUID? { get }
    func briefCheck(_ job: MiraDeliveryJob<MiraBriefCheckInput>, start: Bool) async throws
        -> MiraDeliveryReply<MiraBriefCheckInput, MiraBriefCheckOutput>
    func brandNote(_ job: MiraDeliveryJob<MiraBrandNoteInput>, start: Bool) async throws
        -> MiraDeliveryReply<MiraBrandNoteInput, MiraBrandNoteOutput>
}

extension MiraStore {
    func deliveryDeal(for project: MiraProject) -> MiraDeal? {
        project.deliveryDeal(in: deals)
    }

    func linkDeliveryDeal(_ deal: UUID, to id: UUID) {
        guard !deliveryRequests.contains(id), let project = project(id),
            project.delivery?.sharedAt == nil, project.delivery?.post == nil,
            deals.contains(where: { $0.id == deal && $0.tracker.postedAt == nil }) else { return }
        update(id) { $0.dealID = deal }
    }

    func isUpdatingDelivery(_ id: UUID) -> Bool { deliveryRequests.contains(id) }

    func isImportingClips(_ id: UUID) -> Bool { clipImports.contains(id) }

    func importClips(
        _ id: UUID, _ boardID: UUID, forShot shotID: UUID? = nil,
        using loadClips: @escaping @MainActor () async throws -> [MiraClip]
    ) {
        guard let project = project(id), project.canFilm, project.storyboard?.id == boardID,
            project.delivery?.post == nil, !deliveryRequests.contains(id),
            !isRenderingReel(id), clipImports.insert(id).inserted else { return }
        Task {
            defer { clipImports.remove(id) }
            do {
                let clips = try await loadClips()
                guard !clips.isEmpty, let project = self.project(id), project.delivery?.post == nil,
                    project.canFilm, let board = project.storyboard, board.id == boardID else { return }
                let state = MiraClipMatchState(record: project.deliveryRecord, board: board)
                if let shotID {
                    try assignPickedClip(clips, to: shotID, project: project, board: board)
                } else if let next = state.handle(.importClips(board, clips)) {
                    storeDelivery(next.record, for: id)
                }
            } catch {
                reportError(error.localizedDescription)
            }
        }
    }

    private func assignPickedClip(_ clips: [MiraClip], to shotID: UUID, project: MiraProject, board: MiraStoryboard) throws {
        guard let shot = board.shots.first(where: { $0.id == shotID }),
            let clip = clips.first, clip.usableSeconds + 0.05 >= Double(shot.editedSeconds) else {
            throw MiraError.invalid("That video is too short. Pick a longer one.")
        }
        var record = project.deliveryRecord
        if !record.clips.contains(where: { $0.id == clip.id }) { record.clips.append(clip) }
        guard let next = MiraClipMatchState(record: record, board: board)
            .handle(.assign(shot: shotID, clip: clip.id, board: board)) else { return }
        storeDelivery(next.record, for: project.id)
    }

    func usedPhotoSources(outside projectID: UUID) -> Set<String> {
        Set(document.projects.filter { $0.id != projectID }.flatMap { project in
            let record = project.deliveryRecord
            let assigned = Set(record.plans.values.flatMap { $0.assignments.values })
            return record.clips.filter { assigned.contains($0.id) }.compactMap(\.sourceID)
        })
    }

    func saveFoundClips(
        _ matches: [UUID: MiraClipFinderMatch], in id: UUID, boardID: UUID, replacing: Bool = false,
        searchedUntil: Date? = nil
    ) -> Set<UUID>? {
        guard !isRenderingReel(id), !isImportingClips(id), !isUpdatingDelivery(id),
            let project = project(id), project.delivery?.post == nil,
            project.canFilm, let board = project.storyboard, board.id == boardID else { return nil }
        let usedElsewhere = usedPhotoSources(outside: id)
        var record = project.deliveryRecord
        var plan = record.plans[boardID] ?? MiraClipPlan()
        var finder = plan.finder ?? MiraClipFinderPlan()
        if let searchedUntil { finder.searchedUntil = max(finder.searchedUntil ?? searchedUntil, searchedUntil) }
        var saved: Set<UUID> = []
        for shot in board.shots {
            guard let match = matches[shot.id], replacing || plan.assignments[shot.id] == nil,
                !usedElsewhere.contains(match.candidate.sourceID) else { continue }
            let candidate = match.candidate
            let trim = MiraClipTrim(start: match.start, duration: match.duration)
            let sourceClips = record.clips.filter { $0.sourceID == candidate.sourceID }
            let sourceIDs = Set(sourceClips.map(\.id))
            let overlappingOther = plan.assignments.first { shotKey, clipID in
                guard shotKey != shot.id, sourceIDs.contains(clipID) else { return false }
                guard let existingTrim = sourceClips.first(where: { $0.id == clipID })?.photoTrim else { return true }
                return existingTrim.overlaps(trim)
            }?.key
            if let other = overlappingOther {
                guard replacing else { continue }
                plan.assignments[other] = nil
                finder.weakShots.remove(other)
            }
            let clip = sourceClips.first { $0.photoTrim == trim }
                ?? MiraClip(id: UUID(), fileExtension: "mov", sourceID: candidate.sourceID, name: candidate.name,
                    seconds: candidate.duration, createdAt: candidate.createdAt, bytes: 0, photoTrim: trim)
            if !sourceIDs.contains(clip.id) { record.clips.append(clip) }
            plan.assignments[shot.id] = clip.id
            if match.weak && !replacing {
                finder.weakShots.insert(shot.id)
            } else {
                finder.weakShots.remove(shot.id)
            }
            saved.insert(shot.id)
        }
        plan.finder = finder
        record.plans[boardID] = plan
        storeDelivery(record, for: id)
        return saved
    }

    func confirmFoundClip(_ shotID: UUID, in id: UUID, boardID: UUID) {
        guard let project = project(id), project.canFilm, project.storyboard?.id == boardID else { return }
        var record = project.deliveryRecord
        guard record.plans[boardID]?.finder?.weakShots.remove(shotID) != nil else { return }
        storeDelivery(record, for: id)
    }

    func saveVoiceover(_ voiceover: MiraVoiceoverClip?, in id: UUID, boardID: UUID) {
        guard !isRenderingReel(id), !deliveryRequests.contains(id),
            let project = project(id), project.delivery?.post == nil,
            project.canFilm, project.storyboard?.id == boardID else { return }
        var record = project.deliveryRecord
        var plan = record.plans[boardID] ?? MiraClipPlan()
        let previousVoiceover = plan.voiceover
        plan.voiceover = voiceover
        record.plans[boardID] = plan
        storeDelivery(record, for: id)
        if let previousVoiceover, previousVoiceover.id != voiceover?.id {
            removeMedia([previousVoiceover.filename], [])
        }
    }

    func joinFoundClips(
        _ id: UUID, boardID: UUID, using render: @escaping @MainActor (MiraRenderRecipe) async throws -> MiraReelExport
    ) {
        guard !isRenderingReel(id), !isImportingClips(id), !isUpdatingDelivery(id),
            let project = project(id), project.canFilm, project.storyboard?.id == boardID,
            project.delivery?.post == nil, project.delivery?.plans[boardID]?.finder != nil else { return }
        var record = project.deliveryRecord
        record.plans[boardID]?.finder?.allowsMissingClips = true
        storeDelivery(record, for: id)
        joinReel(id, using: render)
    }

    func assignClip(_ clip: UUID, to shot: UUID, in id: UUID) {
        guard !isRenderingReel(id), !isImportingClips(id), !deliveryRequests.contains(id),
            let project = project(id), project.delivery?.post == nil,
            project.canFilm, let board = project.storyboard,
            let next = MiraClipMatchState(record: project.deliveryRecord, board: board)
                .handle(.assign(shot: shot, clip: clip, board: board)) else { return }
        storeDelivery(next.record, for: id)
    }

    func keepCameraClip(_ clip: MiraClip, projectID id: UUID, boardID: UUID, shot: MiraShot,
                        replacing expectedClipID: UUID?) -> Bool {
        let shotID = shot.id
        guard !isRenderingReel(id), !isImportingClips(id), !deliveryRequests.contains(id),
            let project = project(id), project.delivery?.post == nil, project.canFilm,
            let board = project.storyboard, board.id == boardID,
            project.delivery?.pendingCameraPhoto == nil,
            project.delivery?.plans[boardID]?.assignments[shotID] == expectedClipID,
            clip.seconds + 0.05 >= Double(shot.editedSeconds),
            let index = board.shots.firstIndex(of: shot)
        else { return false }
        var record = project.deliveryRecord
        record.clips.append(clip)
        record.pendingCameraPhoto = .init(clipID: clip.id, boardID: boardID, shotID: shotID)
        guard let match = MiraClipMatchState(record: record, board: board)
            .handle(.assign(shot: shotID, clip: clip.id, board: board))
        else { return false }
        update(id) { project in
            project.delivery = match.record
            if !project.filmed.contains(shotID) { project.filmed.append(shotID) }
            project.needsReview.removeAll { $0 == shotID }
            let next = board.shots.indices.dropFirst(index + 1).first {
                let id = board.shots[$0].id
                return !project.filmed.contains(id) || project.needsReview.contains(id)
            } ?? board.shots.indices.prefix(index).first {
                let id = board.shots[$0].id
                return !project.filmed.contains(id) || project.needsReview.contains(id)
            }
            project.shotIndex = next ?? index
            project.updatedAt = Date()
        }
        return true
    }

    func finishCameraPhoto(projectID id: UUID, clipID: UUID) async -> Bool {
        guard let project = project(id) else { return false }
        if let pending = project.delivery?.pendingCameraPhoto {
            guard pending.clipID == clipID else { return false }
            update(id) { $0.delivery?.pendingCameraPhoto = nil }
        }
        return await flush()
    }

    func reelJoinState(for project: MiraProject) -> MiraReelJoinState {
        if case .rendering = reelJoins[project.id] { return reelJoins[project.id] ?? .needsClips }
        if let export = project.currentReelExport { return .finished(export) }
        guard let recipe = project.deliveryRecipe() else { return .needsClips }
        if case .failed(let prior, _) = reelJoins[project.id], prior == recipe {
            return reelJoins[project.id] ?? .ready(recipe)
        }
        return .ready(recipe)
    }

    func isRenderingReel(_ id: UUID) -> Bool {
        if case .rendering = reelJoins[id] { return true }
        return false
    }

    func joinReel(
        _ id: UUID, using render: @escaping @MainActor (MiraRenderRecipe) async throws -> MiraReelExport
    ) {
        guard !isImportingClips(id), !deliveryRequests.contains(id),
            let project = project(id), project.delivery?.post == nil, let board = project.storyboard,
            let recipe = project.deliveryRecipe() else { return }
        let token = UUID()
        guard let next = reelJoinState(for: project).handle(.build(token, recipe)) else { return }
        reelJoins[id] = next
        Task {
            do {
                let output = try await render(recipe)
                guard let next = reelJoins[id]?.handle(.rendered(token, output)) else { return }
                reelJoins[id] = next
                guard let current = self.project(id), current.storyboard?.id == board.id,
                    current.deliveryRecipe() == recipe else { return }
                var record = current.deliveryRecord
                let previousExport = record.plans[board.id]?.export
                record.plans[board.id]?.export = output
                storeDelivery(record, for: id)
                if let previousExport, previousExport.id != output.id {
                    removeMedia([previousExport.filename], [])
                }
            } catch {
                if let next = reelJoins[id]?.handle(.failed(token, error.localizedDescription)) { reelJoins[id] = next }
            }
        }
    }

    private func storeDelivery(_ record: MiraDelivery, for id: UUID) {
        update(id) {
            $0.delivery = record
            $0.updatedAt = Date()
        }
    }

    func deliveryBriefState(for project: MiraProject, deal: MiraDeal) -> MiraDeliveryBriefState {
        let review = project.delivery?.briefReview
        let input = briefCheckInput(for: project, deal: deal)
        let current = review?.dealID == deal.id && review?.job.input == input ? review : nil
        return MiraDeliveryBriefState(review: current, running: deliveryRequests.contains(project.id))
    }

    private func briefCheckInput(
        for project: MiraProject, deal: MiraDeal, caption: String? = nil, recipe: MiraRenderRecipe? = nil
    ) -> MiraBriefCheckInput? {
        guard let board = project.storyboard, !deal.terms.checklist.isEmpty,
            let recipe = recipe ?? project.currentReelExport?.recipe else { return nil }
        return MiraBriefCheckInput(profile: document.profile, checklist: deal.terms.checklist,
            caption: caption ?? project.deliveryCaption, recipe: recipe,
            script: project.script?.spoken ?? "", shots: board.shots)
    }

    func checkDeliveryBrief(_ id: UUID, using service: any MiraDeliveryService) {
        guard !deliveryRequests.contains(id), !isRenderingReel(id), !isImportingClips(id),
            let project = project(id), project.delivery?.post == nil,
            let deal = deliveryDeal(for: project), let input = briefCheckInput(for: project, deal: deal)
        else { return }
        let state = deliveryBriefState(for: project, deal: deal)
        let job: MiraDeliveryJob<MiraBriefCheckInput>
        let resume: Bool
        if case .interrupted(let review) = state {
            guard review.job.creatorID == service.creatorID else { reportError(MiraError.anotherAccount.localizedDescription); return }
            job = review.job
            resume = true
        } else {
            job = MiraDeliveryJob(creatorID: service.creatorID, input: input)
            resume = false
        }
        guard let review = state.handle(.start(deal.id, job)) else { return }
        var record = project.deliveryRecord
        record.briefReview = review.record
        deliveryRequests.insert(id)
        storeDelivery(record, for: id)
        Task {
            defer { deliveryRequests.remove(id) }
            let event: MiraDeliveryBriefEvent
            do {
                let output = try await finishDeliveryJob(job, resume: resume) { try await service.briefCheck(job, start: $0) }
                event = .received(job.id, output.checks)
            } catch let failure as E2TerminalError {
                event = .rejected(job.id, failure.message)
            } catch {
                event = .interrupted(job.id, error.localizedDescription)
            }
            guard let current = self.project(id), let currentDeal = deliveryDeal(for: current), currentDeal.id == deal.id else { return }
            let state = deliveryBriefState(for: current, deal: currentDeal)
            guard let next = state.handle(event) ?? state.handle(.rejected(job.id, "Mira could not match all checklist items.")) else { return }
            var result = current.deliveryRecord
            result.briefReview = next.record
            storeDelivery(result, for: id)
        }
    }

    func applyDeliveryFix(
        _ item: UUID, to id: UUID, using render: @escaping @MainActor (MiraRenderRecipe) async throws -> MiraReelExport
    ) {
        guard !deliveryRequests.contains(id), !isRenderingReel(id), !isImportingClips(id),
            let project = project(id), project.delivery?.post == nil, let board = project.storyboard,
            let deal = deliveryDeal(for: project), let original = project.currentReelExport,
            case .reviewed(let review) = deliveryBriefState(for: project, deal: deal),
            let fix = review.checks?.first(where: { $0.id == item && $0.status == .canFix })?.fix,
            let text = fix.text else { return }
        let isCaption = fix.field == .caption
        let caption = isCaption ? appendDeliveryText(text, to: project.deliveryCaption) : project.deliveryCaption
        let overlay = isCaption ? original.recipe.extraText : appendDeliveryText(text, to: original.recipe.extraText)
        guard overlay.utf16.count <= 480, caption.utf16.count <= 2200,
            let recipe = project.deliveryRecipe(extraText: overlay),
            let input = briefCheckInput(for: project, deal: deal, caption: caption, recipe: recipe),
            let next = MiraDeliveryBriefState.reviewed(review).handle(.apply(item, input)) else {
            reportError("This fix is too long to add to your Reel. Your current Reel is unchanged.")
            return
        }
        if isCaption {
            var record = project.deliveryRecord
            record.caption = caption
            record.briefReview = next.record
            storeDelivery(record, for: id)
            return
        }
        deliveryRequests.insert(id)
        Task {
            defer { deliveryRequests.remove(id) }
            do {
                let output = try await render(recipe)
                guard let current = self.project(id), current.storyboard?.id == board.id,
                    current.currentReelExport == original, deliveryDeal(for: current)?.id == deal.id,
                    current.delivery?.briefReview == review else { return }
                var record = current.deliveryRecord
                let previousExport = record.plans[board.id]?.export
                record.plans[board.id]?.extraText = overlay
                record.plans[board.id]?.export = output
                record.briefReview = next.record
                storeDelivery(record, for: id)
                if let previousExport, previousExport.id != output.id {
                    removeMedia([previousExport.filename], [])
                }
            } catch {
                reportError(error.localizedDescription)
            }
        }
    }

    private func appendDeliveryText(_ text: String, to current: String) -> String {
        if current.isEmpty { return text }
        return current.contains(text) ? current : current + "\n" + text
    }

    func recordReelShare(_ id: UUID, exportID: UUID) {
        guard let project = project(id), project.currentReelExport?.id == exportID,
            !deliveryRequests.contains(id), !isImportingClips(id),
            case .shared(let date) = MiraReelPostState(record: project.deliveryRecord).handle(.shared(Date()))
        else { return }
        var record = project.deliveryRecord
        record.sharedAt = date
        record.sharedExportID = exportID
        storeDelivery(record, for: id)
    }

    func confirmReelPost(_ id: UUID) {
        guard let project = project(id), let output = project.currentReelExport,
            project.delivery?.sharedExportID == output.id,
            !deliveryRequests.contains(id), !isImportingClips(id) else { return }
        let deal = deliveryDeal(for: project)
        let now = Date()
        guard case .posted(let post) = MiraReelPostState(record: project.deliveryRecord)
            .handle(.confirm(now, dealID: deal?.id, exportID: output.id)) else { return }
        var record = project.deliveryRecord
        record.post = post
        if let deal, deal.tracker.postedAt == nil { trackDeal(deal.id, .posted(now)) }
        storeDelivery(record, for: id)
    }

    func tellBrandState(for project: MiraProject) -> MiraTellBrandState {
        MiraTellBrandState(note: project.delivery?.brandNote, running: deliveryRequests.contains(project.id))
    }

    func writeDeliveryNote(_ id: UUID, using service: any MiraDeliveryService) {
        guard !deliveryRequests.contains(id), let project = project(id), let post = project.delivery?.post,
            let deal = deliveryDeal(for: project), post.dealID == deal.id, deal.tracker.postedAt != nil,
            deal.tracker.brandToldAt == nil else { return }
        let review: MiraDeliveryReview?
        if case .reviewed(let current) = deliveryBriefState(for: project, deal: deal) { review = current }
        else { review = nil }
        let input = MiraBrandNoteInput(profile: document.profile, deal: deal, post: post, review: review)
        let state = tellBrandState(for: project)
        let job: MiraDeliveryJob<MiraBrandNoteInput>
        let resume: Bool
        if case .interrupted(let note) = state {
            guard note.job.creatorID == service.creatorID else { reportError(MiraError.anotherAccount.localizedDescription); return }
            job = note.job
            resume = true
        } else {
            job = MiraDeliveryJob(creatorID: service.creatorID, input: input)
            resume = false
        }
        guard let note = state.handle(.start(deal.id, job)) else { return }
        var record = project.deliveryRecord
        record.brandNote = note.record
        deliveryRequests.insert(id)
        storeDelivery(record, for: id)
        Task {
            defer { deliveryRequests.remove(id) }
            let event: MiraTellBrandEvent
            do {
                let output = try await finishDeliveryJob(job, resume: resume) { try await service.brandNote(job, start: $0) }
                event = .received(job.id, output.message)
            } catch let failure as E2TerminalError {
                event = .rejected(job.id, failure.message)
            } catch {
                event = .interrupted(job.id, error.localizedDescription)
            }
            guard let current = self.project(id), current.delivery?.post == post else { return }
            let state = tellBrandState(for: current)
            guard let next = state.handle(event) ?? state.handle(.rejected(job.id, "Mira returned an incomplete note.")) else { return }
            var result = current.deliveryRecord
            result.brandNote = next.record
            storeDelivery(result, for: id)
        }
    }

    func markDeliveryNoteOpened(_ id: UUID, jobID: UUID) {
        guard let project = project(id), project.delivery?.brandNote?.job.id == jobID,
            let note = tellBrandState(for: project).handle(.opened(Date())) else { return }
        var record = project.deliveryRecord
        record.brandNote = note.record
        storeDelivery(record, for: id)
    }

    func confirmDeliveryNote(_ id: UUID) {
        let now = Date()
        guard let project = project(id), let deal = deliveryDeal(for: project),
            project.delivery?.post?.dealID == deal.id, deal.tracker.postedAt != nil,
            let note = tellBrandState(for: project).handle(.confirm(now)), note.record?.dealID == deal.id else { return }
        if deal.tracker.brandToldAt == nil { trackDeal(deal.id, .brandTold(now)) }
        var record = project.deliveryRecord
        record.brandNote = note.record
        storeDelivery(record, for: id)
    }

    private func finishDeliveryJob<Input, Output>(
        _ job: MiraDeliveryJob<Input>, resume: Bool,
        send: (Bool) async throws -> MiraDeliveryReply<Input, Output>
    ) async throws -> Output {
        guard await flush() else { throw MiraError.invalid("Could not save this request. Reconnect to try again.") }
        var reply: MiraDeliveryReply<Input, Output>
        if resume {
            do { reply = try await send(false) }
            catch MiraError.notFound { reply = try await send(true) }
        } else {
            reply = try await send(true)
        }
        for _ in 0..<45 {
            guard reply.matches(job) else { throw E2TerminalError("Mira could not match this reply to your Reel.") }
            if reply.state != .working {
                guard reply.state == .succeeded, let output = reply.output else {
                    throw E2TerminalError("Mira could not finish this request. Try again.")
                }
                return output
            }
            try await Task.sleep(for: .seconds(3))
            reply = try await send(false)
        }
        throw MiraError.invalid("Mira is still working. Reconnect to check this request.")
    }
}
