import Foundation

struct MiraDocument: Codable, Equatable, Sendable {
    var version = 2
    var profile = MiraProfile()
    var projects: [MiraProject] = []
    var position = MiraPosition()
    var navigation: MiraNavigation?
    var defaultConstraints: MiraConstraints?
    var demoMode = false
    var sequence = 0
    var brandDoc: MiraBrandDocument?
    var instagramResultsPermission: MiraInstagramResultsPermission?
    var deals: [MiraDeal]?
    var dealBriefDraft: MiraDealBriefDraft?
    fileprivate mutating func visitEditExports(_ visit: (inout MiraReelExport) throws -> Void) rethrows {
        for projectIndex in projects.indices {
            guard var delivery = projects[projectIndex].delivery else { continue }
            for board in Array(delivery.plans.keys) {
                guard var plan = delivery.plans[board] else { continue }
                if var export = plan.export {
                    try visit(&export)
                    plan.export = export
                }
                if var draft = plan.editDraft {
                    for index in draft.reviews.indices {
                        try visit(&draft.reviews[index].current.export)
                        if var previous = draft.reviews[index].previous {
                            try visit(&previous.export)
                            draft.reviews[index].previous = previous
                        }
                    }
                    plan.editDraft = draft
                }
                delivery.plans[board] = plan
            }
            projects[projectIndex].delivery = delivery
        }
    }

