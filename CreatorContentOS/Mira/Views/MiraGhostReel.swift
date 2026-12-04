@preconcurrency import AVFoundation
import ImageIO
import SwiftUI

struct MiraGhostReel {
    struct ClipSource: Hashable, Sendable {
        let clipID: UUID
        let fileURL: URL?
        let photoSourceID: String?
        let trimStart: Double?
        let trimDuration: Double?
        let seconds: Int
    }

    struct Slot: Identifiable {
        let shot: MiraShot
        let number: Int
        let picture: URL?
        let clip: ClipSource?

        var id: UUID { shot.id }
        var seconds: Double { Double(max(1, shot.editedSeconds)) }
    }

    let id: UUID
    let hook: String
    let slots: [Slot]

    init(board: MiraStoryboard, hook: String, picture: (UUID) -> MiraShotPictureState?, clip: (UUID) -> ClipSource? = { _ in nil }) {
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
            guard let id = plan?.assignments[shotID],
                  let clip = record.clips.first(where: { $0.id == id }),
                  let shot = board.shots.first(where: { $0.id == shotID }) else {
                return nil
            }
            if let trim = clip.photoTrim, let photoID = clip.sourceID {
                return ClipSource(
                    clipID: clip.id, fileURL: nil, photoSourceID: photoID,
                    trimStart: trim.start, trimDuration: trim.duration, seconds: max(1, shot.editedSeconds))
            }
            return ClipSource(
                clipID: clip.id, fileURL: media.url(for: clip), photoSourceID: nil,
                trimStart: nil, trimDuration: nil, seconds: max(1, shot.editedSeconds))
        })
    }

    var clipSources: Set<ClipSource> { Set(slots.compactMap(\.clip)) }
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
    @State private var preparedClips: [MiraGhostReel.ClipSource: MiraGhostReelPreparedClip] = [:]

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
            .task(id: reel.clipSources) {
                let sources = reel.clipSources
                preparedClips = preparedClips.filter { sources.contains($0.key) }
                for source in sources where preparedClips[source] == nil {
                    let asset: AVAsset
                    if let photoID = source.photoSourceID, source.trimStart != nil {
                        guard let local = await MiraClipFinder.localAsset(photoID) else { continue }
                        asset = local
                    } else if let fileURL = source.fileURL {
                        asset = AVURLAsset(url: fileURL)
                    } else {
                        continue
                    }
                    guard let track = try? await asset.loadTracks(withMediaType: .video).first,
                          let sourceRange = try? await track.load(.timeRange),
                          sourceRange.start.isNumeric, sourceRange.duration.isNumeric, sourceRange.duration.seconds > 0,
                          (try? await asset.load(.isPlayable)) == true else { continue }
                    let range: CMTimeRange
                    if let trimStart = source.trimStart, let trimDuration = source.trimDuration,
                       trimStart.isFinite, trimDuration.isFinite, trimDuration > 0 {
                        let clampedDuration = CMTimeMinimum(
                            sourceRange.duration,
                            CMTime(seconds: min(trimDuration, Double(source.seconds)), preferredTimescale: 600))
                        let maxOffset = sourceRange.duration - clampedDuration
                        let offset = CMTimeMinimum(maxOffset, CMTime(seconds: max(0, trimStart), preferredTimescale: 600))
                        range = CMTimeRange(start: sourceRange.start + offset, duration: clampedDuration)
                    } else {
                        range = sourceRange
                    }
                    guard !Task.isCancelled else { return }
                    preparedClips[source] = MiraGhostReelPreparedClip(asset: asset, range: range)
                }
            }
            .fullScreenCover(isPresented: $showingPlayer) {
                MiraGhostReelPlayer(reel: reel, images: images, reduceMotion: reduceMotion,
                                    showsStatus: placement != .home, preparedClips: preparedClips,
                                    clipFailed: { preparedClips[$0] = nil })
            }
        }
    }

    private var homePreview: some View {
        Button { showingPlayer = true } label: {
            MiraGhostReelLoop(reel: reel, images: images, reduceMotion: reduceMotion,
                              active: scenePhase == .active && !showingPlayer)
                .frame(height: 184)
                .frame(maxWidth: .infinity)
                .background(Color(white: 0.08))
                .overlay(alignment: .topTrailing) {
                    Image(systemName: "play.circle.fill").font(.title)
                        .foregroundStyle(.white, .black.opacity(0.75)).padding(10)
                }
                .clipShape(.rect(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.08), lineWidth: 1))
                .accessibilityHidden(true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Play Reel preview")
        .accessibilityHint(images.isEmpty ? "Uses drawn shot pictures" : "Uses your shot pictures")
        .accessibilityIdentifier("mira.ghost.home.play")
    }

    private var strip: some View {
        VStack(alignment: .leading, spacing: 6) {
            let filmed = reel.slots.count { slot in slot.clip.flatMap { preparedClips[$0] } != nil }
            Text("Ghost Reel").font(.headline)
            Text(reel.slots.count == 1 ? "\(filmed) of 1 shot filmed" : "\(filmed) of \(reel.slots.count) shots filmed")
                .font(.subheadline).foregroundStyle(.secondary)
                .accessibilityIdentifier("mira.ghost.\(placement.rawValue).progress")
            Button { showingPlayer = true } label: {
                HStack(spacing: 4) {
                    ForEach(reel.slots.prefix(5)) { slot in
                        Group {
                            if slot.clip.flatMap({ preparedClips[$0] }) != nil {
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

private struct MiraGhostReelPreparedClip {
    let asset: AVAsset
    let range: CMTimeRange
}

private actor MiraGhostReelImageCache {
    static let shared = MiraGhostReelImageCache()
    private var entries: [URL: CGImage] = [:]
    private var order: [URL] = []
    private let limit = 40

    func image(for url: URL) -> CGImage? { entries[url] }

    func store(_ image: CGImage, for url: URL) {
        if entries[url] == nil { order.append(url) }
        entries[url] = image
        while order.count > limit {
            let evicted = order.removeFirst()
            entries.removeValue(forKey: evicted)
        }
    }
}

private enum MiraGhostReelImage {
    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity: 20_000_000, diskCapacity: 50_000_000)
        config.requestCachePolicy = .returnCacheDataElseLoad
        return URLSession(configuration: config)
    }()

    static func load(_ url: URL) async -> CGImage? {
        if let cached = await MiraGhostReelImageCache.shared.image(for: url) { return cached }
        let request = URLRequest(url: url, timeoutInterval: 15)
        guard let (file, response) = try? await session.download(for: request) else { return nil }
        defer { try? FileManager.default.removeItem(at: file) }
        guard !Task.isCancelled, let http = response as? HTTPURLResponse, http.statusCode == 200,
              let bytes = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes <= 2_097_152,
              let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 960,
                  kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary) else { return nil }
        await MiraGhostReelImageCache.shared.store(image, for: url)
        return image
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
                MiraGhostReelFrame(slot: frame.slot, totalSlots: reel.slots.count, images: images,
                                   hook: position < 2.5 ? reel.hook : "",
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
    let preparedClips: [MiraGhostReel.ClipSource: MiraGhostReelPreparedClip]
    let clipFailed: (MiraGhostReel.ClipSource) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var position = 0.0
    @State private var playbackPass = UUID()
    @State private var start: Date? = Date()
    @State private var isScrubbing = false
    @State private var wasPlayingBeforeScrub = false
    @State private var seekVersion = 0

    private var timelineSegments: [MiraTimelineSegment] {
        reel.slots.map { slot in
            MiraTimelineSegment(
                id: slot.number,
                label: "Shot \(slot.number)",
                duration: slot.seconds,
                isFilmed: slot.clip.flatMap { preparedClips[$0] } != nil
            )
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Ghost Reel").font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("mira.ghost.player.title")
                Spacer()
                Button { dismiss() } label: {
                    Text("Close").frame(minWidth: 56, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("mira.ghost.player.close")
            }
            TimelineView(.animation(minimumInterval: 1 / 30, paused: start == nil || isScrubbing)) { clock in
                let currentElapsed = elapsed(at: clock.date)
                VStack(spacing: 12) {
                    GeometryReader { geometry in
                        let width = min(geometry.size.width, geometry.size.height * 9 / 16)
                        Group {
                            if let frame = reel.frame(at: currentElapsed) {
                                MiraGhostReelFrame(slot: frame.slot, totalSlots: reel.slots.count, images: images,
                                                   hook: currentElapsed < 2.5 ? reel.hook : "", offset: frame.offset,
                                                   reduceMotion: reduceMotion, fullScreen: true,
                                                   showsStatus: showsStatus, playing: start != nil && !isScrubbing,
                                                   seekVersion: seekVersion,
                                                   preparedClip: frame.slot.clip.flatMap { preparedClips[$0] },
                                                   clipFailed: clipFailed)
                                    .id(frame.slot.id)
                                    .onChange(of: currentElapsed >= reel.duration, initial: true) { _, ended in
                                        if ended && start != nil && !isScrubbing { pause(at: clock.date) }
                                    }
                            }
                        }
                        .id(playbackPass)
                        .frame(width: width, height: width * 16 / 9)
                        .clipShape(.rect(cornerRadius: 14))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    MiraTimelineScrubber(
                        position: currentElapsed,
                        duration: reel.duration,
                        segments: timelineSegments,
                        accessibilityID: "mira.ghost.player.scrubber",
                        onScrub: handleScrub
                    )
                }
            }
            Button(action: toggle) {
                Label(start != nil ? "Pause" : position >= reel.duration ? "Play again" : "Play",
                      systemImage: start == nil ? "play.fill" : "pause.fill")
            }
            .buttonStyle(MiraPrimaryStyle())
            .accessibilityValue(reduceMotion ? "Still pictures with fades" : "")
            .accessibilityIdentifier("mira.ghost.player.toggle")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .foregroundStyle(.white)
        .background { Color.black.ignoresSafeArea() }
        .preferredColorScheme(.dark)
        .onAppear {
            let audio = AVAudioSession.sharedInstance()
            try? audio.setCategory(.playback, mode: .moviePlayback)
            try? audio.setActive(true)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { pause(at: Date()) }
        }
        .onDisappear { pause(at: Date()) }
    }

    private func elapsed(at date: Date) -> Double {
        min(reel.duration, max(0, position + (start.map { max(0, date.timeIntervalSince($0)) } ?? 0)))
    }

    private func pause(at date: Date) {
        position = elapsed(at: date)
        start = nil
    }

    private func handleScrub(_ target: Double, _ dragging: Bool) {
        let clamped = min(max(0, target), reel.duration)
        if dragging {
            if !isScrubbing {
                wasPlayingBeforeScrub = start != nil
                isScrubbing = true
                start = nil
            }
            position = clamped
            seekVersion &+= 1
        } else {
            position = clamped
            seekVersion &+= 1
            isScrubbing = false
            if wasPlayingBeforeScrub && clamped < reel.duration {
                start = Date()
            } else {
                start = nil
            }
            wasPlayingBeforeScrub = false
        }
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
    let totalSlots: Int
    let images: [URL: CGImage]
    let hook: String
    let offset: Double
    let reduceMotion: Bool
    let fullScreen: Bool
    let showsStatus: Bool
    let playing: Bool
    var seekVersion: Int = 0
    var preparedClip: MiraGhostReelPreparedClip?
    var clipFailed: (MiraGhostReel.ClipSource) -> Void = { _ in }
    @State private var displayedClip: MiraGhostReel.ClipSource?

    var body: some View {
        let videoVisible = displayedClip != nil && displayedClip == slot.clip && preparedClip != nil
        let hasAIPicture = slot.picture.flatMap { images[$0] } != nil
        let progress = min(1, offset / slot.seconds)
        let pictureLabel = hasAIPicture ? "AI picture" : "Drawn frame"
        let scope = fullScreen ? "player" : "home"
        let fade = reduceMotion ? max(0.15, min(1, offset / 0.22, (slot.seconds - offset) / 0.22)) : 1
        ZStack {
            Group {
                if hasAIPicture {
                    GeometryReader { geometry in
                        MiraGhostReelStill(slot: slot, images: images)
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .scaleEffect(reduceMotion ? 1 : 1 + 0.055 * progress)
                            .offset(x: reduceMotion ? 0 : 5 * progress * (slot.number.isMultiple(of: 2) ? -1 : 1))
                            .opacity(fade)
                    }
                } else {
                    MiraGhostReelStoryboardSlate(slot: slot, totalSlots: totalSlots, fullScreen: fullScreen)
                        .opacity(fade)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(pictureLabel) for shot \(slot.number)")
            .accessibilityAddTraits(.isImage)
            .accessibilityIdentifier("mira.ghost.\(scope).frame.\(slot.number)")
            .accessibilityHidden(videoVisible)
            if let clip = slot.clip, let preparedClip {
                MiraGhostReelVideo(source: clip, prepared: preparedClip, seconds: slot.seconds,
                                   offset: offset, playing: playing, seekVersion: seekVersion,
                                   displayChanged: { displayedClip = $0 ? clip : nil },
                                   failed: { clipFailed(clip) })
                    .opacity(videoVisible ? 1 : 0)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Clip for shot \(slot.number)")
                    .accessibilityAddTraits(.isImage)
                    .accessibilityIdentifier("mira.ghost.\(scope).clip.\(slot.number)")
                    .accessibilityHidden(!videoVisible)
            }
            LinearGradient(
                colors: [.clear, .black.opacity(fullScreen ? 0.72 : 0.55)],
                startPoint: .center, endPoint: .bottom
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            VStack(spacing: 8) {
                if showsStatus && preparedClip == nil {
                    Text("Shot \(slot.number) — not filmed yet")
                        .font(.callout.weight(.semibold))
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(.black.opacity(0.8), in: .capsule)
                }
                Spacer(minLength: 0)
                if !hook.isEmpty {
                    Text(hook)
                        .font(fullScreen ? .title.bold() : .subheadline.bold())
                        .lineLimit(fullScreen ? 4 : 2)
                        .accessibilityIdentifier("mira.ghost.\(scope).hook")
                        .padding(.horizontal, fullScreen ? 14 : 10)
                        .padding(.vertical, fullScreen ? 10 : 6)
                        .background(.black.opacity(0.82), in: .rect(cornerRadius: 10))
                }
                if !slot.shot.onScreenText.isEmpty && slot.shot.onScreenText != hook {
                    Text(slot.shot.onScreenText)
                        .font(fullScreen ? .title3.bold() : .caption.bold())
                        .lineLimit(fullScreen ? 3 : 2)
                        .accessibilityIdentifier("mira.ghost.\(scope).words")
                        .padding(.horizontal, fullScreen ? 12 : 8)
                        .padding(.vertical, fullScreen ? 8 : 5)
                        .background(.black.opacity(0.82), in: .rect(cornerRadius: 8))
                }
            }
            .multilineTextAlignment(.center)
            .foregroundStyle(.white)
            .padding(fullScreen ? 16 : 10)
        }
        .clipped()
    }
}

private struct MiraGhostReelStoryboardSlate: View {
    let slot: MiraGhostReel.Slot
    let totalSlots: Int
    let fullScreen: Bool

    private var summary: String {
        let purpose = slot.shot.purpose.trimmingCharacters(in: .whitespacesAndNewlines)
        let action = slot.shot.action.trimmingCharacters(in: .whitespacesAndNewlines)
        return !action.isEmpty ? action : purpose
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(white: 0.14), Color(white: 0.06)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
            if fullScreen {
                VStack(spacing: 18) {
                    HStack(spacing: 8) {
                        Text("Shot \(slot.number) of \(totalSlots)")
                            .font(.caption.weight(.bold).monospacedDigit())
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(.white.opacity(0.14), in: Capsule())
                        Text("\(slot.shot.pictureType.label.capitalized) · \(slot.shot.editedSeconds)s")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.8))
                    }
                    MiraShotPicture(shot: slot.shot, number: slot.number).drawing
                        .frame(width: 96, height: 144)
                        .clipShape(.rect(cornerRadius: 12))
                        .shadow(color: .black.opacity(0.45), radius: 10, y: 4)
                    if !summary.isEmpty {
                        Text(summary)
                            .font(.headline)
                            .foregroundStyle(.white.opacity(0.9))
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                            .padding(.horizontal, 24)
                    }
                    Spacer(minLength: 96)
                }
                .padding(.top, 52)
            } else {
                HStack(alignment: .center, spacing: 14) {
                    MiraShotPicture(shot: slot.shot, number: slot.number).drawing
                        .frame(width: 68, height: 102)
                        .clipShape(.rect(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Shot \(slot.number) of \(totalSlots) · \(slot.shot.editedSeconds)s")
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.78))
                        Text(slot.shot.pictureType.label.capitalized)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(.white.opacity(0.16), in: Capsule())
                        if !summary.isEmpty {
                            Text(summary)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.white.opacity(0.92))
                                .lineLimit(2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.trailing, 38)
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 44)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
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
    let source: MiraGhostReel.ClipSource
    let prepared: MiraGhostReelPreparedClip
    let seconds: Double
    let offset: Double
    let playing: Bool
    let seekVersion: Int
    let displayChanged: (Bool) -> Void
    let failed: () -> Void

    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        view.playerLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ view: Surface, context: Context) {
        let range = prepared.range
        let duration = min(seconds, range.duration.seconds)
        if view.source != source {
            view.clear()
            let item = AVPlayerItem(asset: prepared.asset)
            item.forwardPlaybackEndTime = range.start + CMTime(seconds: duration, preferredTimescale: 600)
            let player = AVPlayer(playerItem: item)
            player.actionAtItemEnd = .pause
            view.source = source
            view.seekVersion = seekVersion
            view.displayObservation = view.playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) {
                [weak view] _, _ in
                Task { @MainActor in
                    guard let view, view.source == source else { return }
                    displayChanged(view.playerLayer.isReadyForDisplay)
                }
            }
            view.statusObservation = item.observe(\.status, options: [.new]) { [weak view] item, _ in
                guard item.status == .failed else { return }
                Task { @MainActor in
                    guard view?.source == source else { return }
                    failed()
                }
            }
            view.failureObservation = NotificationCenter.default.addObserver(
                forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main
            ) { [weak view] _ in
                Task { @MainActor in
                    guard view?.source == source else { return }
                    failed()
                }
            }
            view.playerLayer.player = player
            let position = range.start + CMTime(seconds: min(max(0, offset), duration), preferredTimescale: 600)
            player.seek(to: position, toleranceBefore: .zero, toleranceAfter: .zero)
        } else if view.seekVersion != seekVersion {
            view.seekVersion = seekVersion
            let position = range.start + CMTime(seconds: min(max(0, offset), duration), preferredTimescale: 600)
            view.playerLayer.player?.seek(to: position, toleranceBefore: .zero, toleranceAfter: .zero)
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
        var source: MiraGhostReel.ClipSource?
        var playing: Bool?
        var seekVersion = 0
        var displayObservation: NSKeyValueObservation?
        var statusObservation: NSKeyValueObservation?
        var failureObservation: NSObjectProtocol?

        func clear() {
            source = nil
            playing = nil
            seekVersion = 0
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

struct MiraTimelineSegment: Identifiable, Equatable {
    let id: Int
    let label: String
    let duration: Double
    var isFilmed: Bool = false
}

struct MiraTimelineScrubber: View {
    let position: Double
    let duration: Double
    var segments: [MiraTimelineSegment] = []
    let accessibilityID: String
    let onScrub: (Double, Bool) -> Void
    @State private var lastHapticSegment: Int?

    private var safeDuration: Double { max(duration, 0.1) }
    private var clampedPosition: Double { min(max(0, position), safeDuration) }
    private var progress: Double { clampedPosition / safeDuration }

    private var activeSegmentIndex: Int? {
        guard !segments.isEmpty else { return nil }
        var cursor = 0.0
        for (index, segment) in segments.enumerated() {
            cursor += max(0.1, segment.duration)
            if clampedPosition < cursor || index == segments.count - 1 {
                return index
            }
        }
        return segments.count - 1
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                if let index = activeSegmentIndex, segments.count > 1 {
                    HStack(spacing: 6) {
                        Text("Shot \(index + 1) of \(segments.count)")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.white)
                        if segments[index].isFilmed {
                            Text("Filmed")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.green)
                        }
                    }
                } else {
                    Text("Timeline")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.8))
                }
                Spacer()
                Text("\(Self.formatTime(clampedPosition)) / \(Self.formatTime(safeDuration))")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.85))
            }
            GeometryReader { geometry in
                let width = max(geometry.size.width, 1)
                let thumbX = min(max(8, width * progress), width - 8)
                ZStack(alignment: .leading) {
                    if segments.count > 1 {
                        segmentedTrack(width: width)
                    } else {
                        singleTrack(width: width)
                    }
                    Circle()
                        .fill(.white)
                        .frame(width: 16, height: 16)
                        .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
                        .position(x: thumbX, y: geometry.size.height / 2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let fraction = min(max(0, value.location.x / width), 1)
                            let target = fraction * safeDuration
                            triggerSegmentHaptic(for: target)
                            onScrub(target, true)
                        }
                        .onEnded { value in
                            let fraction = min(max(0, value.location.x / width), 1)
                            let target = fraction * safeDuration
                            lastHapticSegment = nil
                            onScrub(target, false)
                        }
                )
            }
            .frame(height: 36)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(segments.count > 1 ? "Reel timeline" : "Video timeline")
        .accessibilityValue(accessibilitySummary)
        .accessibilityAdjustableAction { direction in
            let step = max(1, safeDuration / 10)
            switch direction {
            case .increment: onScrub(min(safeDuration, clampedPosition + step), false)
            case .decrement: onScrub(max(0, clampedPosition - step), false)
            @unknown default: break
            }
        }
        .accessibilityIdentifier(accessibilityID)
    }

    private func singleTrack(width: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            Capsule()
                .fill(.white.opacity(0.24))
                .frame(height: 6)
            Capsule()
                .fill(.white)
                .frame(width: max(6, width * progress), height: 6)
        }
    }

    private func segmentedTrack(width: CGFloat) -> some View {
        let total = max(segments.reduce(0) { $0 + max(0.1, $1.duration) }, 0.1)
        let gap: CGFloat = 3
        let usableWidth = max(1, width - gap * CGFloat(max(0, segments.count - 1)))
        let starts = segmentStarts
        return HStack(spacing: gap) {
            ForEach(Array(segments.enumerated()), id: \.element.id) { index, segment in
                let segDur = max(0.1, segment.duration)
                let segWidth = max(14, usableWidth * CGFloat(segDur / total))
                let segStart = starts[index]
                let fillFraction = min(max(0, (clampedPosition - segStart) / segDur), 1)
                let isActive = activeSegmentIndex == index
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(segment.isFilmed ? Color.green.opacity(0.28) : Color.white.opacity(0.22))
                    RoundedRectangle(cornerRadius: 5)
                        .fill(segment.isFilmed ? Color.green.opacity(0.85) : Color.white)
                        .frame(width: segWidth * fillFraction)
                    Text("\(index + 1)")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(fillFraction > 0.5 ? .black : .white)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                .frame(width: segWidth, height: isActive ? 18 : 14)
                .clipShape(.rect(cornerRadius: 5))
            }
        }
    }

    private var segmentStarts: [Double] {
        var result: [Double] = []
        var cursor = 0.0
        for segment in segments {
            result.append(cursor)
            cursor += max(0.1, segment.duration)
        }
        return result
    }

    private func triggerSegmentHaptic(for target: Double) {
        guard segments.count > 1 else { return }
        var cursor = 0.0
        var current = segments.count - 1
        for (index, segment) in segments.enumerated() {
            cursor += max(0.1, segment.duration)
            if target < cursor {
                current = index
                break
            }
        }
        if lastHapticSegment != current {
            lastHapticSegment = current
            UISelectionFeedbackGenerator().selectionChanged()
        }
    }

    private var accessibilitySummary: String {
        let time = "\(Self.formatTime(clampedPosition)) of \(Self.formatTime(safeDuration))"
        if let index = activeSegmentIndex, segments.count > 1 {
            return "Shot \(index + 1) of \(segments.count), \(time)"
        }
        return time
    }

    static func formatTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }
}

struct MiraAVPlayerScrubber: View {
    let player: AVPlayer?
    var segments: [MiraTimelineSegment] = []
    var fallbackDuration: Double = 0
    let accessibilityID: String
    @State private var currentTime = 0.0
    @State private var duration = 0.0
    @State private var isScrubbing = false
    @State private var wasPlayingBeforeScrub = false

    private var effectiveDuration: Double {
        if duration > 0.05 { return duration }
        let segSum = segments.reduce(0) { $0 + max(0, $1.duration) }
        if segSum > 0.05 { return segSum }
        return max(fallbackDuration, 0.1)
    }

    var body: some View {
        MiraTimelineScrubber(
            position: currentTime,
            duration: effectiveDuration,
            segments: segments,
            accessibilityID: accessibilityID,
            onScrub: handleScrub
        )
        .task(id: player.map(ObjectIdentifier.init)) {
            guard let player else {
                currentTime = 0
                duration = 0
                return
            }
            if let asset = player.currentItem?.asset,
               let loaded = try? await asset.load(.duration),
               loaded.isNumeric, loaded.seconds.isFinite, loaded.seconds > 0 {
                duration = loaded.seconds
            }
            while !Task.isCancelled {
                if !isScrubbing {
                    let time = player.currentTime()
                    if time.isNumeric, time.seconds.isFinite {
                        currentTime = max(0, time.seconds)
                    }
                    if let itemDuration = player.currentItem?.duration,
                       itemDuration.isNumeric, itemDuration.seconds.isFinite, itemDuration.seconds > 0 {
                        duration = itemDuration.seconds
                    }
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    private func handleScrub(_ target: Double, _ dragging: Bool) {
        guard let player else { return }
        let clamped = min(max(0, target), effectiveDuration)
        let cmTime = CMTime(seconds: clamped, preferredTimescale: 600)
        if dragging {
            if !isScrubbing {
                wasPlayingBeforeScrub = player.timeControlStatus == .playing
                isScrubbing = true
                player.pause()
            }
            currentTime = clamped
            player.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero)
        } else {
            currentTime = clamped
            isScrubbing = false
            let resume = wasPlayingBeforeScrub && clamped < effectiveDuration - 0.05
            wasPlayingBeforeScrub = false
            Task { @MainActor in
                _ = await player.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero)
                if resume { player.play() }
            }
        }
    }
}
