import AVFoundation
import ImageIO
import SwiftUI

struct MiraGhostReel {
    struct Slot: Identifiable {
        let shot: MiraShot
        let number: Int
        let picture: URL?
        let clip: URL?

        var id: UUID { shot.id }
        var seconds: Double { Double(max(1, shot.editedSeconds)) }
    }

    let id: UUID
    let hook: String
    let slots: [Slot]

    init(board: MiraStoryboard, hook: String, picture: (UUID) -> MiraShotPictureState?, clip: (UUID) -> URL? = { _ in nil }) {
        id = board.id
        self.hook = hook
        slots = board.shots.enumerated().map { index, shot in
            let url: URL?
            if case .ready(let ready, _) = picture(shot.id) { url = ready } else { url = nil }
            return Slot(shot: shot, number: index + 1, picture: url, clip: clip(shot.id))
        }
    }

    @MainActor
    init(project: MiraProject, board: MiraStoryboard, store: MiraStore, media: MiraReelMedia) {
        let record = project.deliveryRecord
        let plan = record.plans[board.id]
        self.init(board: board, hook: project.script?.hook ?? project.idea?.hook ?? "", picture: { shotID in
            store.picture(in: project, boardID: board.id, shotID: shotID)
        }, clip: { shotID in
            guard let id = plan?.assignments[shotID], let clip = record.clips.first(where: { $0.id == id }) else {
                return nil
            }
            return media.url(for: clip)
        })
    }

    var clipURLs: Set<URL> { Set(slots.compactMap(\.clip)) }
    var duration: Double { slots.reduce(0) { $0 + $1.seconds } }
    var imageURLs: Set<URL> { Set(slots.compactMap(\.picture)) }

    func frame(at position: Double) -> (slot: Slot, offset: Double)? {
        var offset = position
        for slot in slots {
            if offset < slot.seconds || slot.number == slots.count {
                return (slot, min(offset, slot.seconds))
            }
            offset -= slot.seconds
        }
        return nil
    }
}

struct MiraGhostReelPreview: View {
    enum Placement: String { case home, shots, clips }

    let reel: MiraGhostReel
    let placement: Placement
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var images: [URL: CGImage] = [:]
    @State private var showingPlayer = false
    @State private var clipRanges: [URL: CMTimeRange] = [:]

    private var reduceMotion: Bool {
        #if DEBUG
        if DebugLaunchFlags.forceFixtureUI, DebugLaunchConfiguration.fixtureSession != nil,
           DebugLaunchConfiguration.isEnabled("MCO_QA_GHOST_REDUCE_MOTION") { return true }
        #endif
        return systemReduceMotion
    }

    var body: some View {
        if !reel.slots.isEmpty {
            Group {
                if placement == .home { homePreview } else { strip }
            }
            .task(id: reel.imageURLs) {
                let urls = reel.imageURLs
                images = images.filter { urls.contains($0.key) }
                await withTaskGroup(of: (URL, CGImage?).self) { group in
                    for url in urls where images[url] == nil {
                        group.addTask { (url, await MiraGhostReelImage.load(url)) }
                    }
                    for await (url, image) in group where !Task.isCancelled {
                        images[url] = image
                    }
                }
            }
            .task(id: reel.clipURLs) {
                let urls = reel.clipURLs
                clipRanges = clipRanges.filter { urls.contains($0.key) }
                for url in urls where clipRanges[url] == nil {
                    let asset = AVURLAsset(url: url)
                    guard let track = try? await asset.loadTracks(withMediaType: .video).first,
                          let range = try? await track.load(.timeRange),
                          range.start.isNumeric, range.duration.isNumeric, range.duration.seconds > 0,
                          (try? await asset.load(.isPlayable)) == true else { continue }
                    guard !Task.isCancelled else { return }
                    clipRanges[url] = range
                }
            }
            .fullScreenCover(isPresented: $showingPlayer) {
                MiraGhostReelPlayer(reel: reel, images: images, reduceMotion: reduceMotion,
                                    showsStatus: placement != .home, clipRanges: clipRanges,
                                    clipFailed: { clipRanges[$0] = nil })
            }
        }
    }

