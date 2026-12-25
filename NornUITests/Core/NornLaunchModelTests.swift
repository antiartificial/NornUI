import Foundation
import XCTest
@testable import NornUI

final class NornLaunchModelTests: XCTestCase {
    func testScenarioV1DecodesResolvedRevisionWorkloadsAndFindings() throws {
        let data = Data(Self.reviewJSON.utf8)
        let review = try JSONDecoder().decode(NornLaunchReview.self, from: data)

        XCTAssertEqual(review.id, "review-1")
        XCTAssertEqual(review.scenario.version, "norn.launch/v1")
        XCTAssertEqual(review.scenario.plan.intent.revision, String(repeating: "a", count: 40))
        XCTAssertEqual(review.scenario.discovery.workloads.first?.dockerfile, "services/api/Dockerfile")
        XCTAssertEqual(review.scenario.discovery.workloads.first?.port, 8080)
        XCTAssertEqual(review.blockingFindings.map(\.code), ["dockerfile.missing"])
    }

    func testInitialReviewRequestOmitsRevisionAndUsesEmptyAutoWorkloads() throws {
        let request = NornLaunchReviewRequest(
            intent: .init(name: "orders", source: "acme/orders", environment: "development", revision: nil, workloads: []),
            ref: "main",
            mappings: ["api": "services/api/Dockerfile"]
        )
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        let intent = try XCTUnwrap(object["intent"] as? [String: Any])

        XCTAssertNil(intent["revision"])
        XCTAssertEqual(intent["workloads"] as? [String], [])
        XCTAssertEqual(object["ref"] as? String, "main")
        XCTAssertEqual((object["mappings"] as? [String: String])?["api"], "services/api/Dockerfile")
    }

    func testLaunchSummaryDecodesHistoryAndSimulationFields() throws {
        let summary = try JSONDecoder().decode(NornLaunchSummary.self, from: Data(Self.summaryJSON.utf8))

        XCTAssertEqual(summary.id, "review-1")
        XCTAssertEqual(summary.app, "orders")
        XCTAssertEqual(summary.status, "rehearsed")
        XCTAssertEqual(summary.requester, "operator-1")
        XCTAssertEqual(summary.rehearsalStatus, "rolled-back")
        XCTAssertEqual(summary.activeRevision, String(repeating: "b", count: 40))
        XCTAssertEqual(summary.observedAt, "2026-12-24T18:30:02Z")
    }

    func testReviewRequiresReadyAssessmentsAndLocalEnvironment() throws {
        var review = try JSONDecoder().decode(NornLaunchReview.self, from: Data(Self.readyReviewJSON.utf8))

        XCTAssertTrue(review.isReady)
        XCTAssertTrue(review.isLocal)

        review.scenario.verification.status = "failed"
        XCTAssertFalse(review.isReady)
        review.scenario.verification.status = "verified"
        XCTAssertTrue(review.isReady)
        review.scenario.plan.intent.environment = "staging"
        XCTAssertFalse(review.isLocal)
    }

    func testReceiptDecodesAllApprovalStatesAndStringTimestamp() throws {
        for status in NornLaunchReviewReceipt.Status.allTestValues {
            let json = #"{"reviewId":"review-1","digest":"sha256:abc","status":"\#(status.rawValue)","requester":"operator-1","updatedAt":"2026-12-24T18:30:00Z"}"#
            let receipt = try JSONDecoder().decode(NornLaunchReviewReceipt.self, from: Data(json.utf8))

            XCTAssertEqual(receipt.status, status)
            XCTAssertEqual(receipt.updatedAt, "2026-12-24T18:30:00Z")
        }
    }

    func testOnlyRequesterActionsPassNativeActionGuard() {
        XCTAssertTrue(NornLaunchReviewAction.request.isRequesterAction)
        XCTAssertTrue(NornLaunchReviewAction.submit.isRequesterAction)
        XCTAssertTrue(NornLaunchReviewAction.cancel.isRequesterAction)
        XCTAssertFalse(NornLaunchReviewAction.approve.isRequesterAction)
        XCTAssertFalse(NornLaunchReviewAction.reject.isRequesterAction)
    }

