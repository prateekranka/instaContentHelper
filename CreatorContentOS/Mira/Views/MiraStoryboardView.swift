import SwiftUI

struct MiraPictureUnavailableAction: Sendable {
    private let handler: @MainActor @Sendable (UUID, UUID, UUID, URL) -> Void

    init(_ handler: @escaping @MainActor @Sendable (UUID, UUID, UUID, URL) -> Void = { _, _, _, _ in }) {
        self.handler = handler
    }

    @MainActor func callAsFunction(_ projectID: UUID, _ boardID: UUID, _ shotID: UUID, _ url: URL) {
        handler(projectID, boardID, shotID, url)
    }
}

extension EnvironmentValues {
    @Entry var miraPictureUnavailable = MiraPictureUnavailableAction()
}

struct MiraStoryboardView: View {
    var store: MiraStore
    var projectID: UUID
    var tab: MiraMainTab
    var onUpdate: () -> Void
    @Environment(MiraDependencies.self) private var dependencies
    var body: some View {
        if let project = store.project(projectID), let board = project.storyboard {
            VStack(alignment: .leading, spacing: 20) {
                MiraSectionTitle(text: "Your filming plan")
                MiraGhostReelPreview(
                    reel: MiraGhostReel(project: project, board: board, store: store, media: dependencies.reelMedia),
                    placement: .shots)
                    .id(board.id)
                let shotCount = board.shots.count == 1 ? "1 shot" : "\(board.shots.count) shots"
                Text("About \(board.shots.reduce(0) { $0 + $1.editedSeconds }) seconds edited · \(shotCount)")
                    .font(.headline)
                let locations = details(board.shots.map(\.location))
                let props = details(board.shots.map(\.props))
                MiraShotRow(title: "Where", icon: "location", value: locations.isEmpty ? project.constraints.location : locations)
                MiraShotRow(title: "What to bring", icon: "bag", value: props.isEmpty ? project.constraints.equipment : props)
                MiraShotRow(title: "Audio", icon: "mic", value: audio(board.shots))
                if project.shotsNeedUpdate {
                    Text("Mira needs to update the shots").font(.headline)
                }
                if !project.canFilm && tab != .home {
                    MiraInlineAction { mainAction(project) }
                }
                ForEach(Array(board.shots.enumerated()), id: \.element.id) { index, shot in
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Shot \(index + 1)").font(.largeTitle.bold())
                            .accessibilityAddTraits(.isHeader)
                        MiraShotPicture(
                            shot: shot, number: index + 1,
                            picture: store.picture(in: project, boardID: board.id, shotID: shot.id),
                            source: (project.id, board.id))
                        Text(shot.purpose).font(.title3.weight(.semibold))
                        if project.needsReview.contains(shot.id) {
                            Text("Changed shot · review before filming").font(.headline)
                        }
                        if project.filmed.contains(shot.id) {
                            Label("Filmed by you", systemImage: "checkmark.circle").font(.headline)
                        }
                        Text(shot.action).font(.title3)
                        if !shot.words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            MiraShotRow(title: shot.voiceover ? "Voiceover" : "Words to say", icon: "mic", value: shot.words)
                            if shot.voiceover {
                                Text("Record these words separately.").font(.title3)
                            }
                        }
                        Text("About \(shot.editedSeconds) seconds in your Reel.")
                            .font(.title3)
                        Text("Record for about \(shot.recordingSeconds) seconds.")
                            .font(.title3)
                        DisclosureGroup("Filming details") {
                            VStack(alignment: .leading, spacing: 12) {
                                MiraShotRow(title: "Phone position", icon: "iphone", value: shot.placement)
                                MiraShotRow(title: "Distance", icon: "ruler", value: shot.distance)
                                MiraShotRow(title: "Framing", icon: "viewfinder", value: shot.framing)
                                MiraShotRow(title: "On-screen text", icon: "textformat", value: shot.onScreenText)
                                MiraShotRow(title: "Where", icon: "location", value: shot.location)
                                MiraShotRow(title: "What you need", icon: "bag", value: shot.props)
                                if !shot.simplerAlternative.isEmpty {
                                    Text("Simpler option: \(shot.simplerAlternative)").font(.title3)
                                }
                            }
                            .padding(.top, 8)
                        }
                        .font(.title3.bold())
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.background, in: RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.primary.opacity(0.18)))
                    .foregroundStyle(.primary)
                }
                if !board.mappings.isEmpty {
                    MiraSectionTitle(text: "Brand requirements included in the plan")
                    ForEach(project.brief.requirements) { requirement in
                        let mapping = board.mappings.first { $0.requirementID == requirement.id }
                        Text("\(requirement.kind): \(requirement.value)").font(.headline)
                        if let mapping {
                            if !mapping.scriptExcerpt.isEmpty { Text("Script: \(mapping.scriptExcerpt)") }
                            Text(
                                "Shots: \(mapping.shotIDs.compactMap{id in board.shots.firstIndex{$0.id==id}.map{String($0+1)}}.joined(separator:", "))"
                            )
                        } else {
                            Text("Not mapped · needs review")
                        }
                    }
                } else if case .confirmed = project.briefState {
                    Text("Brand requirements confirmed").font(.headline)
                }
                if project.canFilm {
                    if tab != .home { MiraInlineAction { mainAction(project) } }
                    NavigationLink(value: MiraRoute.done(projectID)) {
                        Text(MiraNextAction.prepareClips.title)
                    }.buttonStyle(.bordered)
                }
            }
        }
    }

    @ViewBuilder func mainAction(_ project: MiraProject) -> some View {
        if project.shotsNeedUpdate {
            Button("Update shot list", action: onUpdate).buttonStyle(MiraPrimaryStyle())
                .disabled(project.isApproved && store.requestState(project.job).pending)
        } else if !project.isApproved {
            NavigationLink(value: MiraRoute.words(projectID)) {
                Text("Approve your words").frame(maxWidth: .infinity, minHeight: 52)
            }.buttonStyle(MiraPrimaryStyle()).accessibilityIdentifier("mira.shots.approve")
        } else if project.canFilm {
            let step = store.taskStep(.editor(projectID), in: project, tab: tab)
            NavigationLink(value: MiraRoute.shooting(projectID)) {
                Text(step.nextAction.title)
            }.buttonStyle(MiraPrimaryStyle())
                .accessibilityIdentifier("mira.shots.film")
        }
    }

    private func details(_ values: [String]) -> String {
        var seen: Set<String> = []
        return values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .joined(separator: " · ")
    }

    private func audio(_ shots: [MiraShot]) -> String {
        let spoken = shots.filter { !$0.words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if spoken.isEmpty { return "No words to record." }
        if !spoken.contains(where: { $0.voiceover }) { return "Speak while you film." }
        if spoken.allSatisfy({ $0.voiceover }) { return "Record the voiceover separately." }
        return "Speak while you film. Record marked voiceovers separately."
    }
}
private struct MiraShotRow: View {
    let title: String
    let icon: String
    let value: String