    private var homePreview: some View {
        Button { showingPlayer = true } label: {
            MiraGhostReelLoop(reel: reel, images: images, reduceMotion: reduceMotion,
                              active: scenePhase == .active && !showingPlayer)
                .frame(height: 162)
                .frame(maxWidth: .infinity)
                .background(.black)
                .overlay(alignment: .topTrailing) {
                    Image(systemName: "play.circle.fill").font(.largeTitle)
                        .foregroundStyle(.white, .black.opacity(0.7)).padding(12)
                }
                .clipShape(.rect(cornerRadius: 14))
                .accessibilityHidden(true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Play Reel preview")
        .accessibilityHint(images.isEmpty ? "Uses drawn shot pictures" : "Uses your shot pictures")
        .accessibilityIdentifier("mira.ghost.home.play")
    }

    private var strip: some View {
        VStack(alignment: .leading, spacing: 6) {
            let filmed = reel.slots.count { slot in slot.clip.flatMap { clipRanges[$0] } != nil }
            Text("Ghost Reel").font(.headline)
            Text(reel.slots.count == 1 ? "\(filmed) of 1 shot filmed" : "\(filmed) of \(reel.slots.count) shots filmed")
                .font(.subheadline).foregroundStyle(.secondary)
                .accessibilityIdentifier("mira.ghost.\(placement.rawValue).progress")
            Button { showingPlayer = true } label: {
                HStack(spacing: 4) {
                    ForEach(reel.slots.prefix(5)) { slot in
                        Group {
                            if slot.clip.flatMap({ clipRanges[$0] }) != nil {
                                Image(systemName: "film.fill")
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .background(.quaternary)
                            } else {
                                MiraGhostReelStill(slot: slot, images: images)
                            }
                        }
                        .frame(width: 28, height: 39)
                        .clipShape(.rect(cornerRadius: 4))
                    }
                    Spacer(minLength: 4)
                    Label("Play", systemImage: "play.fill").font(.headline)
                        .padding(.horizontal, 6)
                }
                .padding(6)
                .background(.quaternary, in: .rect(cornerRadius: 10))
                .accessibilityHidden(true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Play Ghost Reel")
            .accessibilityIdentifier("mira.ghost.\(placement.rawValue).play")
        }
    }
}

private enum MiraGhostReelImage {
    static let session = URLSession(configuration: .ephemeral)

    static func load(_ url: URL) async -> CGImage? {
        let request = URLRequest(url: url, timeoutInterval: 15)
        guard let (file, response) = try? await session.download(for: request) else { return nil }
        defer { try? FileManager.default.removeItem(at: file) }
        guard !Task.isCancelled, let http = response as? HTTPURLResponse, http.statusCode == 200,
              let bytes = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes <= 2_097_152,
              let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 960,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }
}

private struct MiraGhostReelLoop: View {
    let reel: MiraGhostReel
    let images: [URL: CGImage]
    let reduceMotion: Bool
    let active: Bool
    @State private var start = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !active)) { clock in
            let elapsed = active ? max(clock.date.timeIntervalSince(start), 0) : 0
            let position = elapsed.truncatingRemainder(dividingBy: reel.duration)
            if let frame = reel.frame(at: position) {
                MiraGhostReelFrame(slot: frame.slot, images: images, hook: position < 2.5 ? reel.hook : "",
                                   offset: frame.offset, reduceMotion: reduceMotion,
                                   fullScreen: false, showsStatus: false, playing: false)
            }
        }
        .onChange(of: active) { _, isActive in
            if isActive { start = Date() }
        }
    }
}

private struct MiraGhostReelPlayer: View {
    let reel: MiraGhostReel
    let images: [URL: CGImage]
    let reduceMotion: Bool
    let showsStatus: Bool
    let clipRanges: [URL: CMTimeRange]
    let clipFailed: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var position = 0.0
    @State private var playbackPass = UUID()
    @State private var start: Date? = Date()

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Ghost Reel").font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("mira.ghost.player.title")
                Spacer()
                Button("Close", systemImage: "xmark") { dismiss() }
                    .labelStyle(.iconOnly)
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityIdentifier("mira.ghost.player.close")
            }
            GeometryReader { geometry in
                let width = min(geometry.size.width, geometry.size.height * 9 / 16)
                TimelineView(.animation(minimumInterval: 1 / 30, paused: start == nil)) { clock in
                    let elapsed = elapsed(at: clock.date)
                    if let frame = reel.frame(at: elapsed) {
                        MiraGhostReelFrame(slot: frame.slot, images: images,
                                           hook: elapsed < 2.5 ? reel.hook : "", offset: frame.offset,
                                           reduceMotion: reduceMotion, fullScreen: true,
                                           showsStatus: showsStatus, playing: start != nil,
                                           clipRange: frame.slot.clip.flatMap { clipRanges[$0] }, clipFailed: clipFailed)
                            .id(frame.slot.id)
                            .onChange(of: elapsed >= reel.duration, initial: true) { _, ended in
                                if ended && start != nil { pause(at: clock.date) }
                            }
                    }
                }
                .id(playbackPass)
                .frame(width: width, height: width * 16 / 9)
                .clipShape(.rect(cornerRadius: 14))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Button(action: toggle) {
                Label(start != nil ? "Pause" : position >= reel.duration ? "Play again" : "Play",
                      systemImage: start == nil ? "play.fill" : "pause.fill")
                    .frame(minWidth: 110, minHeight: 44)
            }
            .buttonStyle(.bordered)
            .accessibilityValue(reduceMotion ? "Still pictures with fades" : "")
            .accessibilityIdentifier("mira.ghost.player.toggle")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .foregroundStyle(.white)
        .background { Color.black.ignoresSafeArea() }
        .preferredColorScheme(.dark)
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { pause(at: Date()) }
        }
        .onDisappear { pause(at: Date()) }
    }

    private func elapsed(at date: Date) -> Double {
        min(reel.duration, position + (start.map { max(0, date.timeIntervalSince($0)) } ?? 0))
    }

    private func pause(at date: Date) {
        position = elapsed(at: date)
        start = nil
    }

    private func toggle() {
        let now = Date()
        if start != nil { pause(at: now) } else {
            if position >= reel.duration {
                position = 0
                playbackPass = UUID()
            }
            start = now
        }
    }
}

