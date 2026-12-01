import AVFoundation
import SwiftUI

struct MiraBrandView<Library: View>: View {
    let store: MiraStore
    let onStart: () -> Void
    let onGenerate: () -> Void
    @ViewBuilder var library: Library

    var body: some View {
        switch store.brandInterview {
        case .answering(let answers):
            MiraBrandQuestion(
                answers: answers, language: store.document.profile.language, onEdit: { store.sendBrandInterview(.edit($0)) },
                onBack: { store.sendBrandInterview(.back) }, onNext: {
                    if answers.isLast { onGenerate() } else { store.sendBrandInterview(.next) }
                }, onCancel: { store.sendBrandInterview(.reset) }, next: store.brandInterview.nextAction)
            .id(answers.index)
        case .generating:
            MiraPage { ProgressView("Making your brand doc").accessibilityIdentifier("mira.brand.wait") }
        case .failed(_, _, let message):
            MiraPage {
                Text(message)
                Button(store.brandInterview.nextAction.title, action: onGenerate).buttonStyle(MiraPrimaryStyle())
                Button("Back to your answers") { store.sendBrandInterview(.back) }
                Button("Cancel interview") { store.sendBrandInterview(.reset) }.font(.subheadline)
            }
        case .idle:
            MiraPage {
                switch store.brandDocumentState {
                case .reviewing:
                    document
                case .empty, .confirmed:
                    aboutYou
                    document
                    library
                }
            }.miraBottomAction {
                if case .reviewing(let draft) = store.brandDocumentState {
                    Button(store.brandDocumentState.nextAction.title) { store.sendBrandDocument(.confirm) }
                        .buttonStyle(MiraPrimaryStyle())
                        .disabled(!draft.normalized().isValid)
                        .accessibilityIdentifier("mira.brand.confirm")
                }
            }
        }
    }

    private var aboutYou: some View {
        NavigationLink {
            MiraAboutYouView(store: store)
        } label: {
            MiraFeedCard {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("About you").font(.title2.weight(.semibold))
                        if let name = store.document.profile.name.nilIfBlank {
                            Text(name).font(.callout).foregroundStyle(MiraTheme.secondaryInk)
                        }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(MiraTheme.secondaryInk)
                        .accessibilityHidden(true)
                }
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("About you")
        .accessibilityValue(store.document.profile.name)
        .accessibilityIdentifier("mira.brand.aboutYou")
    }

    @ViewBuilder private var document: some View {
        switch store.brandDocumentState {
        case .empty:
            MiraFeedCard {
                MiraSectionTitle(text: "Brand doc")
                Text("Answer six questions\nThen review what Mira writes")
                Button(store.brandDocumentState.nextAction.title, action: onStart)
                    .buttonStyle(MiraPrimaryStyle())
                    .accessibilityIdentifier("mira.brand.start")
            }
        case .reviewing(let draft):
            MiraSectionTitle(text: "Brand doc")
            editor(draft)
            Button("Cancel") { store.sendBrandDocument(.read(store.document.brandDoc)) }
        case .confirmed(let saved):
            MiraSectionTitle(text: "Brand doc")
            VStack(alignment: .leading, spacing: 12) {
                group("What you post", saved.pillars)
                group("How you sound", [saved.tone])
                group("Who watches", [saved.audience])
                group("What you do", saved.dos)
                group("What you avoid", saved.donts)
                group("Your goals", saved.goals)
            }.accessibilityIdentifier("mira.brand.saved")
            Button(store.brandDocumentState.nextAction.title) { store.sendBrandDocument(.edit) }
                .buttonStyle(.bordered)
        }
    }

    private func group(_ title: String, _ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            ForEach(items.indices, id: \.self) { Text(items[$0]) }
        }
    }

    @ViewBuilder private func editor(_ draft: MiraBrandDocument) -> some View {
        list("What you post", id: "pillars", path: \.pillars, draft: draft, count: 3...5)
        MiraField(title: "How you sound", text: field(\.tone, in: draft))
            .accessibilityIdentifier("mira.brand.tone")
        MiraField(title: "Who watches", text: field(\.audience, in: draft))
            .accessibilityIdentifier("mira.brand.audience")
        list("What you do", id: "dos", path: \.dos, draft: draft, count: 0...6)
        list("What you avoid", id: "donts", path: \.donts, draft: draft, count: 0...6)
        list("Your goals", id: "goals", path: \.goals, draft: draft, count: 1...3)
        if !draft.normalized().isValid {
            Text("Fill each item with one short line. Use a different topic for each item under What you post.")
                .font(.callout)
        }
    }

