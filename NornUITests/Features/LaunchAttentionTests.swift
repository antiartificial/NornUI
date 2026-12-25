import XCTest
@testable import NornUI

final class LaunchAttentionTests: XCTestCase {
    func testClassifiesEachActionableState() {
        XCTAssertEqual(LaunchAttention(review: summary(status: "pending")), .pendingApproval)
        XCTAssertEqual(LaunchAttention(review: summary(rehearsalStatus: "interrupted")), .interrupted)
        XCTAssertEqual(LaunchAttention(review: summary(rehearsalStatus: "blocked")), .blocked)
        XCTAssertEqual(LaunchAttention(review: summary(rehearsalStatus: "rolled-back")), .rolledBack)
        XCTAssertEqual(LaunchAttention(review: summary(status: "unavailable")), .unavailable)
    }

    func testPendingApprovalTakesPrecedenceOverRehearsalState() {
        XCTAssertEqual(
            LaunchAttention(review: summary(status: "pending", rehearsalStatus: "interrupted")),
            .pendingApproval
        )
    }

    func testVerifiedAndOrdinaryCompletedReviewsDoNotNeedAttention() {
        XCTAssertNil(LaunchAttention(review: summary(status: "approved")))
        XCTAssertNil(LaunchAttention(review: summary(status: "rehearsed", rehearsalStatus: "verified")))
    }

    private func summary(
        status: String = "rehearsed",
        rehearsalStatus: String? = nil
    ) -> NornLaunchSummary {
        NornLaunchSummary(
            reviewId: "review-1",
            app: "orders",
            environment: "local",
            revision: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            status: status,
            requester: nil,
            updatedAt: nil,
            operationId: nil,
            rehearsalStatus: rehearsalStatus,
            activeRevision: nil,
            observedAt: nil
        )
    }
}
