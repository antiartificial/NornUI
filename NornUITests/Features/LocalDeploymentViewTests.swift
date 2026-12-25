import XCTest
@testable import NornUI

final class LocalDeploymentViewTests: XCTestCase {
    private let reviewID = String(repeating: "a", count: 32)
    private let digest = "sha256:" + String(repeating: "b", count: 64)
    private let revision = String(repeating: "c", count: 40)
    private let artifact = "sha256:" + String(repeating: "d", count: 64)

    func testRequesterReceiptMustMatchExactRehearsedReview() {
        let review = makeReview()
        let receipt = makeReceipt()

        XCTAssertTrue(LocalDeploymentView.receiptMatches(review: review, receipt: receipt, requester: "requester"))
        XCTAssertFalse(LocalDeploymentView.receiptMatches(review: review, receipt: receipt, requester: "reviewer"))

        var wrongDigest = receipt
        wrongDigest.digest = "sha256:" + String(repeating: "e", count: 64)
        XCTAssertFalse(LocalDeploymentView.receiptMatches(review: review, receipt: wrongDigest, requester: "requester"))
    }

    func testRequestCopiesOnlyExactGrantBindingAndFixedTarget() throws {
        let grant = makeDeployment(canDeploy: true, canRecover: false)
        let request = try XCTUnwrap(LocalDeploymentView.request(action: "deploy", deployment: grant))

        XCTAssertEqual(request.action, "deploy")
        XCTAssertEqual(request.digest, digest)
        XCTAssertEqual(request.revision, revision)
        XCTAssertEqual(request.artifact, artifact)
        XCTAssertEqual(request.target, "local-guest")
        XCTAssertTrue(LocalDeploymentView.requestMatchesGrant(request, grant: grant))
        XCTAssertNil(LocalDeploymentView.request(action: "recover", deployment: grant))
    }

    func testGrantMustMatchReviewRevisionAndLocalGuest() {
        let review = makeReview()
        var grant = makeDeployment(canDeploy: true, canRecover: true)
        XCTAssertTrue(LocalDeploymentView.grantMatches(grant, review: review))

        grant.target = "production"
        XCTAssertFalse(LocalDeploymentView.grantMatches(grant, review: review))
    }

    func testHistoryPreservesNewestFirstOrderAndCapsVisibleEvents() {
        var grant = makeDeployment(canDeploy: false, canRecover: false)
        grant.timeline = (0..<40).map { index in
            NornLocalDeployment.Event(
                operationId: "operation-\(index)",
                stage: index == 0 ? "interrupted" : "verified",
                observedAt: "2026-12-25T12:\(String(format: "%02d", index)):00Z",
                reason: index == 0 ? "host-interrupted" : ""
            )
        }

        let history = LocalDeploymentView.historyEvents(from: grant)

        XCTAssertEqual(history.count, 32)
        XCTAssertEqual(history.first?.operationId, "operation-0")
        XCTAssertEqual(history.last?.operationId, "operation-31")
        XCTAssertEqual(history.first?.stage, "interrupted")
    }

    func testCurrentStatusTakesPrecedenceOverHistory() {
        var grant = makeDeployment(canDeploy: false, canRecover: false)
        grant.status = "running"
        grant.timeline = [event(stage: "verifying")]
        XCTAssertTrue(LocalDeploymentView.needsRunningRefresh(grant))

        grant.status = "attention"
        grant.canRecover = true
        XCTAssertTrue(LocalDeploymentView.safeNextStep(for: grant, outcomeIsUncertain: false).contains("confirm one explicit recovery attempt"))
        XCTAssertFalse(LocalDeploymentView.needsRunningRefresh(grant))
    }

    func testSafeNextStepRequiresReconciliationAfterInterruptionAndExplicitConfirmationOtherwise() {
        let recoverable = makeDeployment(canDeploy: false, canRecover: true)

        XCTAssertEqual(
            LocalDeploymentView.safeNextStep(for: recoverable, outcomeIsUncertain: true),
            "Reconcile status before choosing any action. No attempt resumes automatically."
        )
        XCTAssertTrue(
            LocalDeploymentView.safeNextStep(for: recoverable, outcomeIsUncertain: false)
                .contains("confirm one explicit recovery attempt")
        )
    }