    private func field(_ path: WritableKeyPath<MiraBrandDocument, String>, in draft: MiraBrandDocument) -> Binding<String> {
        Binding(get: { draft[keyPath: path] }, set: { value in
            guard case .reviewing(var current) = store.brandDocumentState else { return }
            current[keyPath: path] = value
            store.sendBrandDocument(.change(current))
        })
    }

    private func list(
        _ title: String, id: String, path: WritableKeyPath<MiraBrandDocument, [String]>,
        draft: MiraBrandDocument, count: ClosedRange<Int>
    ) -> some View {
        let items = draft[keyPath: path]
        return VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            ForEach(items.indices, id: \.self) { index in
                HStack {
                    MiraTextInput(title: "\(title) \(index + 1)", text: Binding(
                        get: { items[index] },
                        set: { value in
                            updateList(path) { if $0.indices.contains(index) { $0[index] = value } }
                        }))
                    .accessibilityIdentifier("mira.brand.\(id).\(index + 1)")
                    if items.count > count.lowerBound {
                        Button {
                            updateList(path) { if $0.indices.contains(index) { $0.remove(at: index) } }
                        } label: { Image(systemName: "minus.circle") }
                            .accessibilityLabel("Remove \(title) item \(index + 1)")
                    }
                }
            }
            if items.count < count.upperBound {
                Button("Add item") { updateList(path) { $0.append("") } }
                    .accessibilityLabel("Add item to \(title)")
            }
        }
    }

    private func updateList(
        _ path: WritableKeyPath<MiraBrandDocument, [String]>, _ change: (inout [String]) -> Void
    ) {
        guard case .reviewing(var current) = store.brandDocumentState else { return }
        change(&current[keyPath: path])
        store.sendBrandDocument(.change(current))
    }
}

private struct MiraBrandQuestion: View {
    let answers: MiraInterviewAnswers
    let language: MiraLanguage
    let onEdit: (String) -> Void
    let onBack: () -> Void
    let onNext: () -> Void
    let onCancel: () -> Void
    let next: MiraNextAction
    @Environment(MiraDependencies.self) private var dependencies
    @Environment(\.scenePhase) private var scenePhase
    @State private var speech: (any MiraSpeechInputService)?
    @State private var typedBase = ""

    var body: some View {
        MiraPage {
            Text("Question \(answers.index + 1) of \(MiraInterviewAnswers.questions.count)")
                .font(.subheadline)
                .accessibilityIdentifier("mira.brand.questionNumber")
            Text(MiraInterviewAnswers.questions[answers.index])
                .font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("mira.brand.question")
            HStack(alignment: .top, spacing: 12) {
                MiraTextInput(title: "Your answer", text: Binding(get: { answers.answer }, set: { onEdit($0) }), axis: .vertical)
                    .lineLimit(3...7).font(.title3).accessibilityIdentifier("mira.brand.answer")
                if let speech {
                    MiraVoiceButton(speech: speech, locale: language == .english ? "en-IN" : "hi-IN", compact: true) {
                        typedBase = answers.answer
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("mira.brand.mic")
                }
            }
            .onAppear { if speech == nil { speech = dependencies.makeSpeechInput() } }
            .onDisappear { speech?.stop() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { speech?.refreshPermissions() }
                else { speech?.stop() }
            }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in
                speech?.stop()
            }
            .onChange(of: speech?.transcript ?? "") { _, spoken in
                guard !spoken.isEmpty else { return }
                onEdit([typedBase, spoken].filter { !$0.isEmpty }.joined(separator: " "))
            }
            if let message = speech?.state.message { Text(message).accessibilityAddTraits(.updatesFrequently) }
            if answers.index > 0 {
                Button("Back") {
                    speech?.stop()
                    onBack()
                }.accessibilityIdentifier("mira.brand.back")
            }
            Button("Cancel interview", action: onCancel).font(.subheadline)
        }.miraBottomAction {
            Button(next.title) {
                speech?.stop()
                onNext()
            }
            .buttonStyle(MiraPrimaryStyle())
            .disabled(!answers.canAdvance || speech?.state.isRecording == true)
            .accessibilityIdentifier("mira.brand.next")
        }
    }
}

