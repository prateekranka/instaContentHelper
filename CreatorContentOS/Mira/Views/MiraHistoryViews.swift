import SwiftUI

@MainActor
struct MiraHistoryAccess {
    let model: MiraHistoryModel
    let session: PairedDeviceSession
    let niche: String
    let language: MiraLanguage

    var status: MiraHistoryStatus? {
        model.session == session ? model.status : nil
    }

    var isSaving: Bool { model.isSaving }

    func save(_ action: MiraHistoryService.Action, version: String) async throws -> Bool {
        try await model.save(action, for: session, version: version)
    }

    func refresh() async { await model.refresh(for: session) }
}

extension EnvironmentValues {
    @Entry var miraHistory: MiraHistoryAccess? = nil
}

struct MiraHistoryScope: ViewModifier {
    let canPrompt: Bool
    let niche: String
    let language: MiraLanguage

    @Environment(AppState.self) private var appState
    @Environment(AppServices.self) private var services
    @Environment(\.scenePhase) private var scenePhase
    @State private var model = MiraHistoryModel()
    @State private var showConsent = false

    private struct Load: Equatable {
        let session: PairedDeviceSession?
        let consent: MiraAIConsentState
        let active: Bool
    }

    private var load: Load {
        #if DEBUG
        if DebugLaunchFlags.forceFixtureUI {
            return Load(
                session: MiraHistoryService.fixtureSession, consent: .allowed,
                active: scenePhase == .active)
        }
        #endif
        let session: PairedDeviceSession? = if case .live(let value) = appState.runtime.mode { value } else { nil }
        return Load(session: session, consent: services.aiConsent, active: scenePhase == .active)
    }

    private var access: MiraHistoryAccess? {
        guard load.consent == .allowed, let session = load.session else { return nil }
        return MiraHistoryAccess(model: model, session: session, niche: niche, language: language)
    }

    private var promptVersion: String? {
        guard canPrompt, load.active, let status = access?.status, status.available, status.decision == .pending else { return nil }
        return status.connectionVersion
    }

    @ViewBuilder func body(content: Content) -> some View {
        if load.session == nil {
            content
        } else {
            content
                .environment(\.miraHistory, access)
                .task(id: load) { await sync(load) }
                .onChange(of: access?.session) { _, _ in showConsent = false }
                .onChange(of: promptVersion, initial: true) { _, version in
                    if version != nil { showConsent = true }
                }
                .fullScreenCover(isPresented: $showConsent) {
                    if let access {
                        MiraHistoryConsentView(access: access)
                            .interactiveDismissDisabled()
                    }
                }
        }
    }

    private func sync(_ load: Load) async {
        model.use(load.consent == .allowed ? load.session : nil)
        guard load.active, let session = load.session else { return }
        switch load.consent {
        case .allowed:
            while !Task.isCancelled {
                await model.refresh(for: session)
                if model.status?.isWatching == true,
                    await MiraHistoryWatcher.shared.watchNext(using: MiraHistoryService(session: session), language: language) {
                    continue
                }
                let interval = model.status?.isReading == true ? 3 : 15
                try? await Task.sleep(for: .seconds(interval))
            }
        case .declined, .outOfDate:
            while !Task.isCancelled {
                if (try? await MiraHistoryService(session: session).send(.pause)) != nil { return }
                try? await Task.sleep(for: .seconds(15))
            }
        case .notAsked:
            break
        }
    }
}

struct MiraHistoryRows: View {
    enum Surface {
        case home, profile, brand
    }

    let surface: Surface
    @Environment(\.miraHistory) private var access

    var body: some View {
        if let access, let status = access.status {
            if surface == .home || surface == .profile, status.isReading {
                MiraFeedCard {
                    Text(status.progressText)
                        .font(.title3.weight(.semibold))
                        .accessibilityIdentifier(surface == .home ? "mira.history.home.progress" : "mira.history.profile.progress")
                    if status.poolPending {
                        Text("Review the suggested accounts to keep going.")
                            .foregroundStyle(MiraTheme.secondaryInk)
                        if surface == .home {
                            NavigationLink("Review suggested accounts") { MiraHistoryPoolView(access: access) }
                                .buttonStyle(.bordered).controlSize(.large)
                                .accessibilityIdentifier("mira.history.home.pool")
                        }
                    } else if status.isWatching {
                        Text("Mira will pick up where she left off when you return.")
                            .foregroundStyle(MiraTheme.secondaryInk)
                    } else if status.stage != "summary" {
                        Text("Mira keeps reading when you close the app.")
                            .foregroundStyle(MiraTheme.secondaryInk)
                    }
                }
            }
            if surface == .brand, status.available, status.decision == .allowed, !status.points.isEmpty {
                NavigationLink("What works for you") { MiraHistorySummaryView(access: access) }
                    .buttonStyle(.bordered).controlSize(.large)
                    .accessibilityIdentifier("mira.history.brand.summary")
            }
            if surface == .profile {
                profileRows(access: access, status: status)
            }
        }
    }

