import AVFoundation
import AVKit
import Observation
import PhotosUI
import SwiftUI

struct MiraDeliveryView: View {
    let store: MiraStore
    let projectID: UUID
    let media: MiraReelMedia
    let onWords: () -> Void
    let onFilm: (Int) -> Void
    let onCheck: () -> Void
    let onWriteNote: () -> Void

    @Environment(\.openURL) private var openURL
    @State private var preview: MiraReelExport?
    @State private var sharedFile: MiraReelExport?
    @State private var showPreviewAfterJoin = false
    @State private var showCaption = false
    @State private var copied = false
    @State private var savingPhotos = false
    @State private var savedPhotoID: UUID?
    @State private var requestedFix: UUID?
    @State private var phone = ""
    @State private var showWhatsAppFallback = false
    @State private var openingWhatsApp = false
    @State private var autoAssembledBoardID: UUID?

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
            if let project = currentProject {
                if !project.isApproved {
                    MiraApproveFirst(onWords: onWords)
                } else if !project.canFilm {
                    MiraUpdateShots(onWords: onWords)
                } else if let board = project.storyboard, !board.shots.isEmpty {
                    deliveryPage(project, board: board)
                }
            }
        }
        .id(gateState)
        .miraBottomAction(whileEditing: true) {
            if let project = store.project(projectID), project.canFilm,
               let deal = store.deliveryDeal(for: project), deal.tracker.brandToldAt == nil {
                switch MiraReelPostState(record: project.deliveryRecord) {
                case .posted(let result), .live(let result):
                    if result.dealID == deal.id {
                        whatsappAction(store.tellBrandState(for: project), deal: deal)
                    }
                default: EmptyView()
                }
            }
        }
        .navigationTitle("Your Reel")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .environment(\.miraTabBarClearance, 0)
        .onChange(of: store.project(projectID)?.currentReelExport) { _, export in
            if showPreviewAfterJoin, let export {
                showPreviewAfterJoin = false
                preview = export
            }
        }
        .onChange(of: store.project(projectID)?.deliveryCaption) { _, _ in
            copied = false
        }
        .fullScreenCover(item: $preview) { export in
            MiraReelPreview(url: media.url(for: export), cuts: export.recipe.cuts)
        }
        .sheet(item: $sharedFile) { export in
            MiraReelShareSheet(url: media.url(for: export))
                .presentationDetents([.medium, .large])
        }
    }

    @ViewBuilder private func deliveryPage(_ project: MiraProject, board: MiraStoryboard) -> some View {
        let join = store.reelJoinState(for: project)
        let post = MiraReelPostState(record: project.deliveryRecord)
        switch post {
        case .posted(let result), .live(let result):
            postedPage(result, state: post, project: project)
        case .ready, .shared:
            switch join {
            case .finished(let export):
                finishedPage(project, export: export, post: post)
            case .rendering:
                MiraTaskHeading(step: .upload)
                MiraHeroCard {
                    HStack(spacing: 12) {
                        ProgressView()
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Assembling your rough cut…").font(.headline)
                            Text("Auto-trimming \(board.shots.count) shots and syncing beat captions.")
                                .font(.subheadline)
                                .foregroundStyle(MiraTheme.secondaryInk)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("mira.delivery.autoAssembling")
            case .needsClips, .ready, .failed:
                let isJoinReady: Bool = if case .ready = join { true } else { false }
                clipsPage(project, board: board, join: join)
                    .task(id: "\(board.id.uuidString)-\(isJoinReady)") {
                        guard isJoinReady,
                              autoAssembledBoardID != board.id,
                              project.currentReelExport == nil,
                              project.deliveryRecipe() != nil,
                              !store.isImportingClips(projectID),
                              !store.isUpdatingDelivery(projectID),
                              !store.isRenderingReel(projectID) else { return }
                        autoAssembledBoardID = board.id
                        store.joinReel(projectID) { recipe in try await media.render(recipe) }
                    }
            }
        }
    }

    @ViewBuilder private func clipsPage(_ project: MiraProject, board: MiraStoryboard, join: MiraReelJoinState) -> some View {
        let record = project.deliveryRecord
        let match = MiraClipMatchState(record: record, board: board)
        MiraTaskHeading(step: .upload)
        MiraGhostReelPreview(
            reel: MiraGhostReel(project: project, board: board, store: store, media: media), placement: .clips)
            .id(board.id)
        let hasFinderPlan = record.plans[board.id]?.finder != nil
        if !hasFinderPlan {
            let count = board.shots.filter { project.filmed.contains($0.id) }.count
            if count > 0 { Text(count == 1 ? "1 clip filmed" : "\(count) clips filmed").font(.title2.bold()) }
        }
        if case .failed(_, let issue) = join { Text(issue).foregroundStyle(.secondary) }
        if store.isImportingClips(projectID) { ProgressView("Adding your clips…") }
        MiraClipFinderPanel(store: store, project: project, board: board, media: media,
            retryJoin: join.nextAction == .retry, manualPlanReady: match.nextAction == .joinReel,
            onFilm: onFilm, onPick: { items, shot in
                importSelection(items, forShot: shot, boardID: board.id)
            }, onJoin: {
                showPreviewAfterJoin = true
                store.joinFoundClips(projectID, boardID: board.id) { recipe in try await media.render(recipe) }
            })
            .id(board.id)
        let voiceoverLines = board.shots.filter { $0.voiceover && !$0.words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if !voiceoverLines.isEmpty {
            MiraVoiceoverCard(
                lines: voiceoverLines.map(\.words),
                saved: record.plans[board.id]?.voiceover,
                media: media,
                disabled: store.isRenderingReel(projectID) || store.isUpdatingDelivery(projectID),
                onSave: { store.saveVoiceover($0, in: projectID, boardID: board.id) },
                onError: { store.reportError($0) }
            )
        }
        if !hasFinderPlan {
            manualClips(project, board: board, match: match, join: join)
        } else {
            if store.deliveryDeal(for: project) == nil {
                let available = store.deals.filter { $0.tracker.postedAt == nil }
                if !available.isEmpty && !project.deliveryRecord.clips.isEmpty {
                    Menu("Link a brand deal") {
                        ForEach(available) { deal in
                            Button(deal.terms.title) { store.linkDeliveryDeal(deal.id, to: projectID) }
                        }
                    }
                }
            }
            caption(project.deliveryCaption)
        }
    }

    @ViewBuilder private func manualClips(
        _ project: MiraProject, board: MiraStoryboard, match: MiraClipMatchState, join: MiraReelJoinState
    ) -> some View {
        if store.deliveryDeal(for: project) == nil {
            let available = store.deals.filter { $0.tracker.postedAt == nil }
            if !available.isEmpty && !project.deliveryRecord.clips.isEmpty {
                Menu("Link a brand deal") {
                    ForEach(available) { deal in
                        Button(deal.terms.title) { store.linkDeliveryDeal(deal.id, to: projectID) }
                    }
                }
            }
        } else if let deal = store.deliveryDeal(for: project) {
            Text(deal.terms.title).foregroundStyle(.secondary)
        }
        #if DEBUG
        if project.isDemo, MiraDeliveryFixture.isEnabled, !store.isImportingClips(projectID) {
            Button("Add sample clips") { importFixtures(board.id) }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("mira.delivery.fixtures")
        }
        #endif
        if !project.deliveryRecord.clips.isEmpty {
            ForEach(Array(board.shots.enumerated()), id: \.element.id) { index, shot in
                clipRow(shot, index: index, record: project.deliveryRecord, boardID: board.id)
            }
        }
        if match.nextAction == .joinReel, project.deliveryRecipe() != nil {
            Button(join.nextAction == .retry ? "Try joining again" : match.nextAction.title) {
                showPreviewAfterJoin = true
                store.joinReel(projectID) { recipe in try await media.render(recipe) }
            }
            .buttonStyle(MiraPrimaryStyle())
            .disabled(store.isImportingClips(projectID) || store.isUpdatingDelivery(projectID))
            .accessibilityIdentifier("mira.delivery.join")
        }
        if project.deliveryRecord.clips.isEmpty, !showCaption {
            Button("Your caption") { showCaption = true }
                .buttonStyle(.plain).font(.subheadline)
                .accessibilityIdentifier("mira.delivery.showCaption")
        } else {
            caption(project.deliveryCaption)
        }
    }

    private func clipRow(_ shot: MiraShot, index: Int, record: MiraDelivery, boardID: UUID) -> some View {
        let clipID = record.plans[boardID]?.assignments[shot.id]
        let matched = record.clips.first { $0.id == clipID }
        return MiraFeedCard {
            Text("Shot \(index + 1) · \(shot.editedSeconds) sec").font(.headline)
            Text(shot.purpose)
            if let matched {
                Text(matched.name).accessibilityIdentifier("mira.delivery.clip.\(index + 1)")
                Text("\(matched.usableSeconds.formatted(.number.precision(.fractionLength(1)))) sec")
                    .foregroundStyle(.secondary)
                if matched.usableSeconds + 0.05 < Double(shot.editedSeconds) {
                    Text("This clip is too short. Choose a longer clip.")
                }
            } else {
                Text("No clip yet").foregroundStyle(.secondary)
            }
            Menu(matched == nil ? "Choose clip" : "Swap clip") {
                ForEach(record.clips) { clip in
                    let other = record.plans[boardID]?.assignments.first { $0.value == clip.id && $0.key != shot.id }
                    Button(other == nil ? clip.name : "\(clip.name) · swap") {
                        store.assignClip(clip.id, to: shot.id, in: projectID)
                    }
                }
            }
            .disabled(store.isImportingClips(projectID) || store.isUpdatingDelivery(projectID))
            .accessibilityIdentifier("mira.delivery.swap.\(index + 1)")
        }
    }

    @ViewBuilder private func finishedPage(_ project: MiraProject, export: MiraReelExport, post: MiraReelPostState) -> some View {
        let totalSeconds = export.recipe.cuts.reduce(0) { $0 + $1.seconds }
        let syncedCount = export.recipe.cuts.filter { $0.syncedCaption != nil }.count
        MiraTaskHeading(step: .deliver)
        MiraHeroCard {
            HStack {
                Text("Rough cut ready")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(MiraTheme.paper)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(MiraTheme.ink, in: Capsule())
                Spacer()
                Text("\(export.recipe.cuts.count) shots · \(totalSeconds)s")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(MiraTheme.secondaryInk)
            }
            if syncedCount > 0 {
                Label("Auto-trimmed with \(syncedCount) synced beat \(syncedCount == 1 ? "caption" : "captions")",
                      systemImage: "captions.bubble")
                    .font(.subheadline)
                    .foregroundStyle(MiraTheme.secondaryInk)
            }
            Button(MiraNextAction.previewReel.title) { preview = export }
                .buttonStyle(MiraPrimaryStyle())
            Button(savedPhotoID == export.id ? "Saved to Photos" : "Save to Photos") {
                saveToPhotos(export)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .frame(maxWidth: .infinity)
            .disabled(savingPhotos || savedPhotoID == export.id)
            .accessibilityIdentifier("mira.delivery.savePhotos")
        }
        .accessibilityIdentifier("mira.delivery.roughCutCard")
        caption(project.deliveryCaption)
        if let deal = store.deliveryDeal(for: project), !deal.terms.checklist.isEmpty {
            let brief = store.deliveryBriefState(for: project, deal: deal)
            briefSection(brief, deal: deal)
            if case .reviewed = brief { shareSection(project, export: export, post: post) }
        } else {
            shareSection(project, export: export, post: post)
        }
        DisclosureGroup("Review clip matches & captions") {
            if let board = project.storyboard {
                ForEach(Array(board.shots.enumerated()), id: \.element.id) { index, shot in
                    clipRow(shot, index: index, record: project.deliveryRecord, boardID: board.id)
                }
            }
        }
    }

    @ViewBuilder private func briefSection(_ state: MiraDeliveryBriefState, deal: MiraDeal) -> some View {
        MiraSectionTitle(text: "\(deal.terms.title) brief check")
        switch state {
        case .checking:
            ProgressView("Checking the brief…")
        case .reviewed(let review):
            ForEach(deal.terms.checklist) { item in
                if let check = review.checks?.first(where: { $0.id == item.id }) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(item.text).font(.headline)
                        Text(check.status.title).accessibilityIdentifier("mira.delivery.check.\(item.kind.rawValue).\(item.id)")
                        if let text = check.fix?.text, check.status == .canFix {
                            Text(text)
                            Button("Apply this fix") {
                                store.applyDeliveryFix(item.id, to: projectID) { recipe in
                                    try await media.render(recipe)
                                }
                                requestedFix = item.id
                            }
                            .buttonStyle(.bordered)
                            .disabled(store.isUpdatingDelivery(projectID))
                            .accessibilityLabel("Apply fix for \(item.text)")
                        }
                        if requestedFix == item.id, check.status == .met {
                            Text(item.requiredText.map { "I added \($0)." } ?? "I added the text.")
                                .accessibilityIdentifier("mira.delivery.adjustment")
                        }
                    }
                }
            }
            if store.isUpdatingDelivery(projectID) {
                ProgressView("Updating your Reel…")
            }
        case .unchecked, .interrupted, .rejected:
            switch state {
            case .interrupted(let review), .rejected(let review):
                if let issue = review.issue { Text(issue).foregroundStyle(.secondary) }
            default: EmptyView()
            }
            Button(state.nextAction.title, action: onCheck)
                .buttonStyle(MiraPrimaryStyle())
                .accessibilityIdentifier("mira.delivery.brief")
        }
    }

    @ViewBuilder private func shareSection(_ project: MiraProject, export: MiraReelExport, post: MiraReelPostState) -> some View {
        if case .shared = post, project.delivery?.sharedExportID == export.id {
            MiraSectionTitle(text: "Did you post it?")
            Button(post.nextAction.title) { store.confirmReelPost(projectID) }
                .buttonStyle(MiraPrimaryStyle())
                .accessibilityIdentifier("mira.delivery.posted")
                .disabled(store.isUpdatingDelivery(projectID))
        }
        let share = Button(MiraNextAction.shareReel.title) {
            UIPasteboard.general.string = project.deliveryCaption
            store.recordReelShare(projectID, exportID: export.id)
            sharedFile = export
        }
        deliveryButton(share, prominent: project.delivery?.sharedExportID != export.id)
            .disabled(store.isUpdatingDelivery(projectID))
            .accessibilityIdentifier("mira.delivery.instagram")
        Button("Save & open Instagram") {
            saveAndOpenInstagram(project: project, export: export)
        }
        .buttonStyle(.bordered)
        .disabled(store.isUpdatingDelivery(projectID) || savingPhotos)
        .accessibilityIdentifier("mira.delivery.saveAndOpenInstagram")
        Text("Mira copies your caption. Choose Instagram in the share sheet, or save to Photos and open Instagram.")
            .font(.footnote).foregroundStyle(.secondary)
        if project.delivery?.sharedExportID == export.id {
            Button("Open Instagram") {
                openURL(URL(string: "instagram://app")!) { opened in
                    if !opened { store.reportError("Instagram is unavailable. Your Reel is saved in Mira.") }
                }
            }
            .buttonStyle(.bordered)
            Text("If Instagram is missing from the share sheet, save the Reel to Photos and select it in Instagram.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func postedPage(_ result: MiraPostedReel, state: MiraReelPostState, project: MiraProject) -> some View {
        if case .live = state {
            MiraSectionTitle(text: "You're live")
            if let link = result.link { Link("View on Instagram", destination: link) }
        } else {
            MiraSectionTitle(text: "Posted")
            Text("Mira recorded that you posted the Reel.")
        }
        if let deal = store.deliveryDeal(for: project), result.dealID == deal.id {
            if deal.tracker.brandToldAt != nil {
                MiraSectionTitle(text: "Brand told")
            } else {
                noteSection(store.tellBrandState(for: project), deal: deal)
            }
        }
        if let export = project.currentReelExport {
            Button("Watch your Reel") { preview = export }.buttonStyle(.bordered)
        }
    }

    @ViewBuilder private func noteSection(_ state: MiraTellBrandState, deal: MiraDeal) -> some View {
        switch state {
        case .needsNote, .interrupted, .rejected:
            switch state {
            case .interrupted(let note), .rejected(let note):
                if let issue = note.issue { Text(issue).foregroundStyle(.secondary) }
            default: EmptyView()
            }
            Button(state.nextAction.title, action: onWriteNote)
                .buttonStyle(MiraPrimaryStyle())
                .accessibilityIdentifier("mira.delivery.note")
        case .writing:
            ProgressView("Writing your WhatsApp note…")
        case .draft(let note), .opened(let note):
            if let message = note.message {
                MiraSectionTitle(text: "Your WhatsApp note")
                Text(message).textSelection(.enabled).accessibilityIdentifier("mira.delivery.whatsapp.note")
                Button("Copy note") { UIPasteboard.general.string = message }.buttonStyle(.bordered)
                MiraTextInput(title: "Brand’s WhatsApp number with country code", text: $phone)
                    .textContentType(.telephoneNumber)
                    .keyboardType(.numbersAndPunctuation)
                    .accessibilityIdentifier("mira.delivery.whatsapp.phone")
                MiraInlineAction { sendWhatsAppButton(note, message: message, deal: deal) }
                if showWhatsAppFallback, let url = whatsAppURL(message: message, scheme: "https") {
                    Text("WhatsApp is unavailable. You can copy the note or open this link.")
                    Button("Open WhatsApp link") {
                        openURL(url) { opened in
                            if opened { store.markDeliveryNoteOpened(projectID, jobID: note.job.id) }
                        }
                    }
                    .accessibilityIdentifier("mira.delivery.whatsapp.link")
                    #if DEBUG
                    if MiraDeliveryFixture.isEnabled {
                        Text(url.absoluteString).accessibilityIdentifier("mira.delivery.whatsapp.fixtureURL")
                    }
                    #endif
                }
                if case .opened = state {
                    MiraSectionTitle(text: "Did you send it?")
                    Button(state.nextAction.title) { store.confirmDeliveryNote(projectID) }
                        .buttonStyle(MiraPrimaryStyle())
                        .accessibilityIdentifier("mira.delivery.sent")
                }
            }
        case .sent:
            MiraSectionTitle(text: "Brand told")
        }
    }

    @ViewBuilder private func whatsappAction(_ state: MiraTellBrandState, deal: MiraDeal) -> some View {
        switch state {
        case .draft(let note), .opened(let note):
            if let message = note.message { sendWhatsAppButton(note, message: message, deal: deal) }
        default: EmptyView()
        }
    }

    private func sendWhatsAppButton(_ note: MiraBrandMessage, message: String, deal: MiraDeal) -> some View {
        Button("Send to \(deal.terms.title)") { openWhatsApp(note, message: message) }
            .buttonStyle(MiraPrimaryStyle())
            .disabled(whatsAppURL(message: message, scheme: "whatsapp") == nil || openingWhatsApp)
            .accessibilityIdentifier("mira.delivery.whatsapp")
    }

    @ViewBuilder private func caption(_ caption: String) -> some View {
        MiraSectionTitle(text: "Your caption")
        if caption.isEmpty {
            Text("No caption yet")
        } else {
            Text(caption).textSelection(.enabled).accessibilityIdentifier("mira.delivery.caption")
            Button(copied ? "Copied" : "Copy caption") {
                UIPasteboard.general.string = caption
                copied = true
            }.buttonStyle(.bordered).accessibilityIdentifier("mira.done.copy")
        }
    }

    private func importSelection(_ items: [PhotosPickerItem], forShot shotID: UUID?, boardID: UUID) {
        guard !items.isEmpty, let project = store.project(projectID), let board = project.storyboard,
            board.id == boardID else { return }
        store.importClips(projectID, board.id, forShot: shotID) {
            let record = project.deliveryRecord
            let assigned = Set(record.plans[board.id]?.assignments.values.map { $0 } ?? [])
            let known = record.clips.filter { $0.photoTrim == nil || (shotID == nil && assigned.contains($0.id)) }
            if shotID != nil, let sourceID = items.first?.itemIdentifier,
                let existing = known.first(where: { $0.sourceID == sourceID }) { return [existing] }
            let minimumDuration = shotID.flatMap { id in board.shots.first { $0.id == id }?.editedSeconds }
            return try await media.importClips(items, known: known, minimumDuration: minimumDuration) {
                store.reportError($0)
            }
        }
    }

    #if DEBUG
    private func importFixtures(_ boardID: UUID) {
        store.importClips(projectID, boardID) {
            var clips: [MiraClip] = []
            let names = DebugLaunchConfiguration.isEnabled("MCO_QA_GHOST_ONE_CLIP")
                ? ["E4FixtureShort"] : ["E4FixtureLong", "E4FixtureMedium", "E4FixtureShort"]
            for name in names {
                guard let file = Bundle.main.url(forResource: name, withExtension: "mp4") else {
                    throw MiraError.invalid("The bundled clip is missing.")
                }
                clips.append(try await media.copyClip(file, name: name, sourceID: nil))
            }
            return clips
        }
    }
    #endif

    private func saveAndOpenInstagram(project: MiraProject, export: MiraReelExport) {
        UIPasteboard.general.string = project.deliveryCaption
        copied = true
        savingPhotos = true
        Task {
            defer { savingPhotos = false }
            if savedPhotoID != export.id {
                do {
                    try await media.saveToPhotos(export)
                    savedPhotoID = export.id
                } catch {
                    store.reportError(error.localizedDescription)
                    return
                }
            }
            guard let instagramURL = URL(string: "instagram://app") else { return }
            openURL(instagramURL) { opened in
                if opened {
                    store.recordReelShare(projectID, exportID: export.id)
                } else {
                    store.reportError("Instagram is unavailable. Your Reel is saved to Photos.")
                }
            }
        }
    }

    private func saveToPhotos(_ export: MiraReelExport) {
        savingPhotos = true
        Task {
            defer { savingPhotos = false }
            do {
                try await media.saveToPhotos(export)
                savedPhotoID = export.id
            } catch {
                store.reportError(error.localizedDescription)
            }
        }
    }

    private func openWhatsApp(_ note: MiraBrandMessage, message: String) {
        guard let url = whatsAppURL(message: message, scheme: "whatsapp") else { return }
        openingWhatsApp = true
        openURL(url) { opened in
            openingWhatsApp = false
            showWhatsAppFallback = !opened
            if opened { store.markDeliveryNoteOpened(projectID, jobID: note.job.id) }
        }
    }

    private func whatsAppURL(message: String, scheme: String) -> URL? {
        let allowed = CharacterSet(charactersIn: "+0123456789 ()-")
        guard phone.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        var digits = phone.filter { "0123456789".contains($0) }
        while digits.first == "0" { digits.removeFirst() }
        if digits.count == 10 && !phone.contains("+") {
            let region = Locale.current.region?.identifier.uppercased()
            if region == "IN" { digits = "91" + digits }
            else if region == "US" || region == "CA" { digits = "1" + digits }
        }
        guard (7...15).contains(digits.count), digits.first != "0" else { return nil }
        var url = URLComponents()
        url.scheme = scheme
        url.host = scheme == "https" ? "wa.me" : "send"
        url.path = scheme == "https" ? "/\(digits)" : ""
        url.queryItems = (scheme == "https" ? [] : [URLQueryItem(name: "phone", value: digits)])
            + [URLQueryItem(name: "text", value: message)]
        return url.url
    }
}

@ViewBuilder
private func deliveryButton(_ control: some View, prominent: Bool) -> some View {
    if prominent {
        control.buttonStyle(MiraPrimaryStyle())
    } else {
        control.buttonStyle(.bordered)
    }
}

private struct MiraReelPreview: View {
    let url: URL
    let cuts: [MiraRenderRecipe.Cut]
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?

    private var segments: [MiraTimelineSegment] {
        cuts.enumerated().map { index, cut in
            MiraTimelineSegment(
                id: index + 1,
                label: "Shot \(index + 1)",
                duration: Double(max(1, cut.seconds)),
                isFilmed: true
            )
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Your Reel is ready").font(.headline)
                Spacer()
                Button("Close") { dismiss() }.buttonStyle(.bordered)
            }
            .padding(.horizontal)
            VideoPlayer(player: player)
                .accessibilityIdentifier("mira.delivery.player")
            MiraAVPlayerScrubber(
                player: player,
                segments: segments,
                accessibilityID: "mira.delivery.player.scrubber"
            )
            .padding(.horizontal)
            .padding(.bottom, 8)
        }
        .background(.black)
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .task {
            let audio = AVAudioSession.sharedInstance()
            try? audio.setCategory(.playback, mode: .moviePlayback)
            try? audio.setActive(true)
            let playback = AVPlayer(url: url)
            player = playback
            playback.play()
        }
        .onDisappear { player?.pause() }
    }
}

private struct MiraReelShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

@MainActor @Observable
private final class MiraVoiceoverRecorder {
    private(set) var isRecording = false
    private(set) var elapsed = 0
    private var recorder: AVAudioRecorder?
    private var activeURL: URL?
    private var timer: Task<Void, Never>?

    func start() async throws {
        guard !isRecording else { return }
        let allowed = await AVAudioApplication.requestRecordPermission()
        guard allowed else {
            throw MiraError.invalid("Allow microphone access in Settings to record your voiceover.")
        }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .spokenAudio, options: [.defaultToSpeaker])
        try session.setActive(true)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mira-vo-\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        let audioRecorder = try AVAudioRecorder(url: url, settings: settings)
        guard audioRecorder.record() else {
            throw MiraError.invalid("Could not start recording. Try again.")
        }
        recorder = audioRecorder
        activeURL = url
        elapsed = 0
        isRecording = true
        timer = Task { [weak self] in
            for second in 1...90 {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, self.isRecording else { return }
                self.elapsed = second
            }
            _ = self?.stop()
        }
    }

    func stop() -> URL? {
        timer?.cancel()
        timer = nil
        recorder?.stop()
        recorder = nil
        isRecording = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        let finished = activeURL
        activeURL = nil
        return finished
    }
}

private struct MiraVoiceoverCard: View {
    let lines: [String]
    let saved: MiraVoiceoverClip?
    let media: MiraReelMedia
    let disabled: Bool
    let onSave: (MiraVoiceoverClip?) -> Void
    let onError: (String) -> Void
    @State private var recorder = MiraVoiceoverRecorder()
    @State private var saving = false

    var body: some View {
        MiraFeedCard {
            MiraSectionTitle(text: "Voiceover")
            Text(lines.joined(separator: " "))
                .font(.body)
            if recorder.isRecording {
                Text("Recording · \(recorder.elapsed)s")
                    .font(.headline.monospacedDigit())
                Button("Stop recording") { stopAndSave() }
                    .buttonStyle(MiraPrimaryStyle())
                    .accessibilityIdentifier("mira.delivery.voiceover.stop")
            } else if saving {
                ProgressView("Saving voiceover…")
            } else {
                if let saved {
                    Text("Voiceover ready (\(Int(saved.seconds.rounded())) sec)")
                        .font(.callout).foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        Button("Record again") { startRecording() }
                            .buttonStyle(.bordered).controlSize(.large)
                        Button("Remove", role: .destructive) { onSave(nil) }
                            .buttonStyle(.bordered).controlSize(.large)
                    }
                    .disabled(disabled)
                } else {
                    Button("Record voiceover") { startRecording() }
                        .buttonStyle(.bordered).controlSize(.large)
                        .disabled(disabled)
                        .accessibilityIdentifier("mira.delivery.voiceover.record")
                }
            }
        }
        .onDisappear {
            if let leftover = recorder.stop() { try? FileManager.default.removeItem(at: leftover) }
        }
    }

    private func startRecording() {
        Task {
            do { try await recorder.start() }
            catch { onError(error.localizedDescription) }
        }
    }

    private func stopAndSave() {
        guard let url = recorder.stop() else { return }
        saving = true
        Task {
            defer {
                saving = false
                try? FileManager.default.removeItem(at: url)
            }
            do {
                let clip = try await media.copyVoiceover(url)
                onSave(clip)
            } catch {
                onError(error.localizedDescription)
            }
        }
    }
}
