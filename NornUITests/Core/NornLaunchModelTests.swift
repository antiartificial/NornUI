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
}