    var body: some View {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: icon).accessibilityHidden(true)
                    Text(title)
                }.font(.title3.bold())
                Text(trimmed).font(.title3)
            }
        }
    }
}
struct MiraShotDetails: View {
    var shot: MiraShot
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Phone position").font(.headline)
            Text(shot.placement)
            if !shot.distance.isEmpty {
                Text("Distance").font(.headline)
                Text(shot.distance)
            }
            if !shot.framing.isEmpty {
                Text("Framing").font(.headline)
                Text(shot.framing)
            }
            Text("What to do").font(.headline)
            Text(shot.action)
            if !shot.words.isEmpty {
                Text(shot.voiceover ? "Voiceover · record separately" : "Say to camera").font(.headline)
                Text(shot.words).textSelection(.enabled)
            }
            if !shot.onScreenText.isEmpty {
                Text("On-screen text").font(.headline)
                Text(shot.onScreenText)
            }
            if !shot.simplerAlternative.isEmpty {
                Text("Simpler option").font(.headline)
                Text(shot.simplerAlternative)
            }
        }.padding(.vertical, 16)
    }
}
struct MiraShootingView: View {
    var store: MiraStore
    var projectID: UUID
    var tab: MiraMainTab
    var media: MiraReelMedia
    var onAsk: (UUID) -> Void
    var onDone: (Bool) -> Void
    var onWords: () -> Void
    @State private var openedCamera = false
    @State private var showingCamera = false
    @State private var cameraIndex = 0
    @State private var recoveredPhoto: MiraPendingCameraPhoto?
    @State private var photoCopyFailed = false
    @State private var cameraFinished = false

