import AVKit
import SwiftUI

enum MiraCameraPreferences {
    static let voiceKey = "mira.camera.voice"
    static let handsFreeKey = "mira.camera.handsFree"
    static var defaults: UserDefaults {
        DebugLaunchConfiguration.fixtureSession == nil ? .standard : DebugLaunchConfiguration.fixtureDefaults
    }
}

struct MiraCameraView: View {
    let shot: MiraShot
    let index: Int
    let total: Int
    let language: MiraLanguage
    let projectID: UUID
    let boardID: UUID
    let store: MiraStore
    let media: MiraReelMedia
    let photoCopyFailed: Bool
    let onClose: () -> Void
    let onAdvance: (Bool) -> Void

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(MiraCameraPreferences.voiceKey, store: MiraCameraPreferences.defaults) private var voiceOn = true
    @AppStorage(MiraCameraPreferences.handsFreeKey, store: MiraCameraPreferences.defaults) private var handsFreeOn = false
    @State private var coach: MiraCameraCoach
    @State private var storedClip: MiraClip?
    @State private var showPhotos = false
    @State private var replacingClipID: UUID?
    @State private var onScreen = false
    @State private var overlayMode: MiraCameraOverlayMode = .blueprint
    @State private var ghostOpacity: Double = 0.25
    @State private var showMatchCut = false
    @State private var previousFrame: UIImage?
    @State private var tilt = MiraCameraTiltMonitor()
    @State private var wasAngleAligned = false
    @State private var alignedGuideCount = 0

