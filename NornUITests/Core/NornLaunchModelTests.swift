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
}

private extension NornLaunchReviewReceipt.Status {
    static let allTestValues: [Self] = [.pending, .approved, .rejected, .rehearsed]
}