private struct MiraGhostReelFrame: View {
    let slot: MiraGhostReel.Slot
    let images: [URL: CGImage]
    let hook: String
    let offset: Double
    let reduceMotion: Bool
    let fullScreen: Bool
    let showsStatus: Bool
    let playing: Bool
    var clipRange: CMTimeRange?
    var clipFailed: (URL) -> Void = { _ in }
    @State private var displayedClip: URL?

    var body: some View {
        let videoVisible = displayedClip != nil && displayedClip == slot.clip && clipRange != nil
        let progress = min(1, offset / slot.seconds)
        let pictureLabel = slot.picture.flatMap { images[$0] } == nil ? "Drawn frame" : "AI picture"
        let scope = fullScreen ? "player" : "home"
        let fade = reduceMotion ? max(0.15, min(1, offset / 0.22, (slot.seconds - offset) / 0.22)) : 1
        ZStack {
            GeometryReader { geometry in
                MiraGhostReelStill(slot: slot, images: images)
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .scaleEffect(reduceMotion ? 1 : 1 + 0.055 * progress)
                    .offset(x: reduceMotion ? 0 : 5 * progress * (slot.number.isMultiple(of: 2) ? -1 : 1))
                    .opacity(fade)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(pictureLabel) for shot \(slot.number)")
                    .accessibilityAddTraits(.isImage)
                    .accessibilityIdentifier("mira.ghost.\(scope).frame.\(slot.number)")
                    .accessibilityHidden(videoVisible)
            }
            if let clip = slot.clip, let clipRange {
                MiraGhostReelVideo(url: clip, range: clipRange, seconds: slot.seconds,
                                   offset: offset, playing: playing,
                                   displayChanged: { displayedClip = $0 ? clip : nil },
                                   failed: { clipFailed(clip) })
                    .opacity(videoVisible ? 1 : 0)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Clip for shot \(slot.number)")
                    .accessibilityAddTraits(.isImage)
                    .accessibilityIdentifier("mira.ghost.\(scope).clip.\(slot.number)")
                    .accessibilityHidden(!videoVisible)
            }
            if showsStatus && clipRange == nil { Color.black.opacity(0.22).accessibilityHidden(true) }
            VStack(spacing: 8) {
                if showsStatus && clipRange == nil {
                    Text("Shot \(slot.number) — not filmed yet")
                        .font(.callout.weight(.semibold))
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(.black.opacity(0.8), in: .capsule)
                }
                Spacer(minLength: 0)
                if !hook.isEmpty {
                    Text(hook).font(fullScreen ? .largeTitle.bold() : .title3.bold())
                        .accessibilityIdentifier("mira.ghost.\(scope).hook")
                        .padding(8)
                        .background(.black.opacity(0.8), in: .rect(cornerRadius: 8))
                }
                if !slot.shot.onScreenText.isEmpty && slot.shot.onScreenText != hook {
                    Text(slot.shot.onScreenText).font(fullScreen ? .title3.bold() : .callout.bold())
                        .accessibilityIdentifier("mira.ghost.\(scope).words")
                        .padding(6)
                        .background(.black.opacity(0.8), in: .rect(cornerRadius: 8))
                }
            }
            .multilineTextAlignment(.center)
            .foregroundStyle(.white)
            .padding(fullScreen ? 14 : 8)
        }
        .clipped()
    }
}

