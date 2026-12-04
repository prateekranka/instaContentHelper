import AVFoundation
import AVKit
import PhotosUI
import Speech
import SwiftUI

struct MiraClipFinderPanel: View {
    let store: MiraStore
    let project: MiraProject
    let board: MiraStoryboard
    let media: MiraReelMedia
    let retryJoin: Bool
    let manualPlanReady: Bool
    let onFilm: (Int) -> Void
    let onPick: ([PhotosPickerItem], UUID?) -> Void
    let onJoin: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var access: PHAuthorizationStatus = .notDetermined
    @State private var search: Task<Void, Never>?
    @State private var revealing: Set<UUID> = []
    @State private var candidates: [MiraClipFinderCandidate]?
    @State private var libraryVersion = 0
    @State private var review: MiraShot?
    @State private var pickingAlternatives = false
    @State private var pickAfterReview: UUID?
    @State private var openingLimitedPicker = false
    @State private var openingPicker = false
    @State private var pickingFor: UUID?
    @State private var selection: [PhotosPickerItem] = []

    private var plan: MiraClipPlan? { project.deliveryRecord.plans[board.id] }
    private var assignments: [UUID: UUID] { plan?.assignments ?? [:] }
    private var foundCount: Int {
        board.shots.filter { shot in
            guard !revealing.contains(shot.id), let clip = assignedClip(to: shot) else { return false }
            return clip.usableSeconds + 0.05 >= Double(shot.editedSeconds)
        }.count
    }
    private var wasSearched: Bool { plan?.finder != nil }
    private var mayUsePhotos: Bool { access == .authorized || access == .limited }
    private var needsSpeech: Bool {
        board.shots.contains { !$0.voiceover && !$0.words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
    private var firstShortShot: MiraShot? {
        board.shots.first { shot in
            guard let clip = assignedClip(to: shot) else { return false }
            return clip.usableSeconds + 0.05 < Double(shot.editedSeconds)
        }
    }
    private var isDenied: Bool { access == .denied || access == .restricted }
    private var isBusy: Bool {
        search != nil || store.isImportingClips(project.id) || store.isUpdatingDelivery(project.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if isDenied {
                Text("Mira can’t look through Photos. You can still pick your videos.")
                    .accessibilityIdentifier("mira.clips.photosDenied")
            }
            if search != nil {
                ProgressView("Finding your clips…")
            } else if wasSearched {
                Text("I found \(foundCount) of \(board.shots.count) shots.")
                    .font(.title2.bold())
                    .accessibilityIdentifier("mira.clips.result")
            }
            if wasSearched && foundCount > 0 {
                Button(retryJoin ? "Try joining again" : "Make my Reel", action: onJoin)
                    .buttonStyle(MiraPrimaryStyle())
                    .disabled(isBusy)
                    .accessibilityIdentifier("mira.clips.join")
            } else if manualPlanReady, let shot = firstShortShot {
                Button("Choose a longer video") { pick(shot.id) }
                    .buttonStyle(MiraPrimaryStyle())
                    .disabled(isBusy)
                    .accessibilityIdentifier("mira.clips.chooseLonger")
            } else if !wasSearched && !isDenied && !manualPlanReady {
                Button("Find my clips") { searchPhotos() }
                    .buttonStyle(MiraPrimaryStyle())
                    .disabled(isBusy)
                    .accessibilityIdentifier("mira.clips.find")
            }
            if access == .limited {
                let more = Button("Add more videos") { openingLimitedPicker = true }
                    .disabled(isBusy)
                    .accessibilityIdentifier("mira.clips.addMore")
                if wasSearched && foundCount == 0 && !manualPlanReady {
                    more.buttonStyle(MiraPrimaryStyle())
                } else {
                    more.buttonStyle(.plain)
                }
            }
            if !wasSearched || access != .limited {
                let picker = Button(assignments.isEmpty ? "Pick videos" : "Add more clips") { pick() }
                    .disabled(isBusy)
                    .accessibilityIdentifier("mira.delivery.add")
                if (isDenied || wasSearched) && !manualPlanReady && foundCount == 0 {
                    picker.buttonStyle(MiraPrimaryStyle())
                } else {
                    picker.buttonStyle(.plain).font(.subheadline)
                }
            }
            if wasSearched && !isDenied && assignments.count < board.shots.count {
                Button("Find more clips") { searchPhotos() }
                    .buttonStyle(.plain)
                    .font(.subheadline)
                    .disabled(isBusy)
            }
            if wasSearched || search != nil {
                ForEach(Array(board.shots.enumerated()), id: \.element.id) { index, shot in
                    shotRow(shot, index: index)
                }
            }
        }
        .background(MiraClipFinderLimitedPicker(isPresented: $openingLimitedPicker) {
            searchPhotos()
        })
        .photosPicker(isPresented: $openingPicker, selection: $selection, maxSelectionCount: pickingFor == nil ? 24 : 1,
            selectionBehavior: .ordered, matching: .videos, preferredItemEncoding: .current, photoLibrary: .shared())
        .onChange(of: selection) { _, items in
            guard !items.isEmpty else { return }
            onPick(items, pickingFor)
            selection = []
        }
        .sheet(item: $review, onDismiss: {
            pickingAlternatives = false
            if let shot = pickAfterReview {
                pickAfterReview = nil
                pick(shot)
            }
        }) { shot in
            reviewSheet(shot)
        }
        .onAppear { refreshAccess() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                libraryVersion += 1
                search?.cancel()
                candidates = nil
            } else if phase == .active {
                refreshAccess()
                libraryVersion += 1
            }
        }
        .onDisappear { search?.cancel() }
    }

    private func refreshAccess() {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if access != status {
            candidates = nil
        } else if let cached = candidates {
            candidates = visibleCandidates(cached)
        }
        access = status
    }

    private func pick(_ shot: UUID? = nil) {
        pickingFor = shot
        openingPicker = true
    }

    private func shotRow(_ shot: MiraShot, index: Int) -> some View {
        let number = index + 1
        let clip = revealing.contains(shot.id) ? nil : assignedClip(to: shot)
        let weak = plan?.finder?.weakShots.contains(shot.id) == true
        return MiraFeedCard {
            if let clip {
                Button {
                    review = shot
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark.circle").accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Shot \(number)").font(.headline)
                            Text(shot.purpose).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("mira.clips.slot.\(number)")
                .transition(.opacity)
                if weak {
                    Text("Is this right?")
                    HStack(spacing: 20) {
                        Button("Yes") { store.confirmFoundClip(shot.id, in: project.id, boardID: board.id) }
                            .accessibilityLabel("Yes, use this clip for Shot \(number)")
                            .accessibilityIdentifier("mira.clips.confirm.\(number)")
                        Button("Change") {
                            pickingAlternatives = true
                            review = shot
                        }
                        .accessibilityLabel("Change the clip for Shot \(number)")
                        .accessibilityIdentifier("mira.clips.change.\(number)")
                    }
                    .buttonStyle(.bordered)
                    .disabled(isBusy)
                }
                if clip.usableSeconds + 0.05 < Double(shot.editedSeconds) {
                    Text("This clip is too short. Choose a longer clip.")
                }
            } else if search == nil {
                Text("Shot \(number) is missing.").font(.headline)
                    .accessibilityIdentifier("mira.clips.missing.\(number)")
                Text(shot.purpose).foregroundStyle(.secondary)
                Button("Film it now") { onFilm(index) }
                    .buttonStyle(.bordered)
                    .disabled(isBusy)
                    .accessibilityIdentifier("mira.clips.film.\(number)")
                Button("Pick it myself") { pick(shot.id) }
                    .buttonStyle(.plain)
                    .font(.subheadline)
                    .disabled(isBusy)
                    .accessibilityIdentifier("mira.clips.pick.\(number)")
            } else {
                Text("Shot \(number)").font(.headline)
                Text(shot.purpose).foregroundStyle(.secondary)
            }
        }
    }

    private func assignedClip(to shot: MiraShot) -> MiraClip? {
        guard let id = assignments[shot.id] else { return nil }
        return project.deliveryRecord.clips.first { $0.id == id }
    }

    private func reviewSheet(_ shot: MiraShot) -> some View {
        let index = board.shots.firstIndex { $0.id == shot.id } ?? 0
        let clip = assignedClip(to: shot)
        return NavigationStack {
            MiraPage {
                if pickingAlternatives {
                    if !mayUsePhotos {
                        Text("Pick a video from Photos.")
                    } else if let candidates {
                        let choices = candidates.filter { $0.sourceID != clip?.sourceID }
                        if choices.isEmpty { Text("There are no other videos for this day.") }
                        LazyVStack(spacing: 16) {
                            ForEach(Array(choices.enumerated()), id: \.element.sourceID) { position, candidate in
                                alternative(candidate, position: position, for: shot)
                            }
                        }
                    } else {
                        ProgressView("Looking for videos…")
                    }
                    Button("Pick it myself") {
                        pickAfterReview = shot.id
                        review = nil
                    }
                    .buttonStyle(.plain)
                } else if let clip {
                    Text(shot.purpose).font(.title2.bold())
                    Text(clip.name).accessibilityIdentifier("mira.clips.source")
                    if clip.photoTrim == nil || mayUsePhotos {
                        MiraClipFinderPreview(clip: clip, seconds: shot.editedSeconds, media: media)
                            .id(libraryVersion)
                    } else {
                        Text("Mira can’t open this video. Choose another one.")
                    }
                    Text("\(shot.editedSeconds) seconds").foregroundStyle(.secondary)
                    Button("Use a different clip") { pickingAlternatives = true }
                        .buttonStyle(MiraPrimaryStyle())
                        .accessibilityIdentifier("mira.clips.change")
                }
            }
            .navigationTitle(pickingAlternatives ? "Choose a video" : "Shot \(index + 1)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Close") { review = nil } }
            .task(id: pickingAlternatives ? libraryVersion : nil) {
                guard pickingAlternatives, mayUsePhotos, scenePhase == .active else { return }
                if let cached = candidates {
                    candidates = visibleCandidates(cached)
                } else {
                    let useSpeech = needsSpeech && SFSpeechRecognizer.authorizationStatus() == .authorized
                    let results = await scan(until: searchEnd, useSpeech: useSpeech)
                    guard !Task.isCancelled else { return }
                    candidates = visibleCandidates(results)
                }
            }
        }
    }

