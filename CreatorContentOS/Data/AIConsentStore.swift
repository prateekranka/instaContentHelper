import Foundation
import Synchronization

enum AIConsentDecision: String, Codable, Equatable, Sendable {
    case accepted
    case declined
}

struct AIConsentRecord: Codable, Equatable, Sendable {
    var consentVersion: String
    var decision: AIConsentDecision
    var decidedAt: String
    var destinationsAcknowledged: [String]
}

enum AIConsentPolicy {
    static let currentVersion = "contenthelper-ai-consent-v1"
    static let destinations = ["deepseek", "openai", "gemini"]

    static func allowsOutbound(_ record: AIConsentRecord?, currentVersion: String = currentVersion) -> Bool {
        MiraAIConsentState.notAsked.handle(.read(record, currentVersion: currentVersion)) == .allowed
    }

    static func hasDeclinedCurrent(_ record: AIConsentRecord?, currentVersion: String = currentVersion) -> Bool {
        MiraAIConsentState.notAsked.handle(.read(record, currentVersion: currentVersion)) == .declined
    }
}

protocol AIConsentStoring: Sendable {
    func load() -> AIConsentRecord?
    func save(_ record: AIConsentRecord)
    func clear()
}

struct UserDefaultsAIConsentStore: AIConsentStoring, @unchecked Sendable {
    let workspaceID: UUID
    let creatorID: UUID
    private let defaults: UserDefaults

    init(
        workspaceID: UUID,
        creatorID: UUID,
        defaults: UserDefaults = .standard
    ) {
        self.workspaceID = workspaceID
        self.creatorID = creatorID
        self.defaults = defaults
    }

    private var key: String {
        "ch-ai-consent.\(workspaceID.uuidString).\(creatorID.uuidString)"
    }

    func load() -> AIConsentRecord? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(AIConsentRecord.self, from: data)
    }

    func save(_ record: AIConsentRecord) {
        guard let data = try? JSONEncoder().encode(record) else { return }
        defaults.set(data, forKey: key)
    }

    func clear() {
        defaults.removeObject(forKey: key)
    }
}

final class InMemoryAIConsentStore: AIConsentStoring, Sendable {
    private let record: Mutex<AIConsentRecord?>

    init(record: AIConsentRecord? = nil) {
        self.record = Mutex(record)
    }

    func load() -> AIConsentRecord? {
        record.withLock { $0 }
    }

    func save(_ record: AIConsentRecord) {
        self.record.withLock { $0 = record }
    }

    func clear() {
        record.withLock { $0 = nil }
    }
}