    init(shot: MiraShot, index: Int, total: Int, language: MiraLanguage, projectID: UUID, boardID: UUID,
         store: MiraStore, media: MiraReelMedia, photoCopyFailed: Bool,
         onClose: @escaping () -> Void, onAdvance: @escaping (Bool) -> Void) {
        self.shot = shot
        self.index = index
        self.total = total
        self.language = language
        self.projectID = projectID
        self.boardID = boardID
        self.store = store
        self.media = media
        self.photoCopyFailed = photoCopyFailed
        self.onClose = onClose
        self.onAdvance = onAdvance
        let assigned = store.project(projectID)?.delivery?.plans[boardID]?.assignments[shot.id]
        _replacingClipID = State(initialValue: assigned)
        _coach = State(initialValue: MiraCameraCoach(shot: shot, projectID: projectID, boardID: boardID,
            mediaDirectory: media.directory, assignedClipID: assigned))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if showPhotos, let clip = storedClip {
                MiraCameraPhotosView(
                    clip: clip, media: media, store: store, projectID: projectID,
                    title: shotTitle, recovering: false, onDone: onAdvance
                )
            } else {
                switch coach.stage {
                case .opening:
                    VStack {
                        header
                        Spacer()
                        ProgressView("Opening camera")
                        Spacer()
                    }.padding(20)
                case .fallback(let message):
                    fallback(message)
                case .review, .saving:
                    if let take = coach.selectedTake {
                        review(take)
                    } else {
                        fallback("Could not open your take. Go back to the filming plan.")
                    }
                default:
                    filming
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if photoCopyFailed && !showPhotos { MiraCameraPhotosNotice() }
        }
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .task {
            onScreen = true
            guard !showPhotos else { return }
            tilt.start()
            async let lastFrame: Void = loadPreviousLastFrame()
            coach.voiceOn = voiceOn
            coach.handsFreeOn = handsFreeOn
            coach.onVoiceKeep = { keep() }
            await coach.open(language: language, writingSystem: store.document.profile.writingSystem)
            _ = await lastFrame
        }
        .onChange(of: voiceOn) { _, value in coach.voiceOn = value }
        .onChange(of: handsFreeOn) { _, value in coach.handsFreeOn = value }
        .onChange(of: isAngleAligned) { _, aligned in
            if aligned && !wasAngleAligned && coach.stage == .preview {
                UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
            }
            wasAngleAligned = aligned
        }
        .onChange(of: coach.alignedGuideIDs.count) { _, count in
            if count > alignedGuideCount && coach.stage == .preview {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
            alignedGuideCount = count
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: if !coach.helpOpen { coach.resume() }
            case .inactive: coach.pause()
            case .background: coach.backgrounded()
            @unknown default: coach.pause()
            }
        }
        .onChange(of: shot) { _, _ in onClose() }
        .onDisappear {
            onScreen = false
            tilt.stop()
            coach.close()
        }
        .sheet(isPresented: Binding(get: { coach.helpOpen }, set: { coach.setHelp($0) })) {
            help
        }
    }

    private var canGoBack: Bool {
        switch coach.stage {
        case .starting, .recording, .finishing, .saving: false
        default: storedClip == nil
        }
    }

    private var shotTitle: String { "Shot \(index + 1) of \(total)" }

    private var header: some View {
        MiraCameraShotHeading(title: shotTitle)
            .overlay(alignment: .leading) {
                if canGoBack {
                    Button(action: onClose) {
                        Image(systemName: "chevron.left")
                            .font(.headline)
                            .frame(width: 48, height: 48)
                            .background(.black.opacity(0.75), in: Circle())
                    }
                    .accessibilityLabel("Back to filming plan")
                    .accessibilityIdentifier("mira.camera.close")
                }
            }
            .overlay(alignment: .trailing) {
                HStack(spacing: 8) {
                    if coach.stage == .preview && coach.capture.canSwitchCamera {
                        Button {
                            Task { await coach.flipCamera() }
                        } label: {
                            Image(systemName: "arrow.triangle.2.circlepath.camera.fill")
                                .font(.headline)
                                .frame(width: 48, height: 48)
                                .background(.black.opacity(0.75), in: Circle())
                        }
                        .accessibilityLabel(coach.capture.position == .front ? "Switch to back camera" : "Switch to front camera")
                        .accessibilityIdentifier("mira.camera.flip")
                    }
                    if coach.stage == .preview || coach.stage == .recording {
                        Button {
                            voiceOn.toggle()
                        } label: {
                            Image(systemName: voiceOn ? "speaker.wave.2.fill" : "speaker.slash.fill")
                                .font(.headline)
                                .frame(width: 48, height: 48)
                                .background(.black.opacity(0.75), in: Circle())
                        }
                        .accessibilityLabel(voiceOn ? "Mute Mira's voice" : "Unmute Mira's voice")
                        .accessibilityIdentifier("mira.camera.voiceToggle")
                    }
                }
            }
    }

    private var referencePictureURL: URL? {
        guard let project = store.project(projectID),
              case .ready(let url, _) = store.picture(in: project, boardID: boardID, shotID: shot.id) else {
            return nil
        }
        return url
    }

    private var previousClipURL: URL? {
        guard index > 0,
              let project = store.project(projectID),
              let board = project.storyboards.first(where: { $0.id == boardID }),
              board.shots.indices.contains(index - 1),
              let clipID = project.delivery?.plans[boardID]?.assignments[board.shots[index - 1].id],
              let clip = project.delivery?.clips.first(where: { $0.id == clipID }) else { return nil }
        return media.url(for: clip)
    }

    private var isAngleAligned: Bool {
        guard let target = shot.resolvedTargetPitchDegrees else { return false }
        return tilt.isAligned(to: target)
    }

    private func loadPreviousLastFrame() async {
        guard let url = previousClipURL else {
            previousFrame = nil
            return
        }
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration), duration.isNumeric, duration.seconds > 0 else {
            previousFrame = nil
            return
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        let time = CMTime(seconds: max(0, duration.seconds - 0.1), preferredTimescale: 600)
        if let result = try? await generator.image(at: time) {
            previousFrame = UIImage(cgImage: result.image)
        }
    }

    private var filming: some View {
        ZStack {
            GeometryReader { geometry in
                ZStack {
                    preview
                    if showMatchCut, let previousFrame {
                        Image(uiImage: previousFrame)
                            .resizable()
                            .scaledToFill()
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .clipped()
                            .opacity(0.14)
                    }
                    if overlayMode == .ghost {
                        ghostOverlay(in: geometry.size)
                    }
                    if overlayMode == .blueprint {
                        guide(in: geometry.size)
                    }
                }
                .onGeometryChange(for: CGSize.self, of: { $0.size }) { coach.capture.setPreviewSize($0) }
            }
            .ignoresSafeArea()
            .accessibilityHidden(true)

            ZStack {
                VStack(spacing: 10) {
                    ZStack(alignment: .bottom) {
                        if let displayedTip {
                            promptText(displayedTip)
                                .accessibilityIdentifier("mira.camera.tip")
                        }
                    }
                    .frame(minHeight: 76, alignment: .bottom)
                    prompt
                    if let error = coach.error {
                        Text(error).font(.headline).multilineTextAlignment(.center).padding(8)
                            .background(.black, in: RoundedRectangle(cornerRadius: 12))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                .padding(.top, 110)
                .padding(.bottom, 128)

                VStack(spacing: 8) {
                    header
                    if coach.stage == .preview {
                        angleLockBadge
                        directorOverlayBar
                    } else if handsFreeOn && coach.stage == .recording {
                        handsFreeStatusBadge
                    }
                    Spacer(minLength: 0)
                    controls
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
        }
    }

    @ViewBuilder private var preview: some View {
        if let frame = coach.capture.fixtureFrame {
            GeometryReader { geometry in
                Image(uiImage: frame).resizable().scaledToFill()
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .clipped()
            }
        } else if let session = coach.capture.session {
            MiraCameraPreview(session: session, mirrored: coach.capture.position == .front)
        }
    }

    @ViewBuilder private func ghostOverlay(in size: CGSize) -> some View {
        if let url = referencePictureURL {
            AsyncImage(url: url) { phase in
                if case .success(let image) = phase {
                    image.resizable().scaledToFill()
                        .frame(width: size.width, height: size.height)
                        .clipped()
                        .opacity(ghostOpacity)
                }
            }
        }
    }

    @ViewBuilder private var angleLockBadge: some View {
        if let target = shot.resolvedTargetPitchDegrees, let label = shot.targetPitchLabel {
            let aligned = tilt.isAligned(to: target)
            let tip = tilt.guidanceTip(for: target)
            HStack(spacing: 6) {
                Image(systemName: aligned ? "checkmark.circle.fill" : "level")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(aligned ? .green : .white)
                    .accessibilityHidden(true)
                Text(label)
                    .font(.caption.weight(.semibold).monospacedDigit())
                if let current = tilt.currentPitchDegrees {
                    Text("· \(Int(current.rounded()))°")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(aligned ? .green : .white.opacity(0.85))
                }
                if let tip, !aligned {
                    Text("· \(tip)")
                        .font(.caption)
                        .foregroundStyle(.yellow)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(.black.opacity(0.72), in: Capsule())
            .overlay(Capsule().strokeBorder(aligned ? Color.green.opacity(0.8) : .white.opacity(0.22), lineWidth: 1))
            .accessibilityIdentifier("mira.camera.angleLock")
        }
    }

    private var directorOverlayBar: some View {
        VStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(MiraCameraOverlayMode.allCases, id: \.self) { mode in
                        let selected = overlayMode == mode
                        Button {
                            overlayMode = mode
                        } label: {
                            Text(mode.label)
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                                .fixedSize()
                                .foregroundStyle(selected ? .black : .white)
                                .padding(.horizontal, 12).frame(minHeight: 36)
                                .background(selected ? .white : .black.opacity(0.68), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("mira.camera.overlay.\(mode.rawValue)")
                    }
                    if previousFrame != nil {
                        Button {
                            showMatchCut.toggle()
                        } label: {
                            Label("Match cut", systemImage: "square.on.square")
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                                .fixedSize()
                                .foregroundStyle(showMatchCut ? .black : .white)
                                .padding(.horizontal, 12).frame(minHeight: 36)
                                .background(showMatchCut ? .white : .black.opacity(0.68), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(showMatchCut ? .isSelected : [])
                        .accessibilityIdentifier("mira.camera.matchCut")
                    }
                    Button {
                        handsFreeOn.toggle()
                    } label: {
                        Label("Hands-free", systemImage: handsFreeOn ? "mic.fill" : "mic")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .fixedSize()
                            .foregroundStyle(handsFreeOn ? .black : .white)
                            .padding(.horizontal, 12).frame(minHeight: 36)
                            .background(handsFreeOn ? .white : .black.opacity(0.68), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(handsFreeOn ? .isSelected : [])
                    .accessibilityIdentifier("mira.camera.handsFree")
                }
                .frame(minWidth: 0)
            }
            .scrollBounceBehavior(.basedOnSize)
            .defaultScrollAnchor(.center, for: .alignment)
            if overlayMode == .ghost {
                HStack(spacing: 10) {
                    Text("Ghost \(Int((ghostOpacity * 100).rounded()))%")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .frame(width: 72, alignment: .leading)
                    if referencePictureURL != nil {
                        Slider(value: $ghostOpacity, in: 0.0...0.40, step: 0.05)
                            .tint(.white)
                            .accessibilityLabel("Reference ghost opacity")
                            .accessibilityIdentifier("mira.camera.ghostOpacity")
                    } else {
                        Text("No reference image yet")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.75))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(.black.opacity(0.75), in: Capsule())
            } else {
                guideAlignmentBadge
            }
            if handsFreeOn {
                handsFreeStatusBadge
            }
        }
    }

    @ViewBuilder private var guideAlignmentBadge: some View {
        let total = coach.framingGuides.count
        if overlayMode == .blueprint && total > 0 {
            let locked = coach.alignedGuideIDs.count
            let allLocked = locked >= total
            HStack(spacing: 6) {
                Image(systemName: allLocked ? "checkmark.circle.fill" : "viewfinder")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(locked > 0 ? .green : .white.opacity(0.85))
                    .accessibilityHidden(true)
                Text(locked > 0 ? "\(locked)/\(total) \(total == 1 ? "guide" : "guides") locked" : "Line up \(total == 1 ? "guide" : "guides")")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(locked > 0 ? .green : .white)
            }
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(.black.opacity(0.72), in: Capsule())
            .overlay(Capsule().strokeBorder(locked > 0 ? Color.green.opacity(0.8) : .white.opacity(0.22), lineWidth: 1))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("mira.camera.boxAlignment")
        }
    }

    private var handsFreeStatusBadge: some View {
        let hint: String = switch coach.stage {
        case .recording: "Say \"Stop\" to finish"
        case .review: "Say \"Keep\" or \"Retake\""
        default: "Say \"Record\" to start"
        }
        let message = coach.lastVoiceCommand.map { "Heard \"\($0)\"" } ?? "Hands-free · \(hint)"
        return HStack(spacing: 6) {
            Image(systemName: coach.isListeningForCommands ? "waveform" : "mic.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.green)
                .accessibilityHidden(true)
            Text(message)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 12).padding(.vertical, 5)
        .background(.black.opacity(0.76), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.green.opacity(0.65), lineWidth: 1))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("mira.camera.handsFreeStatus")
    }

    private func guide(in size: CGSize) -> some View {
        let rect = MiraCameraGuide.normalizedRect(for: shot.pictureType)
        let width = rect.width * size.width
        let height = rect.height * size.height
        let color: Color = coach.inFrame ? .green : .white
        let propGuides = coach.framingGuides
        return ZStack {
            Group {
                if shot.pictureType == .face {
                    Ellipse().strokeBorder(color, lineWidth: 3)
                } else {
                    RoundedRectangle(cornerRadius: min(width, height) * 0.1)
                        .strokeBorder(color, style: StrokeStyle(lineWidth: 3, dash: coach.inFrame ? [] : [16, 8]))
                }
            }
            .shadow(color: .black, radius: 2)
            .frame(width: width, height: height)
            .position(x: rect.midX * size.width, y: rect.midY * size.height)

            ForEach(propGuides) { item in
                let box = item.normalizedRect
                let boxW = box.width * size.width
                let boxH = box.height * size.height
                let aligned = coach.alignedGuideIDs.contains(item.id)
                ZStack(alignment: .topLeading) {
                    if aligned {
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color.green.opacity(0.14))
                    }
                    MiraCornerBrackets()
                        .stroke(aligned ? Color.green : Color.white.opacity(0.92), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(aligned ? Color.green.opacity(0.8) : Color.white.opacity(0.45), style: StrokeStyle(lineWidth: 1.25, dash: aligned ? [] : [6, 5]))
                    HStack(spacing: 4) {
                        if aligned {
                            Image(systemName: "checkmark")
                                .font(.caption2.weight(.bold))
                        }
                        Text(item.label)
                            .font(.caption2.weight(.bold))
                    }
                    .fixedSize()
                    .foregroundStyle(aligned ? .white : .black)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(aligned ? Color.green : Color.white.opacity(0.92), in: Capsule())
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: aligned)
                    .offset(x: 6, y: -12)
                }
                .shadow(color: .black.opacity(0.85), radius: 2)
                .frame(width: boxW, height: boxH)
                .position(x: box.midX * size.width, y: box.midY * size.height)
            }
        }
    }

    @ViewBuilder private var prompt: some View {
        let words = MiraCameraCoach.scriptWords(shot)
        if words.isEmpty {
            let instruction = shot.action.isEmpty && shot.voiceover ? "Film the picture. Add your voice later." : shot.action
            if !instruction.isEmpty { promptText(instruction).padding(.vertical, 12) }
        } else {
            MiraCameraPrompter(words: words, index: coach.wordsIndex, reduceMotion: reduceMotion)
        }
    }

    private func promptText(_ text: String) -> some View {
        Text(text)
            .font(.title2.bold())
            .multilineTextAlignment(.center)
            .padding(12)
            .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 14))
    }

    private var displayedTip: String? {
        if !coach.tip.isEmpty && coach.stage != .recording && coach.stage != .finishing {
            coach.tip
        } else if coach.stage == .preview && shot.pictureType == .closeUp {
            "Line up your shot, then tap Record."
        } else {
            nil
        }
    }

    private var controls: some View {
        VStack(spacing: 10) {
            switch coach.stage {
            case .countdown(let number):
                Text("\(number)").font(.system(size: 53, weight: .bold).monospacedDigit())
                    .frame(width: 72, height: 72)
                    .background(.black.opacity(0.8), in: Circle())
                    .accessibilityIdentifier("mira.camera.count")
            case .starting, .finishing:
                ProgressView(coach.stage == .starting ? "Starting" : "Finishing")
                    .padding(12).background(.black.opacity(0.8), in: Capsule())
            case .recording:
                mainButton("Stop recording", id: "mira.camera.stop") { coach.stopTapped() }
            default:
                mainButton("Record", id: "mira.camera.record") { coach.recordTapped() }
                Button("More help") { coach.setHelp(true) }
                    .font(.headline)
                    .frame(minWidth: 120, minHeight: 44)
                    .background(.black.opacity(0.8), in: Capsule())
                    .accessibilityIdentifier("mira.camera.help")
            }
        }
        .frame(maxWidth: .infinity, minHeight: 114, alignment: .top)
    }

    private var help: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text("More help")
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("mira.camera.moreHelp")
                    if !shot.distance.isEmpty { helpRow("Distance", text: shot.distance) }
                    if !shot.placement.isEmpty { helpRow("Phone position", text: shot.placement) }
                    if !shot.simplerAlternative.isEmpty {
                        helpRow("Simpler option", text: shot.simplerAlternative)
                    }
                    if shot.voiceover, !shot.words.isEmpty { helpRow("Voiceover", text: shot.words) }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(24)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { coach.setHelp(false) }
                }
            }
        }
    }

    private func helpRow(_ title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
            Text(text).font(.title3)
        }
    }

    private func fallback(_ message: String) -> some View {
        VStack(spacing: 18) {
            header
            Spacer()
            Text(message)
                .font(.title2.bold())
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("mira.camera.permission")
            Text("Film the shots, then add your clips from Photos.")
                .font(.title3).multilineTextAlignment(.center)
            Spacer()
            mainButton("Film with your camera", id: "mira.camera.fallback", action: onClose)
        }.padding(24)
    }

    private func review(_ take: MiraCameraCoach.Take) -> some View {
        VStack(spacing: 12) {
            header
            if handsFreeOn {
                handsFreeStatusBadge
            }
            ScrollView {
                VStack(spacing: 12) {
                    MiraCameraTakePreview(url: take.url)
                        .id(take.id)
                        .frame(height: 290)
                    Text("Take \(takeNumber(take))")
                        .font(.title.bold())
                        .accessibilityIdentifier("mira.camera.selectedTake")
                    if let best = coach.bestTake {
                        Label(best.id == take.id ? "Mira’s pick" : "Mira’s pick is take \(takeNumber(best))",
                              systemImage: "checkmark.seal")
                            .font(.headline)
                            .accessibilityIdentifier("mira.camera.pick")
                    }
                    Text(framingVerdict(take.framing)).font(.title3)
                        .accessibilityIdentifier("mira.camera.framingVerdict")
                    Text(wordsVerdict(take.words)).font(.title3)
                        .accessibilityIdentifier("mira.camera.wordsVerdict")
                    if let error = coach.error { Text(error).font(.headline) }
                    if coach.takes.count > 1 && coach.stage == .review && storedClip == nil {
                        takePicker
                    }
                }.multilineTextAlignment(.center)
            }.defaultScrollAnchor(.bottom, for: .alignment)
            reviewActions
        }.padding(.horizontal, 20).padding(.vertical, 10)
    }

    private func takeNumber(_ take: MiraCameraCoach.Take) -> Int {
        (coach.takes.firstIndex { $0.id == take.id } ?? 0) + 1
    }

    private var takePicker: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(Array(coach.takes.enumerated()), id: \.element.id) { offset, take in
                    Button {
                        coach.select(take)
                    } label: {
                        Text("Take \(offset + 1)")
                            .font(.headline)
                            .foregroundStyle(take.id == coach.selectedID ? .black : .white)
                            .padding(.horizontal, 16)
                            .frame(minHeight: 48)
                            .background(take.id == coach.selectedID ? .white : .white.opacity(0.17), in: Capsule())
                    }
                    .accessibilityAddTraits(take.id == coach.selectedID ? .isSelected : [])
                    .accessibilityIdentifier("mira.camera.take.\(offset + 1)")
                }
            }
        }
        .scrollIndicators(.hidden)
        .defaultScrollAnchor(.center, for: .alignment)
    }

    @ViewBuilder private var reviewActions: some View {
        switch coach.stage {
        case .saving:
            ProgressView("Keeping your clip")
                .frame(minHeight: 62)
        default:
            mainButton("Keep", id: "mira.camera.keep") { keep() }
            if storedClip == nil && coach.canRetake {
                Button("Try again") { coach.retry() }
                    .font(.headline).frame(minHeight: 44)
                    .accessibilityIdentifier("mira.camera.retake")
            }
        }
    }

    private func mainButton(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.title3.bold())
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, minHeight: 60)
                .foregroundStyle(.black)
                .background(.white, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private func framingVerdict(_ passed: Bool?) -> String {
        switch passed {
        case true?: "You stayed in frame."
        case false?: "You moved out of frame."
        case nil: "Mira could not check framing."
        }
    }

    private func wordsVerdict(_ passed: Bool?) -> String {
        if shot.voiceover { return "Add your voice later." }
        if MiraCameraCoach.scriptWords(shot).isEmpty { return "No words for this shot." }
        switch passed {
        case true?: return "You said all the words."
        case false?: return "Some words were missing."
        case nil: return "Mira could not check the words."
        }
    }

    private func keep() {
        guard let take = coach.selectedTake, coach.beginSaving() else { return }
        Task {
            do {
                if storedClip == nil {
                    let name = coach.takes.count > 1
                        ? "Shot \(index + 1) · Take \(takeNumber(take)) · Mira" : "Shot \(index + 1) · Mira"
                    let clip = try await media.copyClip(take.url, name: name, sourceID: nil, excludeFromBackup: true)
                    guard clip.seconds + 0.05 >= Double(shot.editedSeconds) else {
                        try? FileManager.default.removeItem(at: media.url(for: clip))
                        coach.saveFailed("This take is too short. Try again and film for at least \(shot.editedSeconds) seconds.")
                        return
                    }
                    guard onScreen, store.keepCameraClip(clip, projectID: projectID, boardID: boardID, shot: shot,
                        replacing: replacingClipID) else {
                        try? FileManager.default.removeItem(at: media.url(for: clip))
                        coach.saveFailed("This shot changed. Go back to the filming plan.")
                        return
                    }
                    storedClip = clip
                }
                guard await store.flush() else {
                    coach.saveFailed("Mira could not save the clip. Tap Keep to try again.")
                    return
                }
                guard onScreen else { return }
                coach.discardDrafts()
                coach.close()
                showPhotos = true
            } catch {
                coach.saveFailed("Mira could not save the clip. Tap Keep to try again.")
            }
        }
    }
}

