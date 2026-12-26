import XCTest
@testable import NornUI

final class CreateAppSheetTests: XCTestCase {
    func testRequesterAndInboxActionsRemainSeparated() {
        for action in [NornLaunchReviewAction.request, .submit, .cancel] {
            XCTAssertTrue(CreateAppSheet.allowsReviewAction(action, isInboxReview: false))
            XCTAssertFalse(CreateAppSheet.allowsReviewAction(action, isInboxReview: true))
        }

        for action in [NornLaunchReviewAction.approve, .reject] {
            XCTAssertFalse(CreateAppSheet.allowsReviewAction(action, isInboxReview: false))
            XCTAssertTrue(CreateAppSheet.allowsReviewAction(action, isInboxReview: true))
        }
    }

    func testPendingReviewPollingUsesBoundedExponentialBackoff() {
        XCTAssertEqual((-1 ... 5).map(CreateAppSheet.pollingDelay(after:)), [2, 2, 4, 8, 16, 30, 30])
        XCTAssertEqual(CreateAppSheet.pollingDelay(after: 20), 30)
    }
}