    var body: some View {
        let currentProject = store.project(projectID)
        let gateState: Int = if let currentProject, !currentProject.isApproved {
            0
        } else if let currentProject, !currentProject.canFilm {
            1
        } else {
            2
        }
        MiraPage {
            if let project = currentProject, !project.isApproved {
                MiraApproveFirst(onWords: onWords)
            } else if let project = currentProject, !project.canFilm {
                MiraUpdateShots(onWords: onWords)
            } else if let project = currentProject, let board = project.storyboard,
                !board.shots.isEmpty
            {
                let index = min(max(0, project.shotIndex), board.shots.count - 1)
                let shot = board.shots[index]
                let step = store.taskStep(.filming(projectID), in: project)
                MiraTaskHeading(step: step)
                if MiraCameraCapture.showsCamera, project.deliveryRecord.post == nil {
                    Button("Film with Mira") { openCamera(at: index) }
                        .buttonStyle(.bordered)
                }
                Text("Shot \(index+1) of \(board.shots.count)").font(.title2)
                Text("\(board.shots.filter{project.filmed.contains($0.id)}.count) filmed by you").font(
                    .callout)
                MiraShotPicture(
                    shot: shot, number: index + 1,
                    picture: store.picture(in: project, boardID: board.id, shotID: shot.id),
                    source: (project.id, board.id))
                let hasSpokenLine = !shot.voiceover && !shot.words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                Text(hasSpokenLine
                    ? (index == 0 ? "Say your opening line" : (index == board.shots.count - 1 ? "Say your last line" : "Say the next part"))
                    : (shot.voiceover ? "Film this shot (add voiceover later)" : shot.purpose))
                    .font(.title.bold())
                Text("Film for about \(shot.recordingSeconds) seconds").monospacedDigit()
                MiraShotDetails(shot: shot)
                if project.needsReview.contains(shot.id) {
                    Text("This shot changed. Check these instructions before filming again.").font(.headline)
                }
                let mark = Button(
                    project.filmed.contains(shot.id)
                        ? "Mark not filmed"
                        : (project.needsReview.contains(shot.id) ? "Reviewed and filmed" : MiraNextAction.markFilmed.title)
                ) {
                    store.toggleFilmed(projectID, shotID: shot.id)
                }
                if project.stage == .complete {
                    mark.buttonStyle(.bordered)
                } else {
                    mark.buttonStyle(MiraPrimaryStyle())
                }
                HStack {
                    Button("Previous") { move(max(0, index - 1)) }.disabled(index == 0)
                    Spacer()
                    Button("Next") { move(min(board.shots.count - 1, index + 1)) }.disabled(
                        index == board.shots.count - 1)
                }.buttonStyle(.bordered)
                Button("Make this easier") { onAsk(shot.id) }
                Text(MiraCameraCapture.showsCamera
                    ? "Use your camera, then add your clips from Photos."
                    : "Mira does not record or analyse footage. Filmed is progress you report yourself.")
                    .font(
                        .footnote
                    ).foregroundStyle(.secondary)
                if project.stage == .complete {
                    Button(step.nextAction.title) { onDone(photoCopyFailed) }.buttonStyle(MiraPrimaryStyle())
                        .accessibilityIdentifier("mira.filming.finish")
                }
            } else {
                Text("Make a shot list before filming.")
            }
        }
        .id(gateState)
        .navigationTitle("Filming").navigationBarTitleDisplayMode(.inline)
            .toolbarVisibility(MiraCameraCapture.showsCamera ? .hidden : .automatic, for: .tabBar)
            .onAppear {
                store.startFilming(projectID, tab: tab)
                guard !openedCamera, MiraCameraCapture.showsCamera,
                    let project = store.project(projectID), project.canFilm,
                    project.stage != .complete || project.delivery?.pendingCameraPhoto != nil,
                    project.deliveryRecord.post == nil, let board = project.storyboard, !board.shots.isEmpty
                else { return }
                openCamera(at: min(max(0, project.shotIndex), board.shots.count - 1))
            }
            .fullScreenCover(isPresented: $showingCamera, onDismiss: cameraDismissed) {
                if let pending = recoveredPhoto, let project = store.project(projectID),
                    let clip = project.delivery?.clips.first(where: { $0.id == pending.clipID }) {
                    MiraCameraPhotosView(
                        clip: clip, media: media, store: store, projectID: projectID,
                        title: recoveryTitle(pending, in: project), recovering: true, onDone: advanceCamera
                    )
                } else if let project = store.project(projectID), project.canFilm,
                    let board = project.storyboard, board.shots.indices.contains(cameraIndex) {
                    let shot = board.shots[cameraIndex]
                    let cameraLanguage = project.script.flatMap { MiraLanguage(rawValue: $0.language) } ?? store.document.profile.language
                    MiraCameraView(
                        shot: shot, index: cameraIndex, total: board.shots.count, language: cameraLanguage,
                        projectID: projectID, boardID: board.id, store: store, media: media,
                        photoCopyFailed: photoCopyFailed,
                        onClose: { showingCamera = false }, onAdvance: advanceCamera
                    )
                    .id([board.id, shot.id])
                } else {
                    MiraPage {
                        Text("The filming plan changed.")
                        Button("Back to filming plan") { showingCamera = false }.buttonStyle(MiraPrimaryStyle())
                    }
                }
            }
    }

