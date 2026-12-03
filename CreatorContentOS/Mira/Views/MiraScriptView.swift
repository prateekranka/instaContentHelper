import SwiftUI

private enum MiraScriptEditorMode: String, CaseIterable {
    case beats = "Beats"
    case fullText = "Full text"
}

private struct MiraScriptBeat: Identifiable, Equatable {
    let index: Int
    let label: String
    var text: String

    var id: Int { index }

    var estimatedSeconds: Int {
        let count = text.split(whereSeparator: \.isWhitespace).count
        guard count > 0 else { return 2 }
        return min(max(2, Int((Double(count) / 2.4).rounded())), 20)
    }

    static func beats(from script: MiraScript) -> [MiraScriptBeat] {
        let hook = script.hook.trimmingCharacters(in: .whitespacesAndNewlines)
        let spoken = script.spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        var remainder = spoken
        if !hook.isEmpty, spoken.lowercased().hasPrefix(hook.lowercased()) {
            remainder = String(spoken.dropFirst(hook.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let bodySentences = splitSentences(remainder)
        var result: [MiraScriptBeat] = []
        if !hook.isEmpty {
            result.append(MiraScriptBeat(index: 0, label: "Hook", text: hook))
        }
        if !bodySentences.isEmpty {
            let grouped = groupIntoBeats(bodySentences, maxBeats: 3)
            let labels: [String] = switch grouped.count {
            case 1: ["Body"]
            case 2: ["Setup", "Payoff"]
            default: ["Setup", "Action", "Payoff"]
            }
            for (offset, text) in grouped.enumerated() {
                result.append(MiraScriptBeat(index: result.count, label: labels[offset], text: text))
            }
        }
        if result.isEmpty {
            result.append(MiraScriptBeat(index: 0, label: "Hook", text: spoken))
        }
        return result
    }

    static func splitSentences(_ text: String) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var parts: [String] = []
        var current = ""
        for ch in trimmed {
            current.append(ch)
            if ch == "." || ch == "!" || ch == "?" || ch == "।" || ch == "\n" {
                let piece = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !piece.isEmpty { parts.append(piece) }
                current = ""
            }
        }
        let trailing = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trailing.isEmpty { parts.append(trailing) }
        return parts
    }

    private static func groupIntoBeats(_ sentences: [String], maxBeats: Int) -> [String] {
        guard sentences.count > maxBeats else { return sentences }
        let chunkSize = Int(ceil(Double(sentences.count) / Double(maxBeats)))
        return stride(from: 0, to: sentences.count, by: chunkSize).map {
            sentences[$0..<min($0 + chunkSize, sentences.count)].joined(separator: " ")
        }
    }
}

struct MiraScriptView: View {
    var store: MiraStore
    var projectID: UUID
    var onGenerate: MiraGenerateAction
    var onAsk: () -> Void
    @State private var editorMode: MiraScriptEditorMode = .beats
    @State private var beatDrafts: [MiraScriptBeat] = []
    @State private var lastSyncedScriptKey = ""

    var body: some View {
        if let project = store.project(projectID) {
            VStack(alignment: .leading, spacing: 24) {
                MiraSectionTitle(text: "Words you can comfortably say")
                if let script = project.script {
                    let activeBeats = beatDrafts.isEmpty ? MiraScriptBeat.beats(from: script) : beatDrafts
                    let scriptKey = "\(script.hook)\u{1F}\(script.spoken)"
                    HStack {
                        Text("\(script.language) · About \(script.durationSeconds) seconds")
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(activeBeats.count) \(activeBeats.count == 1 ? "beat" : "beats")")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(MiraTheme.secondaryInk)
                    }
                    Picker("Script view", selection: $editorMode) {
                        ForEach(MiraScriptEditorMode.allCases, id: \.self) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("mira.script.mode")

                    if editorMode == .beats {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(activeBeats) { beat in
                                MiraFeedCard {
                                    HStack {
                                        Text(beat.label)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(beat.index == 0 ? MiraTheme.paper : MiraTheme.ink)
                                            .padding(.horizontal, 10).padding(.vertical, 4)
                                            .background(beat.index == 0 ? MiraTheme.ink : MiraTheme.paper, in: Capsule())
                                        Spacer()
                                        Text("~\(beat.estimatedSeconds)s")
                                            .font(.caption.weight(.semibold).monospacedDigit())
                                            .foregroundStyle(MiraTheme.secondaryInk)
                                    }
                                    MiraTextInput(
                                        title: beat.label,
                                        text: beatBinding(at: beat.index, fallback: activeBeats, script: script),
                                        axis: .vertical
                                    )
                                    .frame(minHeight: 48, alignment: .topLeading)
                                    .accessibilityLabel("\(beat.label) beat")
                                    .accessibilityIdentifier("mira.script.beat.\(beat.index)")
                                }
                            }
                        }
                    } else {
                        MiraField(title: "Hook · spoken opening", text: field(\.hook))
                        MiraField(title: "Spoken script", text: field(\.spoken))
                    }
                    MiraField(title: "Caption", text: field(\.caption))
                    Picker("Script language", selection: field(\.language)) {
                        ForEach(MiraLanguage.allCases, id: \.self) { Text($0.rawValue).tag($0.rawValue) }
                    }
                    Text(
                        "Changing the language label keeps your words. Ask Mira to rewrite them in another language."
                    )
                    .font(.footnote)
                    Text("Spoken words stay separate from filming instructions.")
                        .font(.footnote)
                    Stepper(
                        "About \(script.durationSeconds) seconds",
                        value: field(\.durationSeconds), in: 5...90)
                    HStack {
                        Button("Shorter") {
                            onGenerate(
                                projectID, .reviseScript, "Make it shorter while keeping my meaning", nil, nil
                            )
                        }
                        Spacer()
                        Button("More conversational") {
                            onGenerate(
                                projectID, .reviseScript,
                                "Less motivational, more conversational and everyday", nil, nil)
                        }
                    }
                    Button("Change language or ask Mira", action: onAsk)
                    MiraInlineAction { mainAction(project) }
                    if project.storyboard == nil {
                        Text("Make shot list confirms this script revision as its source.").font(.footnote)
                    }
                    DisclosureGroup("Script history (\(project.scripts.count) revisions)") {
                        ForEach(project.scripts.reversed()) { version in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(version.hook).font(.headline)
                                Text(version.spoken)
                                if version.id != project.activeScriptID {
                                    Button("Restore this revision") {
                                        store.restoreScript(projectID, revisionID: version.id)
                                    }
                                }
                            }.padding(.vertical, 12)
                        }
                    }
                    .onAppear { syncBeatsIfNeeded(script: script, key: scriptKey) }
                    .onChange(of: scriptKey) { _, newKey in
                        syncBeatsIfNeeded(script: script, key: newKey)
                    }
                    .onChange(of: editorMode) { _, newMode in
                        if newMode == .beats {
                            beatDrafts = MiraScriptBeat.beats(from: script)
                            lastSyncedScriptKey = scriptKey
                        }
                    }
                } else {
                    MiraInlineAction { mainAction(project) }
                    Button("Write it myself") {
                        store.writeScriptManually(projectID)
                    }
                }
            }
        }
    }

    private func syncBeatsIfNeeded(script: MiraScript, key: String) {
        guard key != lastSyncedScriptKey || beatDrafts.isEmpty else { return }
        beatDrafts = MiraScriptBeat.beats(from: script)
        lastSyncedScriptKey = key
    }

    private func beatBinding(at index: Int, fallback: [MiraScriptBeat], script: MiraScript) -> Binding<String> {
        Binding(
            get: {
                let source = beatDrafts.isEmpty ? fallback : beatDrafts
                return source.indices.contains(index) ? source[index].text : ""
            },
            set: { newValue in
                if beatDrafts.isEmpty { beatDrafts = fallback }
                guard beatDrafts.indices.contains(index) else { return }
                beatDrafts[index].text = newValue
                let cleaned = beatDrafts
                    .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                let newHook = index == 0
                    ? newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                    : script.hook
                let newSpoken = cleaned.joined(separator: " ")
                let totalWords = newSpoken.split(whereSeparator: \.isWhitespace).count
                let estimated = min(max(5, Int((Double(totalWords) / 2.4).rounded())), 90)
                lastSyncedScriptKey = "\(newHook)\u{1F}\(newSpoken)"
                if index == 0, newHook != script.hook {
                    store.editScript(projectID, field: \.hook, value: newHook)
                }
                if newSpoken != script.spoken {
                    store.editScript(projectID, field: \.spoken, value: newSpoken)
                }
                if estimated != script.durationSeconds {
                    store.editScript(projectID, field: \.durationSeconds, value: estimated)
                }
            }
        )
    }

    @ViewBuilder func mainAction(_ project: MiraProject) -> some View {
        if let script = project.script {
            Button(project.storyboard == nil ? "Make shot list" : "Update shot list") {
                if project.storyboard == nil {
                    store.approveScript(projectID)
                } else if !project.isApproved {
                    store.navigate(.showWords(projectID))
                    return
                }
                onGenerate(projectID, .storyboard, "Use my current reviewed script", nil, nil)
            }.buttonStyle(MiraPrimaryStyle()).disabled(
                script.spoken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || store.requestState(project.job).pending)
        } else {
            Button("Draft hook, script and caption") { onGenerate(projectID, .script, "", nil, nil) }
                .buttonStyle(MiraPrimaryStyle()).disabled(store.requestState(project.job).pending)
        }
    }

    private func field<T>(_ path: WritableKeyPath<MiraScript, T>) -> Binding<T> where T: Equatable {
        let fallback = MiraScript(hook: "", spoken: "", caption: "", durationSeconds: 30, language: MiraLanguage.english.rawValue)
        let initial = (store.project(projectID)?.script ?? fallback)[keyPath: path]
        return Binding(
            get: { store.project(projectID)?.script?[keyPath: path] ?? initial },
            set: { store.editScript(projectID, field: path, value: $0) })
    }
}

struct MiraWordsView: View {
    var store: MiraStore
    var projectID: UUID
    var onEvent: (MiraWordsEvent) -> Void
    private let simplerRequest =
        "Make the words simpler and shorter. Use everyday words. Keep my meaning and my language."

