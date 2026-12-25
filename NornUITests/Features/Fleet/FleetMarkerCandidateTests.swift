import Foundation
import CryptoKit
import XCTest
@testable import NornUI

final class FleetMarkerCandidateTests: XCTestCase {
    func testStoredIdentitiesAreBoundToAuthorityAndRejectCorruption() throws {
        let one = FleetMarkerIdentity(authority: "https://one.example", operation: "01234567-89ab-4cde-8123-456789abcdef", candidate: "11234567-89ab-4cde-8123-456789abcdef")
        let two = FleetMarkerIdentity(authority: "https://two.example", operation: one.operation, candidate: one.candidate)
        let raw = try FleetMarkerIdentity.encodeStored([one, two])
        XCTAssertEqual(try FleetMarkerIdentity.decodeStored(raw), [one, two])
        XCTAssertThrowsError(try FleetMarkerIdentity.decodeStored("{"))
        let unsafe = FleetMarkerIdentity(authority: "https://user:secret@one.example", operation: one.operation, candidate: one.candidate)
        let unsafeRaw = try XCTUnwrap(String(data: JSONEncoder().encode([unsafe]), encoding: .utf8))
        XCTAssertThrowsError(try FleetMarkerIdentity.decodeStored(unsafeRaw))
        XCTAssertThrowsError(try FleetMarkerIdentity.decodeStored(raw.replacingOccurrences(of: one.candidate, with: one.operation)))
    }

    func testMarkerReviewMustMatchCandidateAndRemainNonAuthorizing() throws {
        let op="01234567-89ab-4cde-8123-456789abcdef", candidate="11234567-89ab-4cde-8123-456789abcdef"
        let request = try JSONDecoder().decode(NornFleetMarkerRequest.self, from: Self.requestJSON.data(using: .utf8)!)
        let review = try JSONDecoder().decode(NornFleetMarkerReview.self, from: Self.reviewJSON.data(using: .utf8)!)
        XCTAssertTrue(request.matches(operation: op, candidate: candidate))
        XCTAssertTrue(review.matches(request))
        for raw in [Self.reviewJSON.replacingOccurrences(of: String(repeating: "d", count: 64), with: String(repeating: "e", count: 64)),
                    Self.reviewJSON.replacingOccurrences(of: "\"authorizesApply\":false", with: "\"authorizesApply\":true"),
                    Self.reviewJSON.replacingOccurrences(of: "s3://fixture/state", with: "s3://secret@fixture/state")] {
            XCTAssertFalse(try JSONDecoder().decode(NornFleetMarkerReview.self, from: raw.data(using: .utf8)!).matches(request))
        }
        XCTAssertFalse(request.matches(operation: op, candidate: op))
    }

    func testReviewHandoffBindsDigestSelectionAndNonAuthorizingObservation() throws {
        let fixture = try Self.handoffFixture()
        let review = try JSONDecoder().decode(NornFleetMarkerReview.self, from: Data(Self.reviewJSON.utf8))
        let challenge = try JSONDecoder().decode(NornFleetMarkerChallenge.self, from: fixture.challenge)
        let selection = try JSONDecoder().decode(NornFleetMarkerReviewSelection.self, from: fixture.selection)
        let observation = try JSONDecoder().decode(NornFleetMarkerApprovalObservation.self, from: fixture.observation)
        XCTAssertTrue(challenge.matches(review)); XCTAssertTrue(selection.matches(challenge)); XCTAssertTrue(observation.matches(selection, challenge: challenge))
        var bad = try XCTUnwrap(JSONSerialization.jsonObject(with: fixture.challenge) as? [String: Any])
        bad["bindingSha256"] = String(repeating: "f", count: 64)
        XCTAssertFalse(try JSONDecoder().decode(NornFleetMarkerChallenge.self, from: JSONSerialization.data(withJSONObject: bad)).matches(review))
        bad = try XCTUnwrap(JSONSerialization.jsonObject(with: fixture.challenge) as? [String: Any])
        var binding = try XCTUnwrap(bad["binding"] as? [String: Any])
        var expandedReview = try XCTUnwrap(binding["review"] as? [String: Any])
        expandedReview["unreviewedField"] = "different"; binding["review"] = expandedReview
        let expandedData = try JSONSerialization.data(withJSONObject: binding, options: [.sortedKeys])
        bad["binding"] = binding; bad["bindingJson"] = String(decoding: expandedData, as: UTF8.self)
        bad["bindingSha256"] = SHA256.hash(data: expandedData).map { String(format: "%02x", $0) }.joined()
        XCTAssertFalse(try JSONDecoder().decode(NornFleetMarkerChallenge.self, from: JSONSerialization.data(withJSONObject: bad)).matches(review))
        bad = try XCTUnwrap(JSONSerialization.jsonObject(with: fixture.observation) as? [String: Any]); bad["releasesFence"] = true
        XCTAssertFalse(try JSONDecoder().decode(NornFleetMarkerApprovalObservation.self, from: JSONSerialization.data(withJSONObject: bad)).matches(selection, challenge: challenge))
        bad = try XCTUnwrap(JSONSerialization.jsonObject(with: fixture.observation) as? [String: Any]); bad["requiresFreshContainmentVerification"] = false
        XCTAssertFalse(try JSONDecoder().decode(NornFleetMarkerApprovalObservation.self, from: JSONSerialization.data(withJSONObject: bad)).matches(selection, challenge: challenge))
    }