private struct MiraGhostReelStill: View {
    let slot: MiraGhostReel.Slot
    let images: [URL: CGImage]

    var body: some View {
        if let url = slot.picture, let image = images[url] {
            GeometryReader { geometry in
                Image(image, scale: 1, label: Text("AI picture for shot \(slot.number)"))
                    .resizable().scaledToFill()
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .clipped()
            }
        } else {
            MiraShotPicture(shot: slot.shot, number: slot.number).drawing
        }
    }
}

private struct MiraGhostReelVideo: UIViewRepresentable {
    let url: URL
    let range: CMTimeRange
    let seconds: Double
    let offset: Double
    let playing: Bool
    let displayChanged: (Bool) -> Void
    let failed: () -> Void

    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        view.playerLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ view: Surface, context: Context) {
        if view.url != url {
            view.clear()
            let item = AVPlayerItem(url: url)
            let duration = min(seconds, range.duration.seconds)
            item.forwardPlaybackEndTime = range.start + CMTime(seconds: duration, preferredTimescale: 600)
            let player = AVPlayer(playerItem: item)
            player.actionAtItemEnd = .pause
            view.url = url
            view.displayObservation = view.playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) {
                [weak view] _, _ in
                Task { @MainActor in
                    guard let view, view.url == url else { return }
                    displayChanged(view.playerLayer.isReadyForDisplay)
                }
            }
            view.statusObservation = item.observe(\.status, options: [.new]) { [weak view] item, _ in
                guard item.status == .failed else { return }
                Task { @MainActor in
                    guard view?.url == url else { return }
                    failed()
                }
            }
            view.failureObservation = NotificationCenter.default.addObserver(
                forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main
            ) { [weak view] _ in
                Task { @MainActor in
                    guard view?.url == url else { return }
                    failed()
                }
            }
            view.playerLayer.player = player
            let position = range.start + CMTime(seconds: min(offset, duration), preferredTimescale: 600)
            player.seek(to: position, toleranceBefore: .zero, toleranceAfter: .zero)
        }
        if view.playing != playing {
            if playing { view.playerLayer.player?.play() } else { view.playerLayer.player?.pause() }
            view.playing = playing
        }
    }

    static func dismantleUIView(_ view: Surface, coordinator: ()) {
        view.clear()
    }

    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        var url: URL?
        var playing: Bool?
        var displayObservation: NSKeyValueObservation?
        var statusObservation: NSKeyValueObservation?
        var failureObservation: NSObjectProtocol?

        func clear() {
            url = nil
            playing = nil
            displayObservation = nil
            statusObservation = nil
            if let failureObservation {
                NotificationCenter.default.removeObserver(failureObservation)
                self.failureObservation = nil
            }
            playerLayer.player?.pause()
            playerLayer.player = nil
        }
    }
}