@Observable @MainActor
final class MiraReelActionState {
    struct ArchiveNotice: Identifiable {
        let id = UUID()
        let reels: [UUID]
    }

    var deletion: [UUID]?
    var isDeleting = false
    var notice: ArchiveNotice?

    func requestDeletion(_ reels: [UUID]) {
        guard !isDeleting, !reels.isEmpty else { return }
        deletion = reels
    }

    func setArchived(_ reels: [UUID], to archived: Bool, store: MiraStore) {
        guard !isDeleting else { return }
        let changed = store.setArchived(reels, to: archived)
        if archived, !changed.isEmpty {
            notice = ArchiveNotice(reels: changed)
        }
    }

    func undoArchive(store: MiraStore) {
        guard !isDeleting, let notice else { return }
        _ = store.setArchived(notice.reels, to: false)
        self.notice = nil
    }
}

extension View {
    func miraReelActions(
        id: UUID, archived: Bool, store: MiraStore, actions: MiraReelActionState
    ) -> some View {
        let archiveTitle = archived ? "Unarchive" : "Archive"
        let archiveIcon = archived ? "tray.and.arrow.up" : "archivebox"
        let changeArchive = { actions.setArchived([id], to: !archived, store: store) }
        let requestDeletion = { actions.requestDeletion([id]) }
        return self
            .swipeActions(edge: .leading) {
                Button(action: changeArchive) { Label(archiveTitle, systemImage: archiveIcon) }
                    .tint(MiraTheme.secondaryInk)
            }
            .swipeActions(edge: .trailing) {
                Button(action: requestDeletion) { Label("Delete", systemImage: "trash") }
                    .tint(MiraTheme.ink)
            }
            .contextMenu {
                Button(action: changeArchive) { Label(archiveTitle, systemImage: archiveIcon) }
                Button(role: .destructive, action: requestDeletion) { Label("Delete", systemImage: "trash") }
            }
            .accessibilityAction(named: Text(archiveTitle), changeArchive)
            .accessibilityAction(named: Text("Delete"), requestDeletion)
    }

    func miraReelActionFeedback(
        store: MiraStore, actions: MiraReelActionState, onDelete: @escaping @MainActor ([UUID]) async -> Void
    ) -> some View {
        modifier(MiraReelActionFeedback(store: store, actions: actions, onDelete: onDelete))
    }
}

private struct MiraReelActionFeedback: ViewModifier {
    let store: MiraStore
    let actions: MiraReelActionState
    let onDelete: @MainActor ([UUID]) async -> Void