private struct MiraCameraShotHeading: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.headline.monospacedDigit())
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("mira.camera.shot")
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(.black.opacity(0.75), in: Capsule())
            .frame(maxWidth: .infinity)
    }
}

struct MiraCameraPhotosNotice: View {
    var body: some View {
        Text("Saved in Mira. Not saved to Photos.")
            .font(.callout)
            .foregroundStyle(.primary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .background(Color(uiColor: .systemBackground))
            .accessibilityIdentifier("mira.camera.photosNotice")
    }
}

struct MiraCameraPhotosView: View {
    let clip: MiraClip
    let media: MiraReelMedia
    let store: MiraStore
    let projectID: UUID
    let title: String
    let recovering: Bool
    let onDone: (Bool) -> Void
    @State private var busy = false
    @State private var copyFailed = false
    @State private var finishing = false
    @State private var visible = false

    var body: some View {
        VStack(spacing: 16) {
            MiraCameraShotHeading(title: title)
            Spacer()
            if busy || (!recovering && !finishing) {
                ProgressView("Saving your clip").font(.title2)
                    .accessibilityIdentifier("mira.camera.savingPhotos")
            } else {
                Text("Your clip is in Mira.").font(.title.bold())
                Text(message).font(.title3).multilineTextAlignment(.center)
                Spacer()
                Button("Continue") { finish() }
                    .buttonStyle(MiraPrimaryStyle()).accessibilityIdentifier("mira.camera.continue")
                if !finishing {
                    Button("Save a copy in Photos") { saveCopy() }
                        .frame(minHeight: 44).accessibilityIdentifier("mira.camera.retryPhotos")
                }
            }
            if busy { Spacer() }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.white)
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .onAppear {
            visible = true
            if !recovering && !finishing { saveCopy() }
        }
        .onDisappear { visible = false }
    }

