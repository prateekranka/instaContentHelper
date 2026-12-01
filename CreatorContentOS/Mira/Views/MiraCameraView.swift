import AVKit
import SwiftUI

enum MiraCameraPreferences {
    static let voiceKey = "mira.camera.voice"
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
    @State private var coach: MiraCameraCoach
    @State private var storedClip: MiraClip?
    @State private var showPhotos = false
    @State private var replacingClipID: UUID?
    @State private var onScreen = false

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
            coach.voiceOn = voiceOn
            await coach.open(language: language, writingSystem: store.document.profile.writingSystem)
        }
        .onChange(of: voiceOn) { _, value in coach.voiceOn = value }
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

    private var filming: some View {
        ZStack {
            GeometryReader { geometry in
                ZStack {
                    preview
                    guide(in: geometry.size)
                }
                .onGeometryChange(for: CGSize.self, of: { $0.size }) { coach.capture.setPreviewSize($0) }
            }
            .ignoresSafeArea()
            .accessibilityHidden(true)

            VStack(spacing: 0) {
                header
                Spacer(minLength: 12)
                prompt
                Spacer(minLength: 12)
                if let error = coach.error {
                    Text(error).font(.headline).multilineTextAlignment(.center).padding(8)
                        .background(.black, in: RoundedRectangle(cornerRadius: 12))
                }
                controls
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

    private func guide(in size: CGSize) -> some View {
        let rect = MiraCameraGuide.normalizedRect(for: shot.pictureType)
        let width = rect.width * size.width
        let height = rect.height * size.height
        let color: Color = coach.inFrame ? .green : .white
        return Group {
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

    private var controls: some View {
        VStack(spacing: 10) {
            let displayedTip: String? = if !coach.tip.isEmpty && coach.stage != .recording && coach.stage != .finishing {
                coach.tip
            } else if coach.stage == .preview && shot.pictureType == .closeUp {
                "Line up your shot, then tap Record."
            } else {
                nil
            }
            if let displayedTip {
                promptText(displayedTip)
                    .accessibilityIdentifier("mira.camera.tip")
            }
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