    func testPendingReviewSelectionIsBoundAndCannotBeSilentlyReplaced() throws {
        let pending = FleetMarkerPendingSelection(authority: "https://authority.example", operation: "01234567-89ab-4cde-8123-456789abcdef", candidate: "11234567-89ab-4cde-8123-456789abcdef", challengeSha256: String(repeating: "a", count: 64), reviewRunId: 42, replacesReviewRunId: 0)
        let raw = try FleetMarkerPendingSelection.encodeStored([pending])
        XCTAssertEqual(try FleetMarkerPendingSelection.decodeStored(raw), [pending])
        XCTAssertTrue(pending.canRetry(challenge: pending.challengeSha256, currentRun: nil))
        XCTAssertFalse(pending.canRetry(challenge: String(repeating: "f", count: 64), currentRun: nil))
        XCTAssertFalse(pending.canRetry(challenge: pending.challengeSha256, currentRun: 42))
        XCTAssertThrowsError(try FleetMarkerPendingSelection.decodeStored("{"))
        let conflicting = FleetMarkerPendingSelection(authority: pending.authority, operation: pending.operation, candidate: pending.candidate, challengeSha256: pending.challengeSha256, reviewRunId: 43, replacesReviewRunId: 42)
        XCTAssertTrue(conflicting.canRetry(challenge: pending.challengeSha256, currentRun: 42))
        XCTAssertFalse(conflicting.canRetry(challenge: pending.challengeSha256, currentRun: nil))
        XCTAssertFalse(conflicting.canRetry(challenge: pending.challengeSha256, currentRun: 44))
        XCTAssertThrowsError(try FleetMarkerPendingSelection.encodeStored([pending, conflicting]))
        let foreign = FleetMarkerPendingSelection(authority: "https://other.example", operation: pending.operation, candidate: pending.candidate, challengeSha256: pending.challengeSha256, reviewRunId: 42, replacesReviewRunId: 0)
        XCTAssertEqual(try FleetMarkerPendingSelection.decodeStored(FleetMarkerPendingSelection.encodeStored([pending, foreign])), [pending, foreign])
        let retained = try FleetMarkerPendingSelection.encodeStored([pending, foreign])
        XCTAssertNil(try FleetMarkerPendingSelection.removing(pending, from: retained, issued: 1, current: 2))
        let replacement = try FleetMarkerPendingSelection.encodeStored([conflicting, foreign])
        XCTAssertNil(try FleetMarkerPendingSelection.removing(pending, from: replacement, issued: 1, current: 1))
        let removed = try XCTUnwrap(FleetMarkerPendingSelection.removing(pending, from: retained, issued: 1, current: 1))
        XCTAssertEqual(try FleetMarkerPendingSelection.decodeStored(removed), [foreign])
    }

