import Foundation

@MainActor
enum MiraEditAI {
    static let localRank = MiraEditRank(bestID: 2, reason: "This version gives the opening shot a moment before moving on.")

    static func rank(
        _ versions: [MiraEditVersion], shots: [MiraEditShot], evidence: MiraEditRankInput.Evidence?,
        using service: MiraSupabaseGenerationService?, fixture: Bool, useHistory: Bool = false
    ) async -> MiraEditRank {
        if fixture && shots.count > 1 {
            return MiraEditRank(bestID: 2, reason: "This version starts with a different shot and gets moving sooner.")
        }
        guard let service else { return localRank }
        let input = MiraEditRankInput(versions: versions.map { $0.descriptor(shots: shots) }, evidence: evidence)
        guard let result = try? await service.editRank(input, useHistory: useHistory), versions.contains(where: { $0.id == result.bestID }),
            let reason = result.reason.nilIfBlank else { return localRank }
        return .init(bestID: result.bestID, reason: reason)
    }

    static func propose(
        _ request: String, shots: [MiraEditShot], current: MiraEditSettings,
        using service: MiraSupabaseGenerationService?
    ) async throws -> [MiraEditOperation] {
        if let service {
            let input = MiraEditRequest(request: MiraEditText.bounded(request, to: 500), shots: shots, current: current)
            do { return try await service.editRequest(input).operations }
            catch {
                try Task.checkCancellation()
                let local = localOperations(for: request, shots: shots)
                if !local.isEmpty { return local }
                throw error
            }
        }
        return localOperations(for: request, shots: shots)
    }

    private static func localOperations(for request: String, shots: [MiraEditShot]) -> [MiraEditOperation] {
        let words = request.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        let phrase = words.joined(separator: " ")
        switch phrase {
        case "faster", "make it faster", "speed it up":
            return [.init(type: .pace, value: "fast")]
        case "slower", "calmer", "make it slower", "make it calmer":
            return [.init(type: .pace, value: "calm")]
        case "less text", "less captions", "remove captions":
            return [.init(type: .captions, value: "less")]
        case "more text", "bring back captions", "show captions":
            return [.init(type: .captions, value: "full")]
        case "make me look stronger", "stronger", "zoom in":
            return [.init(type: .emphasis, value: "strong")]
        default:
            guard phrase.hasPrefix("start with ") else { return [] }
            let terms = words.dropFirst(2).filter { !["the", "a", "shot"].contains($0) }
            guard !terms.isEmpty else { return [] }
            let matches = shots.filter { shot in
                let title = shot.title.lowercased()
                return terms.allSatisfy { title.contains($0) }
            }
            return matches.count == 1 ? [.init(type: .opening, shotID: matches[0].id)] : []
        }
    }
}
