import XCTest
@testable import NornUI

final class LaunchEvidenceTests: XCTestCase {
    func testNextActionsCoverOperatorOutcomes() {
        XCTAssertTrue(CreateAppSheet.rehearsalNextAction(mode: .failedCanary, status: .rolledBack, hasCheckpoints: true).contains("fix the failed canary"))
        XCTAssertTrue(CreateAppSheet.rehearsalNextAction(mode: .stale, status: .rolledBack, hasCheckpoints: true).contains("inspect the failed checkpoint"))
        XCTAssertTrue(CreateAppSheet.rehearsalNextAction(mode: .interrupted, status: .interrupted, hasCheckpoints: false).contains("refresh once"))
        XCTAssertTrue(CreateAppSheet.rehearsalNextAction(mode: .healthy, status: .blocked, hasCheckpoints: false).contains("do not infer success"))
        XCTAssertTrue(CreateAppSheet.rehearsalNextAction(mode: .healthy, status: .verified, hasCheckpoints: true).contains("verify live health separately"))
    }

    func testSafeDiagnosticCopiesOnlyValidatedEvidence() {
        let diagnostic = CreateAppSheet.safeDiagnostic(
            reviewID: "review-1",
            operationID: "operation-1 raw secret",
            requestedRevision: String(repeating: "a", count: 40),
            activeRevision: String(repeating: "b", count: 40),
            mode: .failedCanary,
            status: .rolledBack,
            recordedAt: "2026-12-24T18:30:03Z token=secret"
        )

        XCTAssertTrue(diagnostic.contains("review_id=review-1"))
        XCTAssertTrue(diagnostic.contains("operation_id=unavailable"))
        XCTAssertTrue(diagnostic.contains("recorded_at=unavailable"))
        XCTAssertTrue(diagnostic.contains("live_health=not-observed"))
        XCTAssertFalse(diagnostic.contains("raw secret"))
        XCTAssertFalse(diagnostic.contains("token=secret"))
    }
}