    static func handoffFixture() throws -> (challenge: Data, selection: Data, observation: Data) {
        let review = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(reviewJSON.utf8)) as? [String: Any])
        let operation = "01234567-89ab-4cde-8123-456789abcdef", candidate = "11234567-89ab-4cde-8123-456789abcdef"
        let binding: [String: Any] = ["schemaVersion":"norn.external-removal-marker-approval-binding/v1", "operationId":operation, "candidateId":candidate, "review":review]
        let bindingData = try JSONSerialization.data(withJSONObject: binding, options: [.sortedKeys])
        let digest = SHA256.hash(data: bindingData).map { String(format: "%02x", $0) }.joined()
        let challenge: [String: Any] = ["schemaVersion":"norn.external-removal-marker-challenge/v1", "binding":binding, "bindingJson":String(decoding:bindingData, as:UTF8.self), "bindingSha256":digest, "requestedBy":"operator", "requestedAt":"2026-12-23T12:02:00Z", "requiresFreshStateVerification":true, "requiresFreshContainmentVerification":true, "approved":false, "authorizesApply":false, "releasesFence":false]
        let selection: [String: Any] = ["schemaVersion":"norn.external-removal-marker-review-selection/v1", "operationId":operation, "candidateId":candidate, "targetId":review["targetId"]!, "challengeSha256":digest, "reviewRunId":42, "replacesReviewRunId":0, "requestedBy":"operator", "requestedAt":"2026-12-23T12:03:00Z", "authorizesApply":false, "releasesFence":false]
        let evidence: [String: Any] = ["challengeSha256":digest, "reviewRunId":42, "repositoryId":7, "environmentId":10, "reviewerId":9, "workflowSha256":"b65b3724ad468d0ab38d3fe83831d70278cff8d1e812663e05316482f4ac6af7", "workflowCommit":String(repeating:"e",count:40), "transcriptSha256":String(repeating:"f",count:64), "sourceCommit":review["sourceCommit"]!, "observedAt":"2026-12-23T12:04:00Z"]
        let observation: [String: Any] = ["schemaVersion":"norn.external-removal-marker-approval-observation/v1", "operationId":operation, "candidateId":candidate, "targetId":review["targetId"]!, "evidence":evidence, "recordedAt":"2026-12-23T12:04:01Z", "requiresFreshStateVerification":true, "requiresFreshContainmentVerification":true, "authorizesApply":false, "releasesFence":false]
        return try (JSONSerialization.data(withJSONObject:challenge), JSONSerialization.data(withJSONObject:selection), JSONSerialization.data(withJSONObject:observation))
    }

    static let requestJSON = """
    {"schemaVersion":"norn.external-removal-marker-request/v1","operationId":"01234567-89ab-4cde-8123-456789abcdef","candidateId":"11234567-89ab-4cde-8123-456789abcdef","targetId":"tgt_\(String(repeating: "a", count: 64))","sourceCommit":"\(String(repeating: "b", count: 40))","terminalEvidenceSha256":"\(String(repeating: "c", count: 64))","postStateSha256":"\(String(repeating: "d", count: 64))","postBackendVersionId":"v2","postLineage":"21234567-89ab-4cde-8123-456789abcdef","postSerial":2,"requestedBy":"operator","requestedAt":"2026-12-23T12:00:00Z","authorizesApply":false,"releasesFence":false}
    """
    static let reviewJSON = """
    {"schemaVersion":"norn.external-removal-marker-review/v1","operationId":"01234567-89ab-4cde-8123-456789abcdef","candidateId":"11234567-89ab-4cde-8123-456789abcdef","targetId":"tgt_\(String(repeating: "a", count: 64))","account":"account","stateBackend":"s3://fixture/state","sourceCommit":"\(String(repeating: "b", count: 40))","terminalEvidenceSha256":"\(String(repeating: "c", count: 64))","postStateSha256":"\(String(repeating: "d", count: 64))","postBackendVersionId":"v2","postLineage":"21234567-89ab-4cde-8123-456789abcdef","postSerial":2,"fenceGeneration":1,"authorityEpoch":1,"evidence":{"planSha256":"\(String(repeating: "1", count: 64))","planJsonSha256":"\(String(repeating: "2", count: 64))","markerIdSha256":"\(String(repeating: "3", count: 64))","outputs":[{"name":"private","sensitive":true}]},"reportedBy":"verifier","recordedAt":"2026-12-23T12:01:00Z","authorizesApply":false,"releasesFence":false}
    """
}