    @ViewBuilder private func profileRows(access: MiraHistoryAccess, status: MiraHistoryStatus) -> some View {
        if status.available, status.decision != .allowed {
            NavigationLink("Read your Instagram posts") { MiraHistoryConsentView(access: access) }
                .buttonStyle(.bordered).controlSize(.large)
                .accessibilityIdentifier("mira.history.review")
        }
        if status.poolPending {
            NavigationLink("Review suggested accounts") { MiraHistoryPoolView(access: access) }
                .buttonStyle(.bordered).controlSize(.large)
                .accessibilityIdentifier("mira.history.pool")
        }
        if status.commentsMissing && status.decision == .allowed || status.issue == "instagram_reconnect" {
            MiraFeedCard {
                Text(status.issue == "instagram_reconnect"
                     ? "Reconnect Instagram so Mira can keep reading your posts."
                     : "Mira can read your posts now. Reconnect Instagram if you want Mira to read comments too.")
                NavigationLink("Reconnect Instagram") { MiraInsightsView(reconnectForHistory: true) }
                    .buttonStyle(.bordered).controlSize(.large)
                    .accessibilityIdentifier("mira.history.reconnect")
            }
        }
        if status.available, status.stage == "complete", status.decision == .allowed, status.points.isEmpty {
            Text(status.issue == "summary_unavailable"
                 ? "Mira couldn’t finish this page. She’ll try again tomorrow."
                 : "Mira needs more posts to see what works for you.")
                .font(.callout).foregroundStyle(MiraTheme.secondaryInk)
        }
    }
}

private struct MiraHistoryConsentView: View {
    let access: MiraHistoryAccess
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?

    @State private var version: String?

    init(access: MiraHistoryAccess) {
        self.access = access
        _version = State(initialValue: access.status?.connectionVersion)
    }

    var body: some View {
        MiraPage {
            Text("Let Mira read your posts?")
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("mira.history.consent")
            Text("Mira sends captions, comment text, numbers, a few pictures from Reels, and the words spoken in them to OpenAI.")
                .font(.title3)
                .accessibilityIdentifier("mira.history.disclosure")
            Text("The video and sound stay on your phone.")
                .accessibilityIdentifier("mira.history.localMedia")
            Text("Mira uses this to learn what works and suggest ideas and words for your next Reel.")
            Text("Mira can also look at Reels from accounts you approve. She deletes each download after watching.")
            if let error { Text(error) }
        }
        .miraBottomAction {
            VStack(spacing: 8) {
                Button("Allow") { choose(.allow(access.niche)) }
                    .buttonStyle(MiraPrimaryStyle())
                    .accessibilityIdentifier("mira.history.allow")
                Button("Not now") {
                    if let version { access.model.decline(for: access.session, version: version) }
                    dismiss()
                }
                    .buttonStyle(.bordered).controlSize(.large)
                    .tint(MiraTheme.ink)
                    .accessibilityIdentifier("mira.history.notNow")
            }
            .disabled(access.isSaving)
        }
        .onChange(of: access.status?.connectionVersion) { _, current in
            if current != version { dismiss() }
        }
    }

