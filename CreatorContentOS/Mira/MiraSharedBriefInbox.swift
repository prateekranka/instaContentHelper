import Foundation

struct MiraSharedBrief: Codable, Identifiable {
    let id: UUID
    let text: String
    let sharedAt: Date
}

enum MiraSharedBriefInbox {
    static func enqueue(_ text: String) throws {
        let inbox = try directory()
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let brief = MiraSharedBrief(id: UUID(), text: text, sharedAt: Date())
        try JSONEncoder().encode(brief).write(
            to: itemURL(brief.id, in: inbox), options: [.atomic, .completeFileProtection])
    }

    static func pending(matching text: String? = nil) throws -> [MiraSharedBrief] {
        let inbox = try directory()
        guard FileManager.default.fileExists(atPath: inbox.path) else { return [] }
        let files = try FileManager.default.contentsOfDirectory(
            at: inbox, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        let decoder = JSONDecoder()
        var items: [MiraSharedBrief] = []
        for url in files where url.pathExtension == "json" {
            do {
                let item = try decoder.decode(MiraSharedBrief.self, from: Data(contentsOf: url))
                if text == nil || item.text == text { items.append(item) }
            } catch {
                try? FileManager.default.removeItem(at: url)
            }
        }
        return items.sorted {
            if $0.sharedAt == $1.sharedAt { return $0.id.uuidString < $1.id.uuidString }
            return $0.sharedAt < $1.sharedAt
        }
    }

    static func markImported(_ id: UUID) throws {
        let inbox = try directory()
        let file = itemURL(id, in: inbox)
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        let imported = inbox.appendingPathComponent("Imported", isDirectory: true)
        try FileManager.default.createDirectory(at: imported, withIntermediateDirectories: true)
        let destination = itemURL(id, in: imported)
        if FileManager.default.fileExists(atPath: destination.path) {
            try? FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: file, to: destination)
        pruneImported(in: imported)
    }

    private static func pruneImported(in directory: URL) {
        let cutoff = Date().addingTimeInterval(-7 * 86_400)
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles)
        else { return }
        for url in urls where url.pathExtension == "json" {
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if modified < cutoff { try? FileManager.default.removeItem(at: url) }
        }
    }

    private static func itemURL(_ id: UUID, in directory: URL) -> URL {
        directory.appendingPathComponent(id.uuidString + ".json")
    }

    private static func directory() throws -> URL {
        guard let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: "group.com.prateekranka.creatorcontenthelper")
        else { throw CocoaError(.fileNoSuchFile) }
        return container.appendingPathComponent("Mira Shared Briefs", isDirectory: true)
    }
}
