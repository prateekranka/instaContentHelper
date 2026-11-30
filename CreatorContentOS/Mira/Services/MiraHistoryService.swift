import Foundation
import Observation

struct MiraHistoryStatus: Decodable, Equatable {
    enum Decision: String, Decodable {
        case pending, allowed, declined
    }

    struct Point: Decodable, Equatable {
        let text: String
        let example: String?
        let exampleURL: URL?
    }

    let available: Bool
    let decision: Decision
    let stage: String?
    let processed: Int
    let total: Int
    let watchProcessed: Int?
    let watchTotal: Int?
    let commentsMissing: Bool
    let points: [Point]
    let revision: Int
    let candidates: [String]
    let poolPending: Bool
    let issue: String?

    var isReading: Bool {
        available && decision == .allowed && stage != nil && stage != "complete" && issue != "instagram_reconnect"
    }

    var isWatching: Bool { isReading && stage == "watch" }

    var progressText: String {
        if isWatching {
            if let watchProcessed, let watchTotal {
                return "Mira is watching your Reels… \(watchProcessed) of \(watchTotal)"
            }
            return "Mira is watching your Reels…"
        }
        if stage == "summary" { return "Mira is writing what works for you…" }
        if total > 0 { return "Mira is reading your posts… \(processed) of \(total)" }
        return "Mira is reading your posts…"
    }
}

struct MiraHistoryService {
    let session: PairedDeviceSession

    enum Action {
        case status, allow(String), decline, pause, approvePool
        case change(index: Int, text: String, revision: Int)
    }

    struct Reel: Decodable {
        let runID: UUID
        let index: Int
        let mediaURL: URL?
        let frameLimit: Int
    }

    private struct NextReel: Decodable {
        let item: Reel?
    }

    private struct Request: Encodable {
        let creatorID: UUID
        let action: String
        var consentVersion: Int?
        var niche: String?
        var index: Int?
        var text: String?
        var revision: Int?
        var runID: UUID?
        var frames: [String]?
        var transcript: String?
    }

    enum Failure: LocalizedError {
        case unavailable, changed

        var errorDescription: String? {
            switch self {
            case .unavailable: "Mira couldn’t save this. Try again in a moment."
            case .changed: "This page changed. Choose the point again."
            }
        }
    }

    func send(_ action: Action) async throws -> MiraHistoryStatus {
        let body: Request = switch action {
        case .status:
            Request(creatorID: session.creatorID, action: "status")
        case .allow(let niche):
            Request(creatorID: session.creatorID, action: "allow", consentVersion: 2, niche: niche.nilIfBlank)
        case .decline:
            Request(creatorID: session.creatorID, action: "decline")
        case .pause:
            Request(creatorID: session.creatorID, action: "pause")
        case .approvePool:
            Request(creatorID: session.creatorID, action: "approvePool")
        case .change(let index, let text, let revision):
            Request(creatorID: session.creatorID, action: "change", index: index, text: text, revision: revision)
        }
        return try JSONDecoder().decode(MiraHistoryStatus.self, from: await post(body, timeout: 15))
    }

    func nextReel() async throws -> Reel? {
        let body = Request(creatorID: session.creatorID, action: "nextReel")
        return try JSONDecoder().decode(NextReel.self, from: await post(body, timeout: 20)).item
    }

    func submit(_ reel: Reel, frames: [String], transcript: String?) async throws {
        let body = Request(
            creatorID: session.creatorID, action: "submitReel", index: reel.index,
            runID: reel.runID, frames: frames, transcript: transcript)
        _ = try await post(body, timeout: 60)
    }

    private func post(_ body: Request, timeout: TimeInterval) async throws -> Data {
        let url = session.projectURL.appendingPathComponent("functions/v1/mira-history")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue(session.publishableKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(session.publishableKey)", forHTTPHeaderField: "Authorization")
        request.setValue(session.deviceToken, forHTTPHeaderField: "x-mco-device-token")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        request.httpBody = try encoder.encode(body)

        try Task.checkCancellation()
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw Failure.unavailable }
        if http.statusCode == 409 { throw Failure.changed }
        guard (200...299).contains(http.statusCode) else { throw Failure.unavailable }
        return data
    }

    #if DEBUG
    static var fixtureSession: PairedDeviceSession? {
        guard DebugLaunchFlags.forceFixtureUI, DebugLaunchConfiguration.fixtureSession != nil,
            DebugLaunchConfiguration.isEnabled("MCO_QA_HISTORY"),
            let endpoint = DebugLaunchConfiguration.value(for: "MCO_QA_D2_ENDPOINT"),
            let url = URL(string: endpoint), url.scheme == "https", url.host != nil,
            let id = UUID(uuidString: "E6000000-0000-4000-8000-000000000001")
        else { return nil }
        return PairedDeviceSession(
            projectURL: url, publishableKey: "fixture", workspaceID: id, creatorID: id, memberID: id,
            deviceInstallationID: id, deviceToken: "fixture", memberRole: "fixture", pairedAt: .distantPast)
    }
    #endif
}

@MainActor @Observable
final class MiraHistoryModel {
    private(set) var session: PairedDeviceSession?
    private(set) var status: MiraHistoryStatus?
    private(set) var isSaving = false
    private var requestID = UUID()

    func use(_ session: PairedDeviceSession?) {
        guard self.session != session else { return }
        requestID = UUID()
        self.session = session
        status = nil
        isSaving = false
    }

    func refresh(for session: PairedDeviceSession) async {
        guard self.session == session, !isSaving, !Task.isCancelled else { return }
        let id = UUID()
        requestID = id
        do {
            let received = try await MiraHistoryService(session: session).send(.status)
            if requestID == id, !Task.isCancelled { status = received }
        } catch {}
    }

    func save(_ action: MiraHistoryService.Action, for session: PairedDeviceSession) async throws -> Bool {
        guard self.session == session, !isSaving, !Task.isCancelled else { return false }
        let id = UUID()
        requestID = id
        isSaving = true
        do {
            let received = try await MiraHistoryService(session: session).send(action)
            guard requestID == id else { return false }
            status = received
            isSaving = false
            return true
        } catch {
            guard requestID == id else { return false }
            isSaving = false
            if case MiraHistoryService.Failure.changed = error {
                await refresh(for: session)
                throw error
            }
            throw MiraHistoryService.Failure.unavailable
        }
    }
}