    private func openCamera(at index: Int) {
        openedCamera = true
        recoveredPhoto = store.project(projectID)?.delivery?.pendingCameraPhoto
        cameraIndex = index
        showingCamera = true
    }

    private func recoveryTitle(_ pending: MiraPendingCameraPhoto, in project: MiraProject) -> String {
        guard let board = project.storyboards.first(where: { $0.id == pending.boardID }),
            let index = board.shots.firstIndex(where: { $0.id == pending.shotID }) else { return "Your saved clip" }
        return "Shot \(index + 1) of \(board.shots.count)"
    }

    private func advanceCamera(photoCopyFailed: Bool) {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        self.photoCopyFailed = photoCopyFailed
        recoveredPhoto = nil
        guard let project = store.project(projectID) else {
            showingCamera = false
            return
        }
        guard project.stage != .complete else {
            cameraFinished = true
            showingCamera = false
            return
        }
        cameraIndex = project.shotIndex
    }

    private func cameraDismissed() {
        if cameraFinished {
            cameraFinished = false
            onDone(photoCopyFailed)
        }
    }

    private func move(_ index: Int) {
        store.moveShot(projectID, to: index)
    }
}

struct MiraApproveFirst: View {
    var onWords: () -> Void
    var body: some View {
        Text("Your words changed. Approve them first.").font(.title2.bold())
            .accessibilityIdentifier("mira.approveFirst.message")
        Button("Approve your words", action: onWords).buttonStyle(MiraPrimaryStyle())
            .accessibilityIdentifier("mira.approveFirst.words")
    }
}

struct MiraUpdateShots: View {
    var onWords: () -> Void
    var body: some View {
        Text("Mira needs to update the shots").font(.title2.bold())
        Button("Update shot list", action: onWords).buttonStyle(MiraPrimaryStyle())
    }
}

struct MiraShotPicture: View {
    let shot: MiraShot
    let number: Int
    var showSeconds = false
    var picture: MiraShotPictureState? = nil
    var source: (project: UUID, board: UUID)? = nil
    @Environment(\.miraPictureUnavailable) private var pictureUnavailable
    @ScaledMetric(relativeTo: .body) private var thumbnailWidth = 49.0

    var body: some View {
        let width = showSeconds ? min(thumbnailWidth, 68) : 88
        VStack(spacing: 5) {
            Group {
                switch picture {
                case .ready(let url, _):
                    AsyncImage(url: url) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().scaledToFit()
                                .accessibilityLabel("AI picture for shot \(number)")
                        case .failure:
                            drawing.onAppear {
                                if let source { pictureUnavailable(source.project, source.board, shot.id, url) }
                            }
                        default: drawing
                        }
                    }
                    .id(url)
                case .pending, .refreshing, .failed, nil: drawing
                }
            }
            .frame(width: width, height: width * 1.5)
            .clipShape(.rect(cornerRadius: 8))
            if showSeconds { Text("\(shot.editedSeconds)s").font(.body.monospacedDigit()) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Shot \(number), \(shot.pictureType.label), \(shot.editedSeconds) seconds")
        .accessibilityAddTraits(.isImage)
        .accessibilityIdentifier("mira.shot.picture.\(number)")
    }

