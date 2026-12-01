import AVFoundation
import OSLog
import SwiftUI

struct MiraEditView: View {
    private struct Take {
        let settings: MiraEditSettings
        let export: MiraReelExport
    }

    private struct Review: Identifiable {
        let version: MiraEditVersion
        var current: Take
        var previous: Take?
        var id: Int { version.id }
    }

    let session: MiraEditSession
    let projectID: UUID
    let language: MiraLanguage
    let isDemo: Bool
    let onChoose: (MiraReelExport) -> Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.miraHistory) private var history
    @Environment(AppState.self) private var appState
    @Environment(AppServices.self) private var services
    @Environment(MiraDependencies.self) private var dependencies
    @State private var reviews: [Review] = []
    @State private var clips: [MiraEditSession.Clip] = []
    @State private var position = 0
    @State private var reason = ""
    @State private var issue: String?
    @State private var retry = 0
    @State private var requestTask: Task<Void, Never>?
    @State private var recording = false

    var body: some View {
        Group {
            if reviews.indices.contains(position) {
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
        .task(id: retry) { await makeVersions() }
        .onDisappear {
            requestTask?.cancel()
            session.clear()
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
        return MiraEditPlayback(url: staged.url(for: export), cover: staged.coverURL(for: export),
            paused: recording || requestTask != nil || scenePhase != .active)
            .id(export.id)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 24).onEnded { value in
                guard abs(value.translation.width) > abs(value.translation.height) else { return }
                changeVersion(by: value.translation.width < 0 ? 1 : -1)
            })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Reel preview")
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

    private func controls(_ review: Review) -> some View {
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
                Text(reason)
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
                language: language, enabled: requestTask == nil, sendIdentifier: "mira.edit.send",
                onRecordingChange: { recording = $0 }, onSend: request)
        }
    }

    private func changeVersion(by offset: Int) {
        let next = position + offset
        guard reviews.indices.contains(next), requestTask == nil, !recording else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            position = next
            issue = nil
        }
    }

    private func makeVersions() async {
        issue = nil
        session.clear()
        let versions = MiraEditVersion.choices(for: session.source)
        do {
            let prepared = try await session.prepare(language: language, isDemo: isDemo)
            var choices: [Review] = []
            for version in versions {
                let output = try await session.render(version, settings: version.initial, clips: prepared)
                choices.append(Review(version: version, current: Take(settings: version.initial, export: output)))
            }
            let best = await recommend(versions)
            try Task.checkCancellation()
            if let index = choices.firstIndex(where: { $0.id == best.bestID }) {
                let choice = choices.remove(at: index)
                choices.insert(choice, at: 0)
            }
            reason = best.reason
            clips = prepared
            reviews = choices
        } catch {
            session.clear()
            if !Task.isCancelled {
                Self.logFailure(error, operation: "Make versions")
                issue = "Mira couldn’t make the versions. Check that the clips still play, then try again."
            }
        }
    }

    private func request(_ text: String) {
        guard requestTask == nil, reviews.indices.contains(position) else { return }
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
                let output = try await session.render(review.version, settings: settings, clips: clips)
                try Task.checkCancellation()
                if let prior = review.previous { session.discard(prior.export) }
                reviews[index].previous = review.current
                reviews[index].current = Take(settings: settings, export: output)
            } catch {
                if !Task.isCancelled {
                    Self.logFailure(error, operation: "Change version")
                    issue = "Mira couldn’t make that change. Your version is still here."
                }
            }
        }
    }

    private func undo() {
        guard requestTask == nil, let previous = reviews[position].previous else { return }
        session.discard(reviews[position].current.export)
        reviews[position].current = previous
        reviews[position].previous = nil
        issue = nil
    }

    private func choose(_ export: MiraReelExport) {
        do {
            if try session.choose(export, accept: { onChoose(export) }) {
                dismiss()
            } else {
                issue = "Your clips changed. Close this preview to make new versions."
            }
        } catch {
            Self.logFailure(error, operation: "Save version")
            issue = "Mira couldn’t save this version. Try again."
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
        guard !isDemo, services.aiConsent == .allowed else { return nil }
        let service = try? dependencies.generationService(for: dependencies.store.project(projectID), appState: appState)
        return service as? MiraSupabaseGenerationService
    }

    private func recommend(_ versions: [MiraEditVersion]) async -> MiraEditRank {
        let evidence = generation != nil ? await rankEvidence() : nil
        return await MiraEditAI.rank(versions, shots: session.source.shots, evidence: evidence,
            using: generation, fixture: isDemo)
    }

    private func rankEvidence() async -> MiraEditRankInput.Evidence? {
        guard case .live(let session) = appState.runtime.mode else { return nil }
        if let history, history.session == session, let status = history.status,
            status.available, status.decision == .allowed {
            let points = status.points.map(\.text).compactMap(\.nilIfBlank)
            if !points.isEmpty {
                return .init(source: .history, notes: MiraEditText.bounded(points.joined(separator: "\n"), to: 1_600))
            }
        }
        func mayUseResults() -> Bool {
            guard case .live(let current) = appState.runtime.mode, current == session,
                let permission = dependencies.store.document.instagramResultsPermission else { return false }
            return permission.creatorID == session.creatorID && permission.allowed
        }
        guard mayUseResults(),
            let response = try? await MiraSupabaseInsightsService(session: session).fetchInsights(),
            mayUseResults(), case .ready(let report) = response, report.source == .api else { return nil }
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