    func restoredNavigation() -> MiraNavigation {
        func restored(_ path: [MiraRoute]) -> [MiraRoute] {
            var result: [MiraRoute] = []
            for route in path {
                guard let project = projects.first(where: { $0.id == route.projectID }) else { continue }
                var next = route
                switch route {
                case .todayCards:
                    if project.todayCards?.isEmpty != false { continue }
                case .shooting(let id), .done(let id):
                    if project.storyboard == nil { continue }
                    if !project.isApproved {
                        guard project.script != nil else { continue }
                        next = .words(id)
                    }
                case .project, .words: break
                }
                if result.last != next { result.append(next) }
            }
            return result
        }
        if var navigation {
            navigation.today = restored(navigation.today)
            navigation.projects = restored(navigation.projects)
            return navigation
        }
        guard let id = position.projectID, let project = projects.first(where: { $0.id == id }) else {
            return MiraNavigation()
        }
        var path: [MiraRoute] = [.project(id)]
        if position.screen == "shooting", project.storyboard != nil, project.isApproved {
            path.append(.shooting(id))
        }
        return MiraNavigation(today: path)
    }
}
protocol MiraProjectRepository: Sendable {
    func load() async throws -> MiraDocument
    func save(_ document: MiraDocument) async throws
}
protocol MiraCreatorProfileRepository: Sendable {
    func loadProfile() async throws -> MiraProfile
    func saveProfile(_ profile: MiraProfile) async throws
}
actor MiraFileRepository: MiraProjectRepository, MiraCreatorProfileRepository {
    let directory: URL
    private var latestSequence = -1
    private let seedDamagedFixture: Bool
    private let seedDeliveryFixture: Bool
    private let linkDeliveryFixtureDeal: Bool
    private let clipsFixtureDate: Date?
    private let singleShotFixture: Bool

    init(directory: URL, seedDamagedFixture: Bool = false, seedDeliveryFixture: Bool = false, linkDeliveryFixtureDeal: Bool = true,
        clipsFixtureDate: Date? = nil, singleShotFixture: Bool = false) {
        self.directory = directory
        self.seedDamagedFixture = seedDamagedFixture
        self.seedDeliveryFixture = seedDeliveryFixture
        self.linkDeliveryFixtureDeal = linkDeliveryFixtureDeal
        self.clipsFixtureDate = clipsFixtureDate
        self.singleShotFixture = singleShotFixture
    }
    private var file: URL { directory.appendingPathComponent("mira-v2.json") }
    private var backup: URL { directory.appendingPathComponent("mira-backup.json") }
    func load() throws -> MiraDocument {
        let manager = FileManager.default
        let mediaDirectory = directory.appendingPathComponent("Media", isDirectory: true)
        try manager.createDirectory(at: mediaDirectory, withIntermediateDirectories: true)
        try excludeFromBackup(mediaDirectory)
#if DEBUG
        if let clipsFixtureDate, !manager.fileExists(atPath: file.path), !manager.fileExists(atPath: backup.path) {
            let document = MiraClipFinderFixture.document(for: clipsFixtureDate)
            try JSONEncoder().encode(document).write(to: file, options: .withoutOverwriting)
        }
        if seedDeliveryFixture, !manager.fileExists(atPath: file.path), !manager.fileExists(atPath: backup.path) {
            let document = MiraDeliveryFixture.sampleDocument(singleShot: singleShotFixture, linkDeal: linkDeliveryFixtureDeal)
            try JSONEncoder().encode(document).write(to: file, options: .withoutOverwriting)
        }
        if seedDamagedFixture, !manager.fileExists(atPath: file.path), !manager.fileExists(atPath: backup.path) {
            var document = MiraDocument()
            var project = MiraProject()
            project.title = "Recovered sample Reel"
            project.isDemo = true
            document.projects = [project]
            try JSONEncoder().encode(document).write(to: backup, options: .withoutOverwriting)
            try Data("Damaged fixture".utf8).write(to: file, options: .withoutOverwriting)
        }
#endif
        if !manager.fileExists(atPath: file.path) {
            if manager.fileExists(atPath: backup.path) { try restoreBackup() }
            return MiraDocument()
        }
        var doc: MiraDocument
        do {
            doc = try decode(Data(contentsOf: file))
        } catch {
            if let error = error as? MiraError, error == .newerVersion { throw error }
            let quarantined = directory.appendingPathComponent("mira-corrupt-\(UUID().uuidString).json")
            try FileManager.default.copyItem(at: file, to: try privateFolder().appendingPathComponent(quarantined.lastPathComponent))
            try restoreBackup()
        }
        try migrateCaptions(in: doc, at: file)
        if manager.fileExists(atPath: backup.path) {
            let backupData = try Data(contentsOf: backup)
            if let prior = try? decode(backupData) {
                try migrateCaptions(in: prior, at: backup)
            } else {
                try excludeFromBackup(backup)
            }
        }
        doc.visitEditExports { export in
            guard var edit = export.recipe.edit, edit.segments.allSatisfy({ $0.words.isEmpty }) else { return }
            let url = captionFile(export.id)
            guard let data = try? Data(contentsOf: url),
                let words = try? JSONDecoder().decode([[MiraEditWord]].self, from: data),
                words.count == edit.segments.count else { return }
            for index in edit.segments.indices { edit.segments[index].words = words[index] }
            export.recipe.edit = edit
        }
        latestSequence = doc.sequence
        return doc
    }
    private func restoreBackup() throws -> Never {
        let data: Data
        let document: MiraDocument
        do {
            data = try Data(contentsOf: backup)
            document = try decode(data)
        } catch {
            if let error = error as? MiraError, error == .newerVersion { throw error }
            throw MiraLibraryOpenFailure.damaged
        }
        try migrateCaptions(in: document, at: backup)
        try Data(contentsOf: backup).write(to: file, options: .atomic)
        latestSequence = document.sequence
        throw MiraLibraryOpenFailure.restored
    }
    private func decode(_ data: Data) throws -> MiraDocument {
        let raw = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let version = raw?["version"] as? Int ?? 1
        guard version <= 2 else { throw MiraError.newerVersion }
        var migrated = raw ?? [:]
        if version == 1 {
            migrated["version"] = 2
            migrated["sequence"] = migrated["sequence"] ?? 0
            migrated["demoMode"] = migrated["demoMode"] ?? false
            migrated["position"] = migrated["position"] ?? ["screen": "project", "shotIndex": 0]
        }
        return try JSONDecoder().decode(
            MiraDocument.self, from: JSONSerialization.data(withJSONObject: migrated))
    }
    func save(_ document: MiraDocument) throws {
        guard document.sequence > latestSequence else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var clean = document
        var retained: Set<UUID> = []
        _ = try separateCaptions(in: &clean, retaining: &retained)
        let data = try encoded(clean)
        if FileManager.default.fileExists(atPath: file.path) {
            let old = try Data(contentsOf: file)
            let stored = try decode(old)
            if document.sequence <= stored.sequence {
                latestSequence = max(latestSequence, stored.sequence)
                return
            }
            var prior = stored
            let backupData = try separateCaptions(in: &prior, retaining: &retained) ? encoded(prior) : old
            try backupData.write(to: backup, options: .atomic)
        }
        try data.write(to: file, options: .atomic)
        latestSequence = document.sequence
        if let files = try? FileManager.default.contentsOfDirectory(at: captionDirectory, includingPropertiesForKeys: nil) {
            for file in files where file.pathExtension == "json" {
                if let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent), !retained.contains(id) {
                    try? FileManager.default.removeItem(at: file)
                }
            }
        }
    }
    private var captionDirectory: URL { directory.appendingPathComponent("LocalCaptions", isDirectory: true) }

    private func captionFile(_ id: UUID) -> URL { captionDirectory.appendingPathComponent("\(id.uuidString).json") }

    private func excludeFromBackup(_ destination: URL) throws {
        var url = destination
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try url.setResourceValues(flags)
    }

    private func privateFolder() throws -> URL {
        try FileManager.default.createDirectory(at: captionDirectory, withIntermediateDirectories: true)
        try excludeFromBackup(captionDirectory)
        return captionDirectory
    }

    private func encoded(_ doc: MiraDocument) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(doc)
    }

    private func separateCaptions(in doc: inout MiraDocument, retaining ids: inout Set<UUID>) throws -> Bool {
        var changed = false
        try doc.visitEditExports { export in
            guard var edit = export.recipe.edit else { return }
            ids.insert(export.id)
            guard edit.segments.contains(where: { !$0.words.isEmpty }) else { return }
            let url = captionFile(export.id)
            if !FileManager.default.fileExists(atPath: url.path) {
                _ = try privateFolder()
                try JSONEncoder().encode(edit.segments.map(\.words)).write(to: url, options: .atomic)
            }
            for index in edit.segments.indices { edit.segments[index].words = [] }
            export.recipe.edit = edit
            changed = true
        }
        return changed
    }

    private func migrateCaptions(in original: MiraDocument, at url: URL) throws {
        var clean = original
        var retained: Set<UUID> = []
        if try separateCaptions(in: &clean, retaining: &retained) {
            try encoded(clean).write(to: url, options: .atomic)
        }
    }

    func loadProfile() throws -> MiraProfile { try load().profile }
    func saveProfile(_ profile: MiraProfile) throws {
        var document = try load()
        document.profile = profile
        document.sequence += 1
        try save(document)
    }
}