    private func alternative(
        _ candidate: MiraClipFinderCandidate, position: Int, for shot: MiraShot
    ) -> some View {
        let match = MiraClipFinderMatching.match(candidate, for: shot)
        let used = board.shots.enumerated().first {
            assignedClip(to: $0.element)?.sourceID == candidate.sourceID
        }?.offset
        return Button {
            guard let match else { return }
            if !visibleCandidates([candidate]).isEmpty,
                store.saveFoundClips([shot.id: match], in: project.id, boardID: board.id, replacing: true)?.contains(shot.id) == true {
                review = nil
            } else {
                candidates?.removeAll { $0.sourceID == candidate.sourceID }
                store.reportError("This video is no longer available for this Reel. Choose another one.")
            }
        } label: {
            HStack(spacing: 12) {
                MiraClipFinderThumbnail(sourceID: candidate.sourceID)
                VStack(alignment: .leading, spacing: 4) {
                    Text(candidate.name).font(.headline)
                    Text(candidate.duration.formatted(.number.precision(.fractionLength(0...1))) + " sec")
                    if let used { Text("Move from Shot \(used + 1)") }
                    if match == nil { Text("Too short for this shot") }
                }.foregroundStyle(.primary)
                Spacer()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(match == nil || isBusy)
        .accessibilityIdentifier("mira.clips.candidate.\(position + 1)")
    }

    private func searchPhotos() {
        guard !isBusy else { return }
        search = Task {
            defer {
                search = nil
                revealing.removeAll()
            }
            access = await MiraClipFinder.photoAccess()
            guard mayUsePhotos, !Task.isCancelled else { return }
            let end = searchEnd
            let scanned = await scan(until: end, useSpeech: needsSpeech)
            guard !Task.isCancelled else { return }
            refreshAccess()
            guard mayUsePhotos else { return }
            let results = visibleCandidates(scanned)
            candidates = results
            let used = Set(board.shots.compactMap { assignedClip(to: $0)?.sourceID })
            let matches = MiraClipFinderMatching.assign(results.filter { !used.contains($0.sourceID) },
                shots: board.shots, excluding: Set(assignments.keys))
            revealing = Set(matches.keys)
            guard let saved = store.saveFoundClips(matches, in: project.id, boardID: board.id, searchedUntil: end) else { return }
            revealing = saved
            let haptic = UIImpactFeedbackGenerator(style: .light)
            haptic.prepare()
            for shot in board.shots where saved.contains(shot.id) {
                do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
                if reduceMotion {
                    revealing.remove(shot.id)
                } else {
                    withAnimation(.easeOut(duration: 0.18)) { _ = revealing.remove(shot.id) }
                }
                haptic.impactOccurred()
            }
        }
    }

    private func visibleCandidates(_ scanned: [MiraClipFinderCandidate]) -> [MiraClipFinderCandidate] {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard (status == .authorized || status == .limited), !scanned.isEmpty else { return [] }
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: scanned.map(\.sourceID), options: nil)
        let readable = Set((0..<assets.count).map { assets.object(at: $0).localIdentifier })
        let used = store.usedPhotoSources(outside: project.id)
        return scanned.filter { readable.contains($0.sourceID) && !used.contains($0.sourceID) }
    }

    private var searchEnd: Date {
        let calendar = Calendar.current
        let firstDay = calendar.startOfDay(for: project.createdAt)
        let secondDay = calendar.date(byAdding: .day, value: 1, to: firstDay) ?? firstDay
        let afterSecond = calendar.date(byAdding: .day, value: 1, to: secondDay) ?? secondDay
        let includesSecondDay = calendar.isDateInToday(secondDay) || board.shots.contains { shot in
            guard let clip = assignedClip(to: shot), clip.photoTrim != nil, let date = clip.createdAt else { return false }
            return date >= secondDay && date < afterSecond
        }
        let end: Date
        if project.isDemo {
            end = includesSecondDay ? afterSecond : secondDay
        } else {
            let windowEnd = calendar.date(byAdding: .day, value: 14, to: firstDay) ?? afterSecond
            end = max(includesSecondDay ? afterSecond : secondDay, min(Date(), windowEnd))
        }
        return max(end, plan?.finder?.searchedUntil ?? end)
    }

    private func scan(until end: Date, useSpeech: Bool) async -> [MiraClipFinderCandidate] {
        let start = Calendar.current.startOfDay(for: project.createdAt)
        return await MiraClipFinder.scan(from: start, until: end, excluding: store.usedPhotoSources(outside: project.id),
            language: project.script?.language ?? store.document.profile.language.rawValue, shots: board.shots, useSpeech: useSpeech)
    }
}

private struct MiraClipFinderThumbnail: View {
    let sourceID: String
    @State private var thumbnail: UIImage?