    var drawing: some View {
        Canvas { context, size in
                let rect = CGRect(origin: .zero, size: size)
                let phone = Path(roundedRect: rect.insetBy(dx: 1.5, dy: 1.5), cornerRadius: size.width * 0.17)
                context.fill(phone, with: .color(MiraTheme.paper))
                context.stroke(phone, with: .color(MiraTheme.ink), lineWidth: 2)
                let lens = CGRect(x: size.width * 0.44, y: size.height * 0.08,
                                  width: size.width * 0.12, height: 2)
                context.fill(Path(roundedRect: lens, cornerRadius: 1), with: .color(MiraTheme.ink))
                let screen = CGRect(x: size.width * 0.14, y: size.height * 0.17,
                                    width: size.width * 0.72, height: size.height * 0.73)
                context.clip(to: Path(roundedRect: screen, cornerRadius: 4))
                let transform = CGAffineTransform(a: screen.width / 100, b: 0, c: 0, d: screen.height / 140,
                                                  tx: screen.minX, ty: screen.minY)
                context.stroke(figure.applying(transform), with: .color(MiraTheme.ink),
                               style: StrokeStyle(lineWidth: max(1.7, size.width * 0.035),
                                                  lineCap: .round, lineJoin: .round))
        }
        .accessibilityLabel("Drawn frame for shot \(number)")
        .accessibilityAddTraits(.isImage)
    }

    private var figure: Path {
        Path { path in
            func oval(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
                path.addEllipse(in: CGRect(x: x, y: y, width: w, height: h))
            }
            func line(_ points: CGPoint...) {
                path.move(to: points[0])
                for point in points.dropFirst() { path.addLine(to: point) }
            }
            func shoulders(_ y: CGFloat, _ bottom: CGFloat) {
                path.move(to: CGPoint(x: 17, y: bottom))
                path.addQuadCurve(to: CGPoint(x: 50, y: y), control: CGPoint(x: 18, y: y))
                path.addQuadCurve(to: CGPoint(x: 83, y: bottom), control: CGPoint(x: 82, y: y))
            }
            switch shot.pictureType {
            case .face:
                oval(14, 20, 72, 92)
                line(CGPoint(x: 33, y: 54), CGPoint(x: 39, y: 54))
                line(CGPoint(x: 61, y: 54), CGPoint(x: 67, y: 54))
                path.move(to: CGPoint(x: 38, y: 79))
                path.addQuadCurve(to: CGPoint(x: 62, y: 79), control: CGPoint(x: 50, y: 94))
            case .headShoulders:
                oval(28, 15, 44, 55)
                shoulders(78, 137)
            case .halfBody:
                oval(34, 10, 32, 39)
                shoulders(57, 115)
                line(CGPoint(x: 31, y: 90), CGPoint(x: 31, y: 120), CGPoint(x: 69, y: 120), CGPoint(x: 69, y: 90))
            case .fullBody:
                oval(39, 7, 22, 26)
                line(CGPoint(x: 50, y: 36), CGPoint(x: 50, y: 82))
                line(CGPoint(x: 25, y: 70), CGPoint(x: 50, y: 45), CGPoint(x: 75, y: 70))
                line(CGPoint(x: 29, y: 126), CGPoint(x: 50, y: 82), CGPoint(x: 71, y: 126))
            case .side:
                path.move(to: CGPoint(x: 39, y: 80))
                path.addCurve(to: CGPoint(x: 63, y: 42), control1: CGPoint(x: 7, y: 39), control2: CGPoint(x: 29, y: 9))
                line(CGPoint(x: 63, y: 42), CGPoint(x: 74, y: 58), CGPoint(x: 64, y: 62),
                     CGPoint(x: 62, y: 77), CGPoint(x: 49, y: 80), CGPoint(x: 49, y: 94))
                path.addQuadCurve(to: CGPoint(x: 72, y: 136), control: CGPoint(x: 70, y: 104))
                line(CGPoint(x: 33, y: 136), CGPoint(x: 39, y: 80))
            case .closeUp:
                oval(16, 58, 68, 22)
                path.move(to: CGPoint(x: 16, y: 69))
                path.addQuadCurve(to: CGPoint(x: 50, y: 111), control: CGPoint(x: 24, y: 111))
                path.addQuadCurve(to: CGPoint(x: 84, y: 69), control: CGPoint(x: 76, y: 111))
                line(CGPoint(x: 56, y: 68), CGPoint(x: 76, y: 29), CGPoint(x: 91, y: 24))
                line(CGPoint(x: 7, y: 83), CGPoint(x: 25, y: 95))
            }
        }
    }
}
