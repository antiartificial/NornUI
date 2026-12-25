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
}