    var body: some View {
        Group {
            if let thumbnail {
                Image(uiImage: thumbnail).resizable().scaledToFill()
            } else {
                Image(systemName: "film").frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.primary.opacity(0.08))
            }
        }
        .frame(width: 64, height: 64)
        .clipShape(.rect(cornerRadius: 8))
        .accessibilityHidden(true)
        .task(id: sourceID) { thumbnail = await MiraClipFinder.thumbnail(sourceID) }
    }
}

private struct MiraClipFinderPreview: View {
    let clip: MiraClip
    let seconds: Int
    let media: MiraReelMedia
    @State private var player: AVPlayer?
    @State private var unavailable = false

    var body: some View {
        Group {
            if let player {
                VStack(spacing: 8) {
                    VideoPlayer(player: player)
                        .frame(height: 240)
                        .clipShape(.rect(cornerRadius: 12))
                        .accessibilityIdentifier("mira.clips.preview")
                    MiraAVPlayerScrubber(
                        player: player,
                        fallbackDuration: Double(seconds),
                        accessibilityID: "mira.clips.preview.scrubber"
                    )
                }
            } else if unavailable {
                Text("Mira can’t open this video. Choose another one.")
            } else {
                ProgressView("Opening video…")
            }
        }
        .task(id: clip.id) {
            let asset: AVAsset
            if let id = clip.sourceID, clip.photoTrim != nil {
                guard let original = await MiraClipFinder.localAsset(id) else {
                    unavailable = true
                    return
                }
                asset = original
            } else {
                asset = AVURLAsset(url: media.url(for: clip))
            }
            do {
                let composition = AVMutableComposition()
                guard let source = try await asset.loadTracks(withMediaType: .video).first,
                    let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
                else {
                    unavailable = true
                    return
                }
                let sourceRange = try await source.load(.timeRange)
                let range = try MiraReelMedia.cutRange(for: clip, seconds: seconds, in: sourceRange)
                video.preferredTransform = try await source.load(.preferredTransform)
                try video.insertTimeRange(range, of: source, at: .zero)
                if let sourceAudio = try await asset.loadTracks(withMediaType: .audio).first,
                    let audio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                    let overlap = try await sourceAudio.load(.timeRange).intersection(range)
                    if overlap.isValid, !overlap.isEmpty {
                        try audio.insertTimeRange(overlap, of: sourceAudio, at: overlap.start - range.start)
                    }
                }
                guard !Task.isCancelled else { return }
                let audio = AVAudioSession.sharedInstance()
                try? audio.setCategory(.playback, mode: .moviePlayback)
                try? audio.setActive(true)
                let preview = AVPlayer(playerItem: AVPlayerItem(asset: composition))
                preview.allowsExternalPlayback = false
                player = preview
            } catch {
                if !Task.isCancelled { unavailable = true }
            }
        }
        .onDisappear { player?.pause() }
    }
}

private struct MiraClipFinderLimitedPicker: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    let onDismiss: () -> Void

    @MainActor final class Coordinator {
        var isShowing = false
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> UIViewController { UIViewController() }

    func updateUIViewController(_ controller: UIViewController, context: Context) {
        guard isPresented, !context.coordinator.isShowing, controller.viewIfLoaded?.window != nil else { return }
        let coordinator = context.coordinator
        coordinator.isShowing = true
        let presenter = controller.parent ?? controller
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: presenter) { _ in
            Task { @MainActor in
                coordinator.isShowing = false
                isPresented = false
                onDismiss()
            }
        }
    }
}