    private var message: String {
        if finishing { return "Tap Continue to save your place." }
        return "Check Photos first. If your clip is missing, you can save a copy."
    }

    private func saveCopy() {
        guard !busy, !finishing, store.project(projectID)?.delivery?.pendingCameraPhoto?.clipID == clip.id else { return }
        busy = true
        Task {
            await MiraCameraCapture.waitUntilClosed()
            copyFailed = !(await MiraCameraCapture.saveToPhotos(media.url(for: clip)))
            await finishSaving()
        }
    }

    private func finish() {
        guard !busy else { return }
        busy = true
        Task { await finishSaving() }
    }

    private func finishSaving() async {
        finishing = true
        if await store.finishCameraPhoto(projectID: projectID, clipID: clip.id), visible {
            onDone(copyFailed)
        }
        busy = false
    }
}

private struct MiraCameraPrompter: View {
    let words: String
    let index: Int
    let reduceMotion: Bool
    @ScaledMetric(relativeTo: .title) private var promptHeight = 150.0

    private var lines: [String] {
        let parts = words.split(whereSeparator: \.isWhitespace)
        return stride(from: 0, to: parts.count, by: 8).map {
            parts[$0..<min($0 + 8, parts.count)].joined(separator: " ")
        }
    }

    var body: some View {
        let lines = lines
        let active = min(max(0, lines.count - 1), index / 8)
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 12) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { offset, line in
                        Text(line)
                            .opacity(offset == active ? 1 : 0.73)
                            .id(offset)
                    }
                }
                .font(.title.bold())
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(promptHeight, 210))
            .background(.black.opacity(0.78), in: .rect(cornerRadius: 14))
            .clipShape(.rect(cornerRadius: 14))
            .onChange(of: active) { _, line in
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.24)) {
                    proxy.scrollTo(line, anchor: .center)
                }
            }
        }
    }
}