    var body: some View {
        Group {
            if let project = store.project(projectID), let script = project.script {
                page(script, state: store.wordsState(project), step: store.taskStep(.words(projectID), in: project))
            }
        }
        .navigationTitle("Your words").navigationBarTitleDisplayMode(.inline)
        .onAppear { onEvent(.appeared) }
    }

    private func page(_ script: MiraScript, state: MiraWordsState, step: MiraTaskStep) -> some View {
        let beats = MiraScriptBeat.beats(from: script)
        return MiraPage {
            MiraTaskHeading(step: step)
            VStack(alignment: .leading, spacing: 12) {
                ForEach(beats) { beat in
                    MiraFeedCard {
                        HStack {
                            Text(beat.label)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(beat.index == 0 ? MiraTheme.paper : MiraTheme.ink)
                                .padding(.horizontal, 10).padding(.vertical, 4)
                                .background(beat.index == 0 ? MiraTheme.ink : MiraTheme.paper, in: Capsule())
                            Spacer()
                            Text("~\(beat.estimatedSeconds)s")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(MiraTheme.secondaryInk)
                        }
                        Text(beat.text)
                            .font(beat.index == 0 ? .title3.bold() : .body)
                    }
                }
            }
            Text("About \(script.durationSeconds) seconds").font(.body).monospacedDigit()
                .foregroundStyle(.secondary)
            requestContent(state)
            if case .reviewing = state {
                Button("Sounds like me") { onEvent(.approve) }.buttonStyle(MiraPrimaryStyle())
                    .accessibilityIdentifier("mira.words.approve")
            } else if case .ready = state {
                Button(MiraNextAction.reviewPlan.title) { onEvent(.reviewPlan) }.buttonStyle(MiraPrimaryStyle())
                    .accessibilityIdentifier("mira.words.start")
            }
            if canChange(state) {
                Button("Make it simpler") { onEvent(.send(simplerRequest)) }.buttonStyle(.bordered)
                    .controlSize(.large).accessibilityIdentifier("mira.words.simpler")
            }
            if case .changing(let note) = state {
                let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
                MiraTextInput(
                    title: "What should change?", text: Binding(get: { note }, set: { onEvent(.note($0)) }),
                    axis: .vertical
                ).lineLimit(2...4).font(.title3).accessibilityIdentifier("mira.words.note")
                MiraInlineAction { sendButton(state, text: text) }
                Button("Cancel") { onEvent(.cancelChange) }.buttonStyle(.bordered).controlSize(.large)
            } else if canChange(state) {
                Button("Change it") { onEvent(.change) }.buttonStyle(.bordered).controlSize(.large)
                    .accessibilityIdentifier("mira.words.change")
            }
        }.miraBottomAction(whileEditing: true) {
            if case .changing(let note) = state {
                sendButton(state, text: note.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
    }

    private func sendButton(_ state: MiraWordsState, text: String) -> some View {
        Button(state.nextAction?.title ?? "Send") { onEvent(.send(text)) }
            .buttonStyle(MiraPrimaryStyle()).disabled(text.isEmpty)
            .accessibilityIdentifier("mira.words.send")
    }

    @ViewBuilder private func requestContent(_ state: MiraWordsState) -> some View {
        switch state {
        case .waiting:
            Text("Waiting to start…").font(.title3.weight(.semibold))
                .accessibilityIdentifier("mira.words.waiting")
            Text("Mira starts this when your other ideas are done.").font(.body)
            stopButton("mira.words.waiting.stop")
        case .waitingToRetry:
            Text(MiraAIRequest.retryMessage).font(.title3.weight(.semibold))
            stopButton("mira.words.retryPhase.stop")
        case .writing(let operation):
            HStack(spacing: 12) {
                ProgressView()
                Text(operation == .reviseStoryboard ? "Updating your shots…" : "Mira is writing a new version…")
                    .font(.title3)
                    .accessibilityIdentifier("mira.words.working")
            }
            stopButton("mira.words.stop")
        case .reconnecting:
            Text("Mira has not heard back yet.").font(.body)
            Button("Check again") { onEvent(.reconnect) }.buttonStyle(.bordered).controlSize(.large)
            stopButton("mira.words.stop")
        case .stopping:
            ProgressView("Stopping…")
        case .proposal(let proposal):
            MiraSectionTitle(text: "Mira's new version")
            Text(proposal.hook).font(.title.bold())
            Text(proposal.spoken).font(.title3)
            Text("About \(proposal.durationSeconds) seconds").font(.body).monospacedDigit()
                .foregroundStyle(.secondary)
            Button(MiraNextAction.reviewProposal.title) { onEvent(.useProposal) }.buttonStyle(MiraPrimaryStyle())
                .accessibilityIdentifier("mira.words.use")
            keepButton("mira.words.keep")
        case .needsShots:
            Text("Mira needs to update the shots").font(.title3)
            Button(MiraNextAction.retryShots.title) { onEvent(.retry) }.buttonStyle(MiraPrimaryStyle())
                .accessibilityIdentifier("mira.words.shots.retry")
        case .retry(let job):
            Text(job.error ?? "Mira could not finish. Try again?").font(.title3)
            Button(MiraNextAction.retry.title) { onEvent(.retry) }.buttonStyle(MiraPrimaryStyle())
                .accessibilityIdentifier("mira.words.retry")
            keepButton("mira.words.failed.keep")
        case .opening, .applyingShots, .updatingShots:
            ProgressView()
        case .reviewing, .ready, .changing, .shotUpdateFailed:
            EmptyView()
        }
    }

    private func canChange(_ state: MiraWordsState) -> Bool {
        switch state {
        case .reviewing, .ready, .changing: true
        default: false
        }
    }

    private func stopButton(_ id: String) -> some View {
        Button(MiraNextAction.stop.title) { onEvent(.stop) }.buttonStyle(.bordered).controlSize(.large)
            .accessibilityIdentifier(id)
    }

    private func keepButton(_ id: String) -> some View {
        Button("Keep mine") { onEvent(.keepWords) }.buttonStyle(.bordered).controlSize(.large)
            .accessibilityIdentifier(id)
    }
}
