import BackgroundTasks
import CryptoKit
import Foundation
import Observation
import UIKit
import UserNotifications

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
    var decision: Decision
    let connectionVersion: String?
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
        case status, allow(String), decline, pause, approvePool([String])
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
        var connectionVersion: String?
        var handles: [String]?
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
            case .changed: "This page changed. Review it again."
            }
        }
    }

    func send(_ action: Action, connectionVersion: String? = nil) async throws -> MiraHistoryStatus {
        let body: Request = switch action {
        case .status:
            Request(creatorID: session.creatorID, action: "status")
        case .allow(let niche):
            Request(creatorID: session.creatorID, action: "allow", connectionVersion: connectionVersion, consentVersion: 2, niche: niche.nilIfBlank)
        case .decline:
            Request(creatorID: session.creatorID, action: "decline", connectionVersion: connectionVersion)
        case .pause:
            Request(creatorID: session.creatorID, action: "pause")
        case .approvePool(let handles):
            Request(creatorID: session.creatorID, action: "approvePool", connectionVersion: connectionVersion, handles: handles)
        case .change(let index, let text, let revision):
            Request(creatorID: session.creatorID, action: "change", connectionVersion: connectionVersion, index: index, text: text, revision: revision)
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
            ["1", "notifications"].contains(DebugLaunchConfiguration.value(for: "MCO_QA_HISTORY") ?? ""),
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
    private var receivedStatus: MiraHistoryStatus?
    private var pendingDecline: String?
    var status: MiraHistoryStatus? {
        guard var receivedStatus else { return nil }
        if let pendingDecline, pendingDecline == receivedStatus.connectionVersion { receivedStatus.decision = .declined }
        return receivedStatus
    }
    private(set) var isSaving = false
    private var requestID = UUID()

    func use(_ session: PairedDeviceSession?) {
        guard self.session != session else { return }
        requestID = UUID()
        self.session = session
        receivedStatus = nil
        pendingDecline = session.flatMap { defaults.string(forKey: declineKey($0)) }
        isSaving = false
    }

    private var defaults: UserDefaults {
        DebugLaunchFlags.forceFixtureUI ? DebugLaunchConfiguration.fixtureDefaults : .standard
    }

    private func declineKey(_ session: PairedDeviceSession) -> String {
        MiraHistoryCompletion.declineKey(session)
    }

    func decline(for session: PairedDeviceSession, version: String) {
        guard self.session == session, !isSaving, status?.connectionVersion == version else { return }
        requestID = UUID()
        pendingDecline = version
        defaults.set(version, forKey: declineKey(session))
        Task { await refresh(for: session) }
    }

    private func clearDecline(for session: PairedDeviceSession) {
        pendingDecline = nil
        defaults.removeObject(forKey: declineKey(session))
    }

    func refresh(for session: PairedDeviceSession) async {
        guard self.session == session, !isSaving, !Task.isCancelled else { return }
        let service = MiraHistoryService(session: session)
        let id = UUID()
        requestID = id
        if let pendingDecline {
            isSaving = true
            do {
                let received = try await service.send(.decline, connectionVersion: pendingDecline)
                guard requestID == id else { return }
                isSaving = false
                receivedStatus = received
                clearDecline(for: session)
                return
            } catch {
                guard requestID == id else { return }
                isSaving = false
                guard case MiraHistoryService.Failure.changed = error else { return }
                clearDecline(for: session)
            }
        }
        do {
            let received = try await service.send(.status)
            guard requestID == id, !Task.isCancelled else { return }
            receivedStatus = received
            await MiraHistoryCompletion.shared.record(received, for: session)
        } catch {}
    }

    func save(_ action: MiraHistoryService.Action, for session: PairedDeviceSession, version: String) async throws -> Bool {
        guard self.session == session, !isSaving, !Task.isCancelled else { return false }
        guard status?.connectionVersion == version else { throw MiraHistoryService.Failure.changed }
        let id = UUID()
        requestID = id
        isSaving = true
        do {
            let received = try await MiraHistoryService(session: session).send(action, connectionVersion: version)
            guard requestID == id else { return false }
            receivedStatus = received
            if case .allow = action { clearDecline(for: session) }
            if case .change = action { MiraHistoryCompletion.shared.updatePoints(received, for: session) }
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

struct MiraHistoryDone: Codable, Equatable {
    let revision: Int
    let posts: Int
    let reels: Int

    var title: String {
        reels == 0 ? "Mira finished reading your posts." : "Mira finished watching your Reels."
    }

    var detail: String {
        "She read \(posts) \(posts == 1 ? "post" : "posts") and watched \(reels) \(reels == 1 ? "Reel" : "Reels")."
    }
}

@MainActor @Observable
final class MiraHistoryCompletion {
    private struct Record: Codable, Equatable {
        let connectionVersion: String
        var revision: Int
        var points: Set<String>
        var card: MiraHistoryDone?
        var notificationPending: Bool
    }

    struct Destination: Equatable, Sendable {
        let account: String
        let connectionVersion: String
    }

    static let shared = MiraHistoryCompletion()
    static let refreshID = "\(Bundle.main.bundleIdentifier ?? "com.prateekranka.creatorcontenthelper").history-refresh"
    nonisolated static let notificationPrefix = "mira.history.done."

    private var records: [String: Record] = [:]
    private var posting: Set<String> = []
    private(set) var destination: Destination?

    private var defaults: UserDefaults {
        DebugLaunchFlags.forceFixtureUI ? DebugLaunchConfiguration.fixtureDefaults : .standard
    }

    private var usesSystemNotifications: Bool {
        !DebugLaunchFlags.forceFixtureUI || DebugLaunchConfiguration.value(for: "MCO_QA_HISTORY") == "notifications"
    }

    nonisolated static func account(_ session: PairedDeviceSession) -> String {
        "\(session.workspaceID).\(session.creatorID)"
    }

    nonisolated static func declineKey(_ session: PairedDeviceSession) -> String {
        "mira.history.pendingDecline.\(account(session))"
    }

    private func load(_ account: String) -> Record? {
        if let record = records[account] { return record }
        guard let data = defaults.data(forKey: "mira.history.completion.\(account)") else { return nil }
        return try? JSONDecoder().decode(Record.self, from: data)
    }

    private func save(_ record: Record, account: String) {
        records[account] = record
        if let data = try? JSONEncoder().encode(record) {
            defaults.set(data, forKey: "mira.history.completion.\(account)")
        }
    }

    private func pointKeys(_ status: MiraHistoryStatus) -> Set<String> {
        Set(status.points.map { point in
            let words = point.text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return SHA256.hash(data: Data(words.utf8)).description
        })
    }

    func card(for session: PairedDeviceSession, status: MiraHistoryStatus) -> MiraHistoryDone? {
        guard status.available, status.decision == .allowed, status.issue != "instagram_reconnect",
              let record = load(Self.account(session)), record.connectionVersion == status.connectionVersion
        else { return nil }
        return record.card
    }

    func dismiss(for session: PairedDeviceSession, version: String?) {
        let account = Self.account(session)
        guard var record = load(account), record.connectionVersion == version, record.card != nil else { return }
        record.card = nil
        record.notificationPending = false
        save(record, account: account)
    }

    func updatePoints(_ status: MiraHistoryStatus, for session: PairedDeviceSession) {
        let account = Self.account(session)
        guard var record = load(account), record.connectionVersion == status.connectionVersion,
              status.revision > record.revision else { return }
        record.revision = status.revision
        record.points = pointKeys(status)
        save(record, account: account)
    }

    func record(_ status: MiraHistoryStatus, for session: PairedDeviceSession) async {
        guard status.available, status.decision == .allowed, status.stage == "complete",
              status.issue == nil || status.issue == "not_enough_posts", let version = status.connectionVersion,
              defaults.string(forKey: Self.declineKey(session)) != version, !Task.isCancelled
        else { return }
        let account = Self.account(session)
        let previous = load(account).flatMap { $0.connectionVersion == version ? $0 : nil }
        if previous == nil || status.revision > (previous?.revision ?? 0) {
            let points = pointKeys(status)
            let hasNewWeeklyPoints = status.processed == 0 && !points.isSubset(of: previous?.points ?? [])
            var record = previous ?? Record(connectionVersion: version, revision: 0, points: [], notificationPending: false)
            record.revision = status.revision
            record.points = points
            if previous == nil || hasNewWeeklyPoints {
                record.card = MiraHistoryDone(
                    revision: status.revision, posts: status.processed, reels: status.watchProcessed ?? 0)
                record.notificationPending = true
            }
            save(record, account: account)
        }
        await postNotification(for: account, version: version)
    }

    func requestNotificationPermission() async {
        guard usesSystemNotifications else { return }
        let center = UNUserNotificationCenter.current()
        if await center.notificationSettings().authorizationStatus == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
        }
    }

    private func postNotification(for account: String, version: String) async {
        guard load(account)?.notificationPending == true, posting.insert(account).inserted else { return }
        defer { posting.remove(account) }
        let center = UNUserNotificationCenter.current()
        let permission = usesSystemNotifications ? await center.notificationSettings().authorizationStatus : .denied
        guard var record = load(account), record.connectionVersion == version, record.notificationPending,
              let card = record.card, !Task.isCancelled else { return }
        if permission == .authorized || permission == .provisional || permission == .ephemeral {
            let content = UNMutableNotificationContent()
            content.title = card.title
            content.body = card.detail
            content.sound = .default
            content.userInfo = ["account": account, "connectionVersion": version]
            let request = UNNotificationRequest(
                identifier: "\(Self.notificationPrefix)\(account).\(card.revision)", content: content, trigger: nil)
            do {
                try await center.add(request)
            } catch {
                return
            }
        }
        guard let latest = load(account), latest.connectionVersion == version, latest.card == card else { return }
        record = latest
        record.notificationPending = false
        save(record, account: account)
    }

    func open(_ destination: Destination?) {
        self.destination = destination
    }

    static func scheduleRefresh() {
        guard !DebugLaunchFlags.forceFixtureUI else { return }
        let request = BGAppRefreshTaskRequest(identifier: refreshID)
        request.earliestBeginDate = Date.now.addingTimeInterval(15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    static func refreshInBackground() async throws {
        guard !DebugLaunchFlags.forceFixtureUI,
              let session = try RuntimeConfigurationStore().loadPairedSession() else { return }
        let consent = UserDefaultsAIConsentStore(workspaceID: session.workspaceID, creatorID: session.creatorID)
        guard AIConsentPolicy.allowsOutbound(consent.load()),
              UserDefaults.standard.string(forKey: declineKey(session)) == nil else { return }
        let status: MiraHistoryStatus
        do {
            status = try await MiraHistoryService(session: session).send(.status)
        } catch {
            scheduleRefresh()
            throw error
        }
        try Task.checkCancellation()
        let current = try RuntimeConfigurationStore().loadPairedSession()
        guard current?.deviceToken == session.deviceToken, AIConsentPolicy.allowsOutbound(consent.load()),
              status.available, status.decision == .allowed else { return }
        scheduleRefresh()
        await shared.record(status, for: session)
    }
}

@MainActor
final class MiraHistoryAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        BGTaskScheduler.shared.register(forTaskWithIdentifier: MiraHistoryCompletion.refreshID, using: .main) { task in
            MainActor.assumeIsolated { self.refresh(task) }
        }
        return true
    }

    private func refresh(_ task: BGTask) {
        let work = Task {
            do {
                try await MiraHistoryCompletion.refreshInBackground()
                task.setTaskCompleted(success: !Task.isCancelled)
            } catch {
                task.setTaskCompleted(success: false)
            }
        }
        task.expirationHandler = { work.cancel() }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        notification.request.identifier.hasPrefix(MiraHistoryCompletion.notificationPrefix) ? [.banner, .list, .sound] : []
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let request = response.notification.request
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              request.identifier.hasPrefix(MiraHistoryCompletion.notificationPrefix),
              let account = request.content.userInfo["account"] as? String,
              let version = request.content.userInfo["connectionVersion"] as? String else { return }
        await MiraHistoryCompletion.shared.open(.init(account: account, connectionVersion: version))
    }
}
