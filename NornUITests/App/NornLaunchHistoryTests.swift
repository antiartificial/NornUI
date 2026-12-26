import Foundation
import XCTest
@testable import NornUI

@MainActor
final class NornLaunchHistoryTests: XCTestCase {
    func testVisibleHistoryLoadsOwnReviewsAndAdminInboxThenStopsWhenHidden() async throws {
        let review = try summary(id: "own-review", app: "orders", requester: "operator")
        let inboxReview = try summary(id: "inbox-review", app: "billing", requester: "another-operator")
        let (model, client, profile) = makeModel(admin: true, history: [review], inbox: [inboxReview])
        await model.start()

        var ownCallCount = await client.callCount(inbox: false)
        var inboxCallCount = await client.callCount(inbox: true)
        XCTAssertEqual(ownCallCount, 0)
        XCTAssertEqual(inboxCallCount, 0)

        model.setLaunchHistoryVisible(true, profileID: profile.id)
        let didLoad = await client.waitForCalls(own: 1, inbox: 1)
        XCTAssertTrue(didLoad)
        XCTAssertEqual(model.launchHistory.map(\.reviewId), ["own-review"])
        XCTAssertEqual(model.launchInbox.map(\.reviewId), ["inbox-review"])

        model.setLaunchHistoryVisible(false, profileID: profile.id)
        await client.resetCounts()
        try? await Task.sleep(for: .milliseconds(80))
        ownCallCount = await client.callCount(inbox: false)
        inboxCallCount = await client.callCount(inbox: true)
        XCTAssertEqual(ownCallCount, 0)
        XCTAssertEqual(inboxCallCount, 0)
    }

    func testNonAdminHistoryNeverRequestsReviewerInbox() async throws {
        let review = try summary(id: "own-review", app: "orders", requester: "operator")
        let (model, client, profile) = makeModel(admin: false, history: [review], inbox: [])
        await model.start()

        model.setLaunchHistoryVisible(true, profileID: profile.id)
        let didLoad = await client.waitForCalls(own: 1, inbox: 0)
        XCTAssertTrue(didLoad)
        model.setLaunchHistoryVisible(false, profileID: profile.id)

        XCTAssertEqual(model.launchHistory.map(\.reviewId), ["own-review"])
        XCTAssertTrue(model.launchInbox.isEmpty)
        let inboxCallCount = await client.callCount(inbox: true)
        XCTAssertEqual(inboxCallCount, 0)
    }

    func testProfileChangeClearsLaunchReviewState() async throws {
        let defaults = isolatedDefaults()
        let store = NornProfileStore(defaults: defaults)
        let first = NornServerProfile(name: "A", baseURL: URL(string: "https://a.example.test")!)
        let second = NornServerProfile(name: "B", baseURL: URL(string: "https://b.example.test")!)
        store.saveProfiles([first, second])
        store.saveSelection(first.id)
        let review = try summary(id: "first-review", app: "orders", requester: "operator")
        let firstClient = LaunchHistoryClient(admin: false, history: [review], inbox: [])
        let secondClient = LaunchHistoryClient(admin: false, history: [], inbox: [])
        let model = NornAppModel(profileStore: store, clientFactory: { profile in
            profile.id == first.id ? firstClient : secondClient
        })
        await model.start()
        model.setLaunchHistoryVisible(true, profileID: first.id)
        let didLoad = await firstClient.waitForCalls(own: 1, inbox: 0)
        XCTAssertTrue(didLoad)
        model.openLaunchReview("first-review", isInbox: false)

        await model.selectProfile(id: second.id)

        XCTAssertTrue(model.launchHistory.isEmpty)
        XCTAssertTrue(model.launchInbox.isEmpty)
        XCTAssertNil(model.selectedLaunchReviewID)
        XCTAssertFalse(model.isShowingCreateApp)
    }

    func testInboxReviewRejectsRequesterActionsBeforeClientDispatch() async {
        let (model, client, _) = makeModel(admin: true, history: [], inbox: [])
        await model.start()
        model.openLaunchReview("inbox-review", isInbox: true)

        let receipt = await model.performLaunchReviewAction(
            id: "inbox-review",
            digest: "sha256:test",
            action: .request,
            idempotencyKey: "requester-action-must-not-dispatch",
            context: model.issueMutationContext()
        )

        XCTAssertNil(receipt)
        var actionCalls = await client.actionCallCount()
        XCTAssertEqual(actionCalls, 0)

        _ = await model.performLaunchReviewAction(
            id: "inbox-review",
            digest: "sha256:test",
            action: .approve,
            idempotencyKey: "admin-decision-may-dispatch",
            context: model.issueMutationContext()
        )
        actionCalls = await client.actionCallCount()
        XCTAssertEqual(actionCalls, 1)
    }