    func testInventorySafetyReasonsBlockDeployAndExplainResolution() throws {
        for reason in ["inventory_clock_skew", "inventory_unavailable", "admission_hold", "review_recheck_required"] {
            var grant = makeDeployment(canDeploy: true, canRecover: false)
            grant.reason = reason

            XCTAssertFalse(LocalDeploymentView.actionIsAllowed("deploy", by: grant), reason)
            XCTAssertNil(LocalDeploymentView.request(action: "deploy", deployment: grant), reason)
            XCTAssertEqual(LocalDeploymentView.recommendedAction(for: grant, outcomeIsUncertain: false), "refresh")
            XCTAssertNotNil(LocalDeploymentView.reasonGuidance(reason))
        }

        let clockGuidance = try XCTUnwrap(LocalDeploymentView.reasonGuidance("inventory_clock_skew"))
        XCTAssertTrue(clockGuidance.contains("Sync the guest clock"))
        XCTAssertTrue(clockGuidance.contains("refresh status"))
    }

    func testRunningDeploymentRequiresManualRefreshRatherThanPolling() {
        var grant = makeDeployment(canDeploy: false, canRecover: false)
        grant.status = "running"

        XCTAssertEqual(LocalDeploymentView.recommendedAction(for: grant, outcomeIsUncertain: false), "refresh")
        XCTAssertEqual(
            LocalDeploymentView.safeNextStep(for: grant, outcomeIsUncertain: false),
            "This operation is still running. Refresh when you are ready to check its current status."
        )
    }

    func testActiveHealthAndRepairUseHonestLabels() {
        XCTAssertEqual(LocalDeploymentView.healthLabel(nil), "Not reported")
        XCTAssertEqual(LocalDeploymentView.healthLabel("healthy"), "Healthy")
        XCTAssertEqual(LocalDeploymentView.healthLabel("unhealthy"), "Unhealthy")
        XCTAssertEqual(LocalDeploymentView.healthLabel("unexpected"), "Unknown")
        XCTAssertEqual(LocalDeploymentView.repairLabel("paused"), "Paused")
        XCTAssertEqual(LocalDeploymentView.repairLabel(""), "Not reported")
        XCTAssertEqual(LocalDeploymentView.alertGuidance("none"), nil)
        XCTAssertNotNil(LocalDeploymentView.alertGuidance("repair-paused"))
    }

    func testDeployRequiresEligibleDiagnosticsWhenReported() {
        var grant = makeDeployment(canDeploy: true, canRecover: false)

        grant.diagnostics = .init(health: "healthy", checkedAt: "", repair: "enabled", alert: "none")
        XCTAssertTrue(LocalDeploymentView.actionIsAllowed("deploy", by: grant))

        grant.diagnostics = .init(health: "idle", checkedAt: "", repair: "manual", alert: "none")
        XCTAssertTrue(LocalDeploymentView.actionIsAllowed("deploy", by: grant))

        grant.diagnostics = .init(health: "healthy", checkedAt: "", repair: "paused", alert: "repair-paused")
        XCTAssertFalse(LocalDeploymentView.actionIsAllowed("deploy", by: grant))
        XCTAssertNil(LocalDeploymentView.request(action: "deploy", deployment: grant))

        grant.diagnostics = .init(health: "healthy", checkedAt: "", repair: "unknown", alert: "unavailable")
        XCTAssertFalse(LocalDeploymentView.actionIsAllowed("deploy", by: grant))

        grant.diagnostics = .init(health: "unknown", checkedAt: "", repair: "enabled", alert: "unavailable")
        XCTAssertFalse(LocalDeploymentView.actionIsAllowed("deploy", by: grant))
    }

    func testMissingDiagnosticsRemainLegacyCompatible() {
        let grant = makeDeployment(canDeploy: true, canRecover: false)

        XCTAssertTrue(LocalDeploymentView.actionIsAllowed("deploy", by: grant))
        XCTAssertEqual(LocalDeploymentView.recommendedAction(for: grant, outcomeIsUncertain: false), "deploy")
    }

    func testRepairWarningTakesPriorityOverVerifiedSuccess() {
        var grant = makeDeployment(canDeploy: true, canRecover: false)
        grant.status = "verified"
        grant.diagnostics = .init(health: "healthy", checkedAt: "", repair: "paused", alert: "verified")

        XCTAssertEqual(LocalDeploymentView.recommendedAction(for: grant, outcomeIsUncertain: false), "refresh")
        XCTAssertEqual(
            LocalDeploymentView.safeNextStep(for: grant, outcomeIsUncertain: false),
            "Automatic repair is paused. Review the last attempt and resolve the repair failure before deploying."
        )
    }