    func body(content: Content) -> some View {
        content
            .alert(
                deletionTitle,
                isPresented: Binding(get: { actions.deletion != nil }, set: { if !$0 { actions.deletion = nil } }),
                presenting: actions.deletion
            ) { ids in
                Button("Delete", role: .destructive) {
                    actions.deletion = nil
                    actions.isDeleting = true
                    Task {
                        defer { actions.isDeleting = false }
                        await onDelete(ids)
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("You can't undo this")
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let notice = actions.notice {
                    HStack(spacing: 16) {
                        Text(notice.reels.count == 1 ? "Reel archived" : "\(notice.reels.count) Reels archived")
                            .accessibilityAddTraits(.updatesFrequently)
                        Spacer()
                        Button("Undo") { actions.undoArchive(store: store) }
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                            .disabled(actions.isDeleting)
                            .accessibilityIdentifier("mira.reels.undo")
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 8)
                    .background(MiraTheme.surface)
                }
            }
            .task(id: actions.notice?.id) {
                guard let notice = actions.notice else { return }
                do {
                    try await Task.sleep(for: .seconds(6))
                    if actions.notice?.id == notice.id { actions.notice = nil }
                } catch {}
            }
    }

    private var deletionTitle: String {
        let count = actions.deletion?.count ?? 0
        return count == 1 ? "Delete this Reel?" : "Delete these \(count) Reels?"
    }
}

struct MiraReelLibraryView: View {
    let store: MiraStore
    let onOpen: (UUID) -> Void
    let onDelete: @MainActor ([UUID]) async -> Void
    var inProgressOnly = false

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicType
    @State private var actions = MiraReelActionState()
    @State private var archived = false
    @State private var selecting = false
    @State private var selection: Set<UUID> = []

    private var projects: [MiraProject] {
        let eligible: Set<UUID>?
        if inProgressOnly && !archived {
            if case .continuing(let reels, _) = store.homeFeed { eligible = Set(reels.map(\.id)) }
            else { eligible = [] }
        } else {
            eligible = nil
        }
        return store.document.projects.filter {
            $0.archived == archived && (eligible?.contains($0.id) ?? true)
        }.sorted { $0.updatedAt > $1.updatedAt }
    }

    var body: some View {
        let projects = projects
        let selected = projects.map(\.id).filter { selection.contains($0) }
        List {
            Toggle("Archived", isOn: $archived)
                .accessibilityIdentifier("mira.reels.archived")
            if projects.isEmpty {
                Text(archived ? "No archived Reels" : "No Reels yet")
                    .foregroundStyle(MiraTheme.secondaryInk)
            }
            ForEach(projects) { project in
                if selecting {
                    reelButton(project)
                } else {
                    reelButton(project)
                        .miraReelActions(id: project.id, archived: project.archived, store: store, actions: actions)
                }
            }
            .listRowBackground(MiraTheme.surface)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(MiraTheme.paper)
        .foregroundStyle(MiraTheme.ink)
        .disabled(actions.isDeleting)
        .navigationTitle("All Reels")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(selecting ? "Cancel" : "Close") {
                    if selecting { endSelection() } else { dismiss() }
                }
                .disabled(actions.isDeleting)
            }
            ToolbarItem(placement: .primaryAction) {
                Button(selecting ? "Done" : "Select") {
                    if selecting { endSelection() } else { selecting = true }
                }
                .disabled(actions.isDeleting || (!selecting && projects.isEmpty))
                .accessibilityIdentifier("mira.reels.select")
            }
        }
        .onChange(of: archived) { selection.removeAll() }
        .miraBottomAction {
            if selecting { selectionActions(selected) }
        }
        .miraReelActionFeedback(store: store, actions: actions) { ids in
            await onDelete(ids)
            selection.formIntersection(store.document.projects.map(\.id))
        }
        .alert("Mira", isPresented: Binding(
            get: { store.library.alert != nil }, set: { if !$0 { store.dismissError() } }
        )) {
            Button("OK") { store.dismissError() }
        } message: {
            Text(store.library.alert ?? "")
        }
        .interactiveDismissDisabled(actions.isDeleting)
    }

    private func reelButton(_ project: MiraProject) -> some View {
        let isSelected = selecting && selection.contains(project.id)
        return Button {
            if selecting {
                if isSelected { selection.remove(project.id) } else { selection.insert(project.id) }
            } else {
                onOpen(project.id)
            }
        } label: {
            HStack(spacing: 12) {
                if selecting {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title2)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(project.title).font(.headline)
                    Text("\(project.stage.title) · \(project.nextAction)")
                        .font(.callout).foregroundStyle(MiraTheme.secondaryInk)
                    if project.isDemo { Text("Demo example").font(.caption) }
                }
                Spacer(minLength: 0)
                if !selecting {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(MiraTheme.secondaryInk)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(project.title)
        .accessibilityValue("\(project.stage.title) · \(project.nextAction)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("mira.reels.row.\(project.id.uuidString)")
    }

    private func selectionActions(_ ids: [UUID]) -> some View {
        let layout = dynamicType.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))
        let archiveTitle = archived ? "Unarchive" : "Archive"
        return layout {
            Button("\(archiveTitle) (\(ids.count))") {
                actions.setArchived(ids, to: !archived, store: store)
                selection.subtract(ids)
            }
            .buttonStyle(MiraPrimaryStyle())
            .accessibilityIdentifier("mira.reels.archive")
            Button("Delete (\(ids.count))", role: .destructive) { actions.requestDeletion(ids) }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityIdentifier("mira.reels.delete")
        }
        .disabled(ids.isEmpty || actions.isDeleting)
    }

    private func endSelection() {
        selecting = false
        selection.removeAll()
    }
}