private struct MiraCameraTakePreview: View {
    let url: URL
    @State private var player: AVPlayer?

    var body: some View {
        VideoPlayer(player: player)
            .clipShape(.rect(cornerRadius: 16))
            .task {
                let audio = AVAudioSession.sharedInstance()
                try? audio.setCategory(.playback, mode: .moviePlayback)
                try? audio.setActive(true)
                player = AVPlayer(url: url)
            }
            .onDisappear { player?.pause() }
            .accessibilityLabel("Play this take")
    }
}

private struct MiraCameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let mirrored: Bool

    func makeUIView(context: Context) -> PreviewSurface {
        let view = PreviewSurface()
        view.layerView.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ view: PreviewSurface, context: Context) {
        if view.layerView.session !== session { view.layerView.session = session }
        MiraCameraCapture.orientPreview(view.layerView.connection, mirrored: mirrored)
    }

    final class PreviewSurface: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var layerView: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
}

private enum MiraCameraOverlayMode: String, CaseIterable {
    case blueprint, ghost, off

    var label: String {
        switch self {
        case .blueprint: "Guides"
        case .ghost: "Ghost"
        case .off: "Off"
        }
    }
}

private struct MiraCornerBrackets: Shape {
    var cornerLength: CGFloat = 16

    func path(in rect: CGRect) -> Path {
        let len = min(cornerLength, min(rect.width, rect.height) * 0.35)
        var path = Path()
        // Top-left
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + len))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + len, y: rect.minY))
        // Top-right
        path.move(to: CGPoint(x: rect.maxX - len, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + len))
        // Bottom-right
        path.move(to: CGPoint(x: rect.maxX, y: rect.maxY - len))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX - len, y: rect.maxY))
        // Bottom-left
        path.move(to: CGPoint(x: rect.minX + len, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - len))
        return path
    }
}
