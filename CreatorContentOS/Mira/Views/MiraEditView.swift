import AVFoundation
import OSLog
import SwiftUI

struct MiraEditView: View {
    let session: MiraEditSession
    let projectID: UUID
    let language: MiraLanguage
    let isDemo: Bool
    let onChoose: (MiraReelExport) async throws -> Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.miraHistory) private var history
    @Environment(AppState.self) private var appState
    @Environment(AppServices.self) private var services
    @Environment(MiraDependencies.self) private var dependencies
    @State private var ready = false
    @State private var clips: [MiraEditSession.Clip] = []
    private struct RankScope {
        let session: PairedDeviceSession
        let usedResults: Bool
        let historyConnection: String?
    }

    @State private var reviewRuntime: AppRuntimeMode?
    @State private var rankScope: RankScope?
    @State private var reason = ""
    @State private var issue: String?
    @State private var retry = 0
    @State private var requestTask: Task<Void, Never>?
    @State private var requestText = ""
    @State private var recording = false
    @State private var playbackChoice: (id: UUID, plays: Bool)?

    private var draft: MiraEditDraft? {
        dependencies.store.reelEditDraft(projectID, source: session.source)
    }

    private var reviews: [MiraEditReview] { draft?.reviews ?? [] }
    private var position: Int { draft?.position ?? 0 }

    var body: some View {
        Group {
            if ready, reviews.indices.contains(position) {
                let review = reviews[position]
                playback(review.current.export)
                    .safeAreaInset(edge: .bottom, spacing: 0) { controls(review) }
            } else {
                loading
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { Color.black.ignoresSafeArea() }
        .overlay(alignment: .topLeading) {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .foregroundStyle(.white)
                    .background(.black.opacity(0.72), in: Circle())
            }
            .accessibilityLabel("Close")
            .padding(12)
        }
        .preferredColorScheme(.dark)
        .modifier(MiraInputScope())
        .task(id: retry) {
            if reviewRuntime == nil { reviewRuntime = appState.runtime.mode }
            await makeVersions()
        }
        .onDisappear {
            requestTask?.cancel()
        }
    }

    private var loading: some View {
        VStack(spacing: 20) {
            if let issue {
                Text(issue).font(.title3).multilineTextAlignment(.center)
                Button("Try again") { retry += 1 }.buttonStyle(MiraPrimaryStyle())
            } else {
                ProgressView("Joining your Reel…")
                    .font(.title3)
                    .accessibilityIdentifier("mira.edit.loading")
            }
        }
        .foregroundStyle(.white)
        .padding(28)
    }

    private func playback(_ export: MiraReelExport) -> some View {
        let staged = MiraReelMedia(directory: session.directory)
        let duration = export.recipe.edit?.duration ?? 0
        let automatic = !reduceMotion && UIAccessibility.isVideoAutoplayEnabled
        let plays = playbackChoice.flatMap { $0.id == export.id ? $0.plays : nil } ?? automatic
        let canPlay = !recording && requestTask == nil && scenePhase == .active
        let togglePlayback = { playbackChoice = (export.id, !plays) }
        return MiraEditPlayback(url: staged.url(for: export), cover: staged.coverURL(for: export),
            paused: !canPlay || !plays)
            .id(export.id)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                if !plays && canPlay {
                    Image(systemName: "play.circle.fill")
                        .font(.largeTitle).foregroundStyle(.white)
                        .shadow(radius: 3)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { if canPlay { togglePlayback() } }
            .gesture(DragGesture(minimumDistance: 24).onEnded { value in
                guard abs(value.translation.width) > abs(value.translation.height) else { return }
                changeVersion(by: value.translation.width < 0 ? 1 : -1)
            })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Reel preview")
            .accessibilityHint(plays ? "Double-tap to pause. Swipe up or down for another version." : "Double-tap to play. Swipe up or down for another version.")
            .accessibilityAction { if canPlay { togglePlayback() } }
            .accessibilityValue("\(duration.formatted(.number.precision(.fractionLength(1)))) sec")
            .accessibilityIdentifier("mira.edit.player")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: changeVersion(by: 1)
                case .decrement: changeVersion(by: -1)
                @unknown default: break
                }
            }
    }

    private func controls(_ review: MiraEditReview) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Version \(position + 1) of \(reviews.count)")
                    .accessibilityIdentifier("mira.edit.position")
                Spacer()
                if review.previous != nil {
                    Button("Undo", action: undo)
                        .accessibilityIdentifier("mira.edit.undo")
                        .disabled(requestTask != nil)
                        .frame(minHeight: 44)
                }
            }
            .font(.subheadline.weight(.semibold))
            if position == 0, review.previous == nil {
                Text(visibleReason(for: review))
                    .font(.body)
                    .accessibilityIdentifier("mira.edit.reason")
            }
            if requestTask != nil {
                ProgressView("Changing your Reel…")
            } else if let issue {
                Text(issue).font(.callout)
                    .accessibilityIdentifier("mira.edit.issue")
            }
            Button("Use this one") { choose(review.current.export) }
                .buttonStyle(MiraPrimaryStyle())
                .accessibilityIdentifier("mira.edit.use")
                .disabled(requestTask != nil || recording)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .frame(maxWidth: 680)
        .frame(maxWidth: .infinity)
        .background(MiraTheme.paper)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            MiraAskBar(placeholder: "Ask Mira to change this Reel", identifier: "mira.edit.request",
                language: language, enabled: requestTask == nil, draft: $requestText, sendIdentifier: "mira.edit.send",
                onRecordingChange: { recording = $0 }, onSend: request)
        }
    }

    private func changeVersion(by offset: Int) {
        let next = position + offset
        guard reviews.indices.contains(next), requestTask == nil, !recording else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            dependencies.store.selectReelEdit(next, for: projectID, source: session.source)
            issue = nil
        }
    }

    private func makeVersions() async {
        issue = nil
        let saved = draft
        do {
            try session.prepareDirectory(keeping: saved)
            if var saved {
                for index in saved.reviews.indices {
                    saved.reviews[index].current = try await restore(saved.reviews[index].current)
                    if let previous = saved.reviews[index].previous {
                        saved.reviews[index].previous = try await restore(previous)
                    }
                }
                if saved != draft { try await save(saved) }
                reason = "This version opens with “\(saved.reviews[0].version.hook)”."
            } else {
                let versions = MiraEditVersion.choices(for: session.source)
                let prepared = try await session.prepare(language: language, isDemo: isDemo)
                var choices: [MiraEditReview] = []
                for version in versions {
                    let output = try await session.render(version, settings: version.initial, clips: prepared)
                    choices.append(.init(version: version, current: .init(settings: version.initial, export: output)))
                }
                func ranked(_ id: Int) -> MiraEditDraft {
                    let ordered = choices.filter { $0.id == id } + choices.filter { $0.id != id }
                    return MiraEditDraft(reviews: ordered, position: 0)
                }
                try await save(ranked(MiraEditAI.localRank.bestID))
                try Task.checkCancellation()
                let best = await recommend(versions)
                try Task.checkCancellation()
                if best.bestID != MiraEditAI.localRank.bestID { try await save(ranked(best.bestID)) }
                reason = best.reason
                clips = prepared
            }
            try Task.checkCancellation()
            ready = true
        } catch {
            if !Task.isCancelled {
                Self.logFailure(error, operation: "Make versions")
                issue = "Mira couldn’t make the versions. Check that the clips still play, then try again."
            }
        }
    }

    private func restore(_ take: MiraEditTake) async throws -> MiraEditTake {
        if session.hasFiles(for: take.export) { return take }
        let export = try await session.media.renderEdited(take.export.recipe, into: session.directory)
        return .init(settings: take.settings, export: export)
    }

    private func save(_ draft: MiraEditDraft) async throws {
        try Task.checkCancellation()
        try await dependencies.store.saveReelEditDraft(draft, for: projectID, source: session.source)
    }

    private func request(_ text: String) {
        guard requestTask == nil, var changed = draft else { return }
        let index = position
        let review = reviews[index]
        issue = nil
        requestTask = Task {
            defer { requestTask = nil }
            do {
                let shots = session.source.shots
                let plan = try await MiraEditAI.propose(text, shots: shots, current: review.current.settings, using: generation)
                guard let settings = review.current.settings.applying(plan, shots: shots) else {
                    issue = "Mira couldn’t use that change. Try a different request."
                    return
                }
                guard settings != review.current.settings else {
                    issue = plan.isEmpty ? "Try asking for a different opening, pace or fewer words." : "This version already has that change."
                    return
                }
                if clips.isEmpty { clips = try await session.prepare(language: language, isDemo: isDemo) }
                let output = try await session.render(review.version, settings: settings, clips: clips)
                changed.reviews[index].previous = review.current
                changed.reviews[index].current = .init(settings: settings, export: output)
                try await save(changed)
                requestText = ""
                if let prior = review.previous { session.discard(prior.export) }
            } catch {
                if !Task.isCancelled {
                    Self.logFailure(error, operation: "Change version")
                    issue = "Mira couldn’t make that change. Your version is still here."
                }
            }
        }
    }

    private func undo() {
        guard requestTask == nil, var changed = draft, let previous = changed.reviews[position].previous else { return }
        let discarded = changed.reviews[position].current.export
        changed.reviews[position].current = previous
        changed.reviews[position].previous = nil
        issue = nil
        requestTask = Task {
            defer { requestTask = nil }
            do {
                try await save(changed)
                session.discard(discarded)
            } catch {
                if !Task.isCancelled { issue = "Mira couldn’t save Undo. Try again." }
            }
        }
    }

    private func choose(_ export: MiraReelExport) {
        guard requestTask == nil else { return }
        requestTask = Task {
            defer { requestTask = nil }
            do {
                if try await session.choose(export, accept: { try await onChoose(export) }) {
                    session.clear()
                    dismiss()
                } else {
                    issue = "Your clips changed. Close this preview to make new versions."
                }
            } catch {
                Self.logFailure(error, operation: "Save version")
                issue = "Mira couldn’t save this version. Try again."
            }
        }
    }

    private static func logFailure(_ error: Error, operation: String) {
        #if DEBUG
        let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Mira", category: "MiraEdit")
        var current: NSError? = error as NSError
        for _ in 0..<6 {
            guard let failure = current else { break }
            logger.error("\(operation, privacy: .public): \(failure.domain, privacy: .public) \(failure.code, privacy: .public) \(failure.localizedDescription, privacy: .private)")
            current = failure.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        #endif
    }

    private var generation: MiraSupabaseGenerationService? {
        guard !isDemo, reviewRuntime == appState.runtime.mode, services.aiConsent == .allowed, services.allowsReelEditAI else { return nil }
        let service = try? dependencies.generationService(for: dependencies.store.project(projectID), appState: appState)
        return service as? MiraSupabaseGenerationService
    }

    private func recommend(_ versions: [MiraEditVersion]) async -> MiraEditRank {
        rankScope = nil
        guard var service = generation else {
            return await MiraEditAI.rank(versions, shots: self.session.source.shots, evidence: nil, using: nil, fixture: isDemo)
        }
        let session = service.session
        let access = history
        let connection = access?.status?.connectionVersion
        service.historyPermission = {
            guard let connection, let access, access.session == session, let status = access.status else { return false }
            return status.available && status.decision == .allowed && status.connectionVersion == connection
        }
        let useHistory = mayUseResults(for: session) && service.historyPermission?() == true
        let hasNotes = useHistory && access?.status?.points.isEmpty == false
        let evidence = hasNotes ? nil : await recentEvidence(for: session)
        rankScope = RankScope(session: session, usedResults: useHistory || evidence != nil,
            historyConnection: useHistory ? connection : nil)
        return await MiraEditAI.rank(versions, shots: self.session.source.shots, evidence: evidence,
            using: service, fixture: isDemo, useHistory: useHistory)
    }

    private func visibleReason(for review: MiraEditReview) -> String {
        guard let scope = rankScope else { return reason }
        let local = "This version opens with “\(review.version.hook)”."
        guard case .live(let current) = appState.runtime.mode, current == scope.session,
            services.aiConsent == .allowed, services.allowsReelEditAI,
            !scope.usedResults || mayUseResults(for: current) else { return local }
        if let connection = scope.historyConnection {
            guard history?.session == current, let status = history?.status, status.available,
                status.decision == .allowed, status.connectionVersion == connection else { return local }
        }
        return reason
    }

    private func mayUseResults(for session: PairedDeviceSession) -> Bool {
        guard case .live(let current) = appState.runtime.mode, current == session,
            let permission = dependencies.store.document.instagramResultsPermission else { return false }
        return permission.creatorID == session.creatorID && permission.allowed
    }

    private func recentEvidence(for session: PairedDeviceSession) async -> MiraEditRankInput.Evidence? {
        guard mayUseResults(for: session),
            let response = try? await MiraSupabaseInsightsService(session: session).fetchInsights(),
            mayUseResults(for: session), case .ready(let report) = response, report.source == .api else { return nil }
        let posts = (report.snapshots?.last?.topPosts ?? []).prefix(10).filter { !$0.pattern.isEmpty && !$0.counts.isEmpty }
        let lines = posts.map { post in
            MiraBriefCheckInput.limit(post.pattern, 190) + " (" + post.counts.map { "\($0.value) \($0.label.lowercased())" }
                .joined(separator: ", ") + ")"
        }
        guard !lines.isEmpty else { return nil }
        return .init(source: .recent, notes: MiraEditText.bounded(lines.joined(separator: "\n"), to: 1_600))
    }
}

private struct MiraEditPlayback: UIViewRepresentable {
    let url: URL
    let cover: URL?
    let paused: Bool

    func makeUIView(context: Context) -> PlayerView {
        PlayerView(url: url, cover: cover)
    }

    func updateUIView(_ view: PlayerView, context: Context) {
        if paused { view.player.pause() } else { view.player.play() }
    }

    static func dismantleUIView(_ view: PlayerView, coordinator: ()) {
        view.player.pause()
    }

    final class PlayerView: UIView {
        let player = AVQueuePlayer()
        private let video = AVPlayerLayer()
        private let poster = UIImageView()
        private var loop: AVPlayerLooper?

        init(url: URL, cover: URL?) {
            super.init(frame: .zero)
            if let cover { poster.image = UIImage(contentsOfFile: cover.path) }
            poster.isAccessibilityElement = false
            poster.accessibilityElementsHidden = true
            poster.contentMode = .scaleAspectFit
            addSubview(poster)
            video.player = player
            video.videoGravity = .resizeAspect
            layer.addSublayer(video)
            loop = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        }

        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            poster.frame = bounds
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            video.frame = bounds
            CATransaction.commit()
        }
    }
}