    private func makeModel(
        admin: Bool,
        history: [NornLaunchSummary],
        inbox: [NornLaunchSummary]
    ) -> (NornAppModel, LaunchHistoryClient, NornServerProfile) {
        let defaults = isolatedDefaults()
        let store = NornProfileStore(defaults: defaults)
        let profile = NornServerProfile(name: "Test", baseURL: URL(string: "https://norn.example.test")!)
        store.saveProfiles([profile])
        store.saveSelection(profile.id)
        let client = LaunchHistoryClient(admin: admin, history: history, inbox: inbox)
        return (NornAppModel(profileStore: store, clientFactory: { _ in client }), client, profile)
    }

    private func summary(id: String, app: String, requester: String) throws -> NornLaunchSummary {
        let json = """
        {"reviewId":"\(id)","app":"\(app)","environment":"local","revision":"0123456789abcdef","status":"pending","requester":"\(requester)","updatedAt":"2026-12-24T18:30:00Z"}
        """
        return try JSONDecoder().decode(NornLaunchSummary.self, from: Data(json.utf8))
    }

    private func isolatedDefaults() -> UserDefaults {
        let name = "NornLaunchHistoryTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }
}

private actor LaunchHistoryClient: NornClientProtocol {
    private let admin: Bool
    private let history: [NornLaunchSummary]
    private let inbox: [NornLaunchSummary]
    private var ownCalls = 0
    private var inboxCalls = 0
    private var actionCalls = 0

    init(admin: Bool, history: [NornLaunchSummary], inbox: [NornLaunchSummary]) {
        self.admin = admin
        self.history = history
        self.inbox = inbox
    }

    func resetCounts() {
        ownCalls = 0
        inboxCalls = 0
    }

    func callCount(inbox: Bool) -> Int { inbox ? inboxCalls : ownCalls }
    func actionCallCount() -> Int { actionCalls }

    func waitForCalls(own expectedOwn: Int, inbox expectedInbox: Int) async -> Bool {
        for _ in 0..<100 {
            if ownCalls >= expectedOwn, inboxCalls >= expectedInbox { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }

    func capabilities() async throws -> NornCapabilities {
        var capabilities = await NornFixtures.snapshot.capabilities
        capabilities.auth.principal?.scopes = admin
            ? ["api:read", "api:write", "admin"]
            : ["api:read", "api:write"]
        if !capabilities.features.contains("app-creation") {
            capabilities.features.append("app-creation")
        }
        capabilities.features.append("guided-launch-v1")
        capabilities.endpoints["appCreation"] = "/api/v1/apps"
        capabilities.endpoints.removeValue(forKey: "events")
        return capabilities
    }

    func launchHistory(inbox: Bool) async throws -> [NornLaunchSummary] {
        if inbox {
            inboxCalls += 1
            return self.inbox
        }
        ownCalls += 1
        return history
    }

    func performLaunchReviewAction(
        id: String,
        request: NornLaunchReviewActionRequest,
        idempotencyKey: String
    ) async throws -> NornLaunchReviewReceipt {
        actionCalls += 1
        throw NornClientError.invalidResponse
    }

    func hostMetrics() async throws -> NornHostMetrics { await NornFixtures.hostMetrics }
    func health() async throws -> NornHealth { await NornFixtures.snapshot.health }
    func serviceManifest() async throws -> NornServiceManifest {
        .init(version: 1, generatedAt: .now, networkMode: "tailnet", services: await NornFixtures.snapshot.services)
    }
    func operations(activeOnly: Bool, limit: Int) async throws -> [NornOperation] { [] }
    func operation(id: String) async throws -> NornOperation { await NornFixtures.snapshot.operations[0] }
    func releases() async throws -> NornReleaseList { .init(current: nil, releases: []) }
    func queue(_ request: NornMaintenanceRequest, idempotencyKey: String) async throws -> NornOperation {
        throw NornClientError.invalidResponse
    }
    nonisolated func events(after cursor: Int64?) -> AsyncThrowingStream<NornControlEvent, Error> {
        AsyncThrowingStream { $0.finish() }
    }
}