    private func choose(_ action: MiraHistoryService.Action) {
        guard let version else { return }
        error = nil
        Task {
            do {
                if try await access.save(action, version: version) { dismiss() }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

private struct MiraHistoryPoolView: View {
    let access: MiraHistoryAccess
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?

    @State private var version: String?
    @State private var handles: [String]

    init(access: MiraHistoryAccess) {
        self.access = access
        _version = State(initialValue: access.status?.connectionVersion)
        _handles = State(initialValue: access.status?.candidates ?? [])
    }

    var body: some View {
        MiraPage {
            Text("Accounts Mira can learn from")
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("mira.history.pool.title")
            Text("Mira looks at recent Reels from some of these accounts to spot patterns for your next idea.")
            ForEach(handles, id: \.self) { account in
                Text("@\(account)").font(.title3)
            }
            if let error { Text(error) }
        }
        .miraBottomAction {
            Button("Approve this list") {
                guard let version else { return }
                error = nil
                Task {
                    do {
                        if try await access.save(.approvePool(handles), version: version) { dismiss() }
                    } catch {
                        if case MiraHistoryService.Failure.changed = error {
                            handles = access.status?.candidates ?? []
                        }
                        self.error = error.localizedDescription
                    }
                }
            }
            .buttonStyle(MiraPrimaryStyle())
            .disabled(access.isSaving || handles.isEmpty || access.status?.poolPending != true)
            .accessibilityIdentifier("mira.history.pool.approve")
        }
        .onChange(of: access.status?.connectionVersion) { _, current in
            if current != version { dismiss() }
        }
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct MiraHistoryProfileSummary: View {
    @Environment(\.miraHistory) private var access

    var body: some View {
        Group {
            if let access, let status = access.status, status.available, status.decision == .allowed, !status.points.isEmpty {
                MiraHistorySummaryView(access: access)
            } else {
                MiraPage { Text("No summary yet").font(.title3) }
                    .navigationTitle("What works for you")
                    .navigationBarTitleDisplayMode(.inline)
            }
        }
        .toolbarVisibility(.visible, for: .navigationBar)
    }
}

private struct MiraHistorySummaryView: View {
    private struct Edit {
        let index: Int
        let revision: Int
        let point: MiraHistoryStatus.Point
    }

    let access: MiraHistoryAccess
    @State private var edit: Edit?
    @State private var draft = ""
    @State private var proposed: String?
    @State private var error: String?

    @Environment(\.dismiss) private var dismiss
    @State private var version: String?
    @State private var choosing = false

    init(access: MiraHistoryAccess) {
        self.access = access
        _version = State(initialValue: access.status?.connectionVersion)
    }

    var body: some View {
        MiraPage {
            Text(choosing && edit == nil ? "Which point would you like to change?" : "What works for you")
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("mira.history.summary")
            if let edit {
                editContent(edit)
            } else if let status = access.status, status.decision == .allowed {
                ForEach(status.points.indices, id: \.self) { index in
                    let point = status.points[index]
                    if choosing {
                        Button(point.text) {
                            error = nil
                            edit = Edit(index: index, revision: status.revision, point: point)
                        }
                        .font(.title3).buttonStyle(.bordered).controlSize(.large)
                        .accessibilityIdentifier("mira.history.change.\(index + 1)")
                    } else {
                        MiraFeedCard { pointContent(point, index: index) }
                    }
                }
            }
            if let error { Text(error) }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let edit {
                if let proposed {
                    Button("Save change") { save(edit, text: proposed) }
                        .buttonStyle(MiraPrimaryStyle())
                        .disabled(access.isSaving)
                        .accessibilityIdentifier("mira.history.saveChange")
                        .padding(.horizontal, 24).padding(.vertical, 12)
                        .background(MiraTheme.paper)
                } else {
                    MiraAskBar(
                        placeholder: "Ask Mira to use new words",
                        identifier: "mira.history.ask", language: access.language, draft: $draft,
                        onSend: review)
                }
            } else if !choosing, access.status?.points.isEmpty == false {
                Button("Ask Mira to change a point") { choosing = true }
                    .buttonStyle(MiraPrimaryStyle())
                    .accessibilityIdentifier("mira.history.chooseChange")
                    .padding(.horizontal, 24).padding(.vertical, 12)
                    .background(MiraTheme.paper)
            }
        }
        .onChange(of: access.status?.connectionVersion) { _, current in
            if current != version {
                clearEdit()
                dismiss()
            }
        }
        .onChange(of: access.status?.decision) { _, current in
            if current != .allowed {
                clearEdit()
                dismiss()
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if choosing {
                Button("Cancel", action: clearEdit)
                    .disabled(access.isSaving)
            }
        }
        .modifier(MiraInputScope())
    }

    @ViewBuilder private func pointContent(_ point: MiraHistoryStatus.Point, index: Int) -> some View {
        Text(point.text).font(.title3.weight(.semibold))
            .accessibilityIdentifier("mira.history.point.\(index + 1)")
        if let example = point.example {
            exampleContent(example, url: point.exampleURL)
                .accessibilityIdentifier("mira.history.example.\(index + 1)")
        }
    }

    @ViewBuilder private func exampleContent(_ example: String, url: URL?) -> some View {
        if let url, url.scheme == "https", let host = url.host,
            ["instagram.com", "www.instagram.com"].contains(host) {
            Link(destination: url) { Text(example).font(.body).underline() }
        } else {
            Text(example).foregroundStyle(MiraTheme.secondaryInk)
        }
    }

    @ViewBuilder private func editContent(_ edit: Edit) -> some View {
        MiraFeedCard {
            MiraSectionTitle(text: proposed == nil ? "Change this point" : "Review your change")
            if let proposed {
                Text(proposed).font(.title3)
                Button("Keep editing") { self.proposed = nil }
                    .buttonStyle(.bordered).controlSize(.large)
                    .disabled(access.isSaving)
            } else {
                pointContent(edit.point, index: edit.index)
                Text("Type or say the words Mira should use.")
            }
        }
    }

    private func review(_ text: String) {
        guard MiraBrandDocument.validLine(text) else {
            error = "Use one short sentence."
            return
        }
        error = nil
        proposed = text
    }

    private func save(_ edit: Edit, text: String) {
        guard let version else { return }
        error = nil
        Task {
            do {
                if try await access.save(.change(index: edit.index, text: text, revision: edit.revision), version: version) {
                    clearEdit()
                }
            } catch {
                if case MiraHistoryService.Failure.changed = error {
                    self.edit = nil
                    proposed = nil
                    draft = text
                    self.error = "This page changed. Choose a point again. Your words are here."
                    return
                }
                self.error = error.localizedDescription
            }
        }
    }

    private func clearEdit() {
        choosing = false
        edit = nil
        draft = ""
        proposed = nil
        error = nil
    }
}
