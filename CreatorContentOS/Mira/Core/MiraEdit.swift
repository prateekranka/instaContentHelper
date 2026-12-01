import Foundation

enum MiraEditText {
    static func bounded(_ value: String, to limit: Int) -> String {
        MiraBriefCheckInput.limit(value, limit).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct MiraEditWord: Codable, Hashable, Sendable {
    let text: String
    let start: Double
    let end: Double
}

struct MiraEditTimeline: Codable, Equatable, Sendable {
    struct Segment: Codable, Equatable, Sendable {
        let sourceIndex: Int
        let duration: Double
        let punch: Double?
        var words: [MiraEditWord]
    }

    var segments: [Segment]
    let hook: String
    let showShotText: Bool
    let zoom: Double
    let coverTime: Double

    var duration: Double { segments.reduce(0) { $0 + $1.duration } }
}

struct MiraEditSource: Identifiable, Sendable {
    let id: UUID
    let boardID: UUID
    let recipe: MiraRenderRecipe
    let shots: [MiraEditShot]
}

struct MiraEditVersion: Codable, Equatable, Identifiable, Sendable {
    let id: Int
    let initial: MiraEditSettings
    let hook: String
}

struct MiraEditTake: Codable, Equatable, Sendable {
    let settings: MiraEditSettings
    var export: MiraReelExport
}

struct MiraEditReview: Codable, Equatable, Identifiable, Sendable {
    let version: MiraEditVersion
    var current: MiraEditTake
    var previous: MiraEditTake?
    var id: Int { version.id }
}

struct MiraEditDraft: Codable, Equatable, Sendable {
    var reviews: [MiraEditReview]
    var position: Int

    func matches(_ recipe: MiraRenderRecipe) -> Bool {
        reviews.count == 3 && reviews.indices.contains(position)
            && reviews.allSatisfy { $0.current.export.recipe.sourceRecipe == recipe }
    }
}

struct MiraEditShot: Codable, Equatable, Sendable, Identifiable {
    let id: UUID
    let title: String
}

struct MiraEditSettings: Codable, Equatable, Sendable {
    enum Pace: String, Codable, Sendable {
        case fast, balanced, calm

        var fraction: Double {
            switch self {
            case .fast: 0.64
            case .balanced: 0.80
            case .calm: 0.97
            }
        }
    }

    enum Captions: String, Codable, Sendable { case full, less }
    enum Emphasis: String, Codable, Sendable { case normal, strong }

    var openingShotID: UUID
    var pace: Pace
    var captions: Captions = .full
    var emphasis: Emphasis = .normal

    func applying(_ operations: [MiraEditOperation], shots: [MiraEditShot]) -> Self? {
        guard operations.count <= 4, Set(operations.map(\.type)).count == operations.count else { return nil }
        var settings = self
        for operation in operations {
            switch operation.type {
            case .pace:
                guard let pace = operation.value.flatMap(Pace.init(rawValue:)) else { return nil }
                settings.pace = pace
            case .captions:
                guard let captions = operation.value.flatMap(Captions.init(rawValue:)) else { return nil }
                settings.captions = captions
            case .opening:
                guard let shotID = operation.shotID, shots.contains(where: { $0.id == shotID }) else { return nil }
                settings.openingShotID = shotID
            case .emphasis:
                guard let emphasis = operation.value.flatMap(Emphasis.init(rawValue:)) else { return nil }
                settings.emphasis = emphasis
            }
        }
        return settings
    }
}

struct MiraEditOperation: Decodable, Sendable {
    enum Kind: String, Decodable, Sendable { case pace, captions, opening, emphasis }
    let type: Kind
    var value: String? = nil
    var shotID: UUID? = nil
}

struct MiraEditRankInput: Codable, Equatable, Sendable {
    struct Evidence: Codable, Equatable, Sendable {
        enum Source: String, Codable, Sendable { case history, recent }
        let source: Source
        let notes: String
    }

    struct Version: Codable, Equatable, Sendable {
        let id: Int
        let opening: String
        let hook: String
        let pace: MiraEditSettings.Pace
    }

    var operation = "editRank"
    let versions: [Version]
    let evidence: Evidence?
}

struct MiraEditRank: Decodable, Sendable {
    let bestID: Int
    let reason: String
}

struct MiraEditRequest: Codable, Equatable, Sendable {
    var operation = "editRequest"
    let request: String
    let shots: [MiraEditShot]
    let current: MiraEditSettings
}

struct MiraEditProposal: Decodable, Sendable {
    let operations: [MiraEditOperation]
}