    func testRecoverRemainsAvailableDespiteDiagnosticsHold() {
        var grant = makeDeployment(canDeploy: true, canRecover: true)
        grant.diagnostics = .init(health: "unknown", checkedAt: "", repair: "paused", alert: "unavailable")

        XCTAssertTrue(LocalDeploymentView.actionIsAllowed("recover", by: grant))
        XCTAssertEqual(LocalDeploymentView.recommendedAction(for: grant, outcomeIsUncertain: false), "recover")
        XCTAssertNotNil(LocalDeploymentView.request(action: "recover", deployment: grant))
    }

    func testChangeAnnouncementIgnoresObservationAndDiagnosticTimestamps() {
        var previous = makeDeployment(canDeploy: true, canRecover: false)
        previous.observedAt = "2026-12-25T12:00:00Z"
        previous.diagnostics = .init(
            health: "healthy",
            checkedAt: "2026-12-25T12:00:00Z",
            repair: "enabled",
            alert: "none"
        )
        var refreshed = previous
        refreshed.observedAt = "2026-12-25T12:01:00Z"
        refreshed.diagnostics?.checkedAt = "2026-12-25T12:01:00Z"

        XCTAssertEqual(LocalDeploymentView.materialStateKey(previous), LocalDeploymentView.materialStateKey(refreshed))
        XCTAssertNil(LocalDeploymentView.changeAnnouncement(from: previous, to: refreshed))
    }

    func testChangeAnnouncementCallsOutActiveHealthNotHistoricalCheckpoint() {
        var previous = makeDeployment(canDeploy: false, canRecover: false)
        previous.diagnostics = .init(
            health: "unknown",
            checkedAt: "2026-12-25T12:00:00Z",
            repair: "manual",
            alert: "attention"
        )
        var current = previous
        current.diagnostics?.health = "healthy"
        current.diagnostics?.checkedAt = "2026-12-25T12:01:00Z"

        XCTAssertEqual(
            LocalDeploymentView.changeAnnouncement(from: previous, to: current),
            "Active revision health is now healthy."
        )
    }

    private func makeReview() -> NornLaunchReview {
        let intent = NornLaunchIntent(name: "sample", source: "local", environment: "local", revision: revision, workloads: [])
        return NornLaunchReview(
            id: reviewID,
            digest: digest,
            scenario: .init(
                version: "norn.launch/v1",
                discovery: .init(workloads: []),
                plan: .init(intent: intent, specYaml: "deploy: false"),
                readiness: .init(status: "ready", findings: []),
                verification: .init(status: "verified", findings: [])
            ),
            candidates: []
        )
    }

    private func makeReceipt() -> NornLaunchReviewReceipt {
        .init(
            reviewId: reviewID,
            digest: digest,
            status: .rehearsed,
            requester: "requester",
            decider: "reviewer",
            operationId: "rehearsal-operation",
            updatedAt: "2026-12-25T12:00:00Z"
        )
    }

    private func makeDeployment(canDeploy: Bool, canRecover: Bool) -> NornLocalDeployment {
        .init(
            reviewId: reviewID,
            digest: digest,
            revision: revision,
            artifact: artifact,
            target: "local-guest",
            status: "ready",
            operationId: "",
            activeRevision: "",
            observedAt: "",
            reason: "",
            canDeploy: canDeploy,
            canRecover: canRecover
        )
    }

    private func event(stage: String, reason: String = "") -> NornLocalDeployment.Event {
        .init(
            operationId: "operation-1",
            stage: stage,
            observedAt: "2026-12-25T12:00:00Z",
            reason: reason
        )
    }
}

extension LocalDeploymentViewTests {
    func testUnhealthyWorkerTakesPriorityOverEarlierVerification() {
        var grant = makeDeployment(canDeploy: true, canRecover: false)
        grant.status = "verified"
        grant.diagnostics = .init(health: "unhealthy", checkedAt: "2026-12-25T12:00:00Z", repair: "enabled", alert: "unhealthy")
        XCTAssertFalse(LocalDeploymentView.actionIsAllowed("deploy", by: grant))
        XCTAssertTrue(LocalDeploymentView.safeNextStep(for: grant, outcomeIsUncertain: false).contains("Check the active worker"))
    }
}