    func testRehearsalDecodesLocalSimulationResult() throws {
        let rehearsal = try JSONDecoder().decode(NornLaunchRehearsal.self, from: Data(Self.rehearsalJSON.utf8))

        XCTAssertEqual(rehearsal.reviewId, "review-1")
        XCTAssertEqual(rehearsal.operationId, "operation-1")
        XCTAssertEqual(rehearsal.revision, String(repeating: "a", count: 40))
        XCTAssertEqual(rehearsal.mode, .failedCanary)
        XCTAssertEqual(rehearsal.status, .rolledBack)
        XCTAssertEqual(rehearsal.observations.map(\.signal), [.route, .canary])
        XCTAssertEqual(rehearsal.observations.map(\.result), [.pass, .fail])
        XCTAssertEqual(rehearsal.verification.status, "failed")
        XCTAssertEqual(rehearsal.verification.findings.map(\.code), ["canary.failed"])
        XCTAssertEqual(rehearsal.events, ["local simulation started", "local simulation rolled back"])
    }

    static let reviewJSON = """
    {
      "id":"review-1",
      "digest":"sha256:abc",
      "scenario":{
        "version":"norn.launch/v1",
        "discovery":{"workloads":[{"name":"api","kind":"endpoint","port":8080,"dockerfile":"services/api/Dockerfile"}]},
        "plan":{
          "intent":{"name":"orders","source":"acme/orders","environment":"development","revision":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","workloads":[{"name":"api","kind":"endpoint","port":8080,"dockerfile":"services/api/Dockerfile"}]},
          "specYaml":"name: orders\\n"
        },
        "readiness":{"status":"blocked","findings":[{"code":"dockerfile.missing","severity":"block","message":"Dockerfile is missing","action":"Choose a Dockerfile"}]},
        "verification":{"status":"pending","findings":[{"code":"checks.pending","severity":"info","message":"Checks have not run","action":"Review the plan"}]}
      },
      "candidates":["api"]
    }
    """

    static let readyReviewJSON = reviewJSON
        .replacingOccurrences(of: "\"environment\":\"development\"", with: "\"environment\":\"local\"")
        .replacingOccurrences(of: "\"status\":\"blocked\"", with: "\"status\":\"ready\"")
        .replacingOccurrences(of: "\"status\":\"pending\"", with: "\"status\":\"unknown\"")
        .replacingOccurrences(of: "\"severity\":\"block\"", with: "\"severity\":\"info\"")

    static let summaryJSON = """
    {
      "reviewId":"review-1",
      "app":"orders",
      "environment":"local",
      "revision":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
      "status":"rehearsed",
      "requester":"operator-1",
      "updatedAt":"2026-12-24T18:30:03Z",
      "operationId":"operation-1",
      "rehearsalStatus":"rolled-back",
      "activeRevision":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
      "observedAt":"2026-12-24T18:30:02Z"
    }
    """

    static let rehearsalJSON = """
    {
      "reviewId":"review-1",
      "operationId":"operation-1",
      "revision":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
      "mode":"failed-canary",
      "status":"rolled-back",
      "activeRevision":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
      "observations":[
        {"name":"route ready","revision":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","signal":"route","result":"pass","observedAt":"2026-12-24T18:30:01Z"},
        {"name":"canary failed","revision":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","signal":"canary","result":"fail","observedAt":"2026-12-24T18:30:02Z"}
      ],
      "verification":{"status":"failed","findings":[{"code":"canary.failed","severity":"error","message":"The local canary failed","action":"Inspect the local simulation events"}]},
      "events":["local simulation started","local simulation rolled back"],
      "updatedAt":"2026-12-24T18:30:03Z"
    }
    """
}

private extension NornLaunchReviewReceipt.Status {
    static let allTestValues: [Self] = [.pending, .approved, .rejected, .rehearsed, .cancelled]
}
