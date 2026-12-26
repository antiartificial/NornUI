import CryptoKit
import Foundation
import XCTest
@testable import NornUI

final class FleetTopologyDraftTests: XCTestCase {
    func testDraftRevisionPollRejectsAmbiguousEvidence() throws {
        var item: [String: Any] = ["report":NSNull(), "recency":"never_recorded", "readiness":"not_checked", "authorizesPlan":false, "authorizesApply":false, "releasesFence":false]
        func accepted(_ object: [String: Any]) throws -> Bool {
            let data = try JSONSerialization.data(withJSONObject: object)
            guard NornFleetDraftRevisionPoll.exactShape(data), let value = try? JSONDecoder().decode(NornFleetDraftRevisionPoll.self, from: data) else { return false }
            return value.valid
        }
        XCTAssertTrue(try accepted(item))
        item["report"] = ["schemaVersion":"norn.fleet-lifecycle-draft-revision-controller-poll/v1", "status":"poll_incomplete", "reportedBy":"verifier", "recordedAt":"2026-12-23T12:00:00Z", "authorizesPlan":false, "authorizesApply":false, "releasesFence":false]
        item["recency"] = "stale"
        XCTAssertTrue(try accepted(item))
        for (key,value) in [("readiness","ready"), ("authorizesApply",true), ("recency","never_recorded"), ("extra",true)] as [(String,Any)] {
            var bad = item; bad[key] = value; XCTAssertFalse(try accepted(bad),key)
        }
        let raw = String(decoding: try JSONSerialization.data(withJSONObject: item), as: UTF8.self)
        XCTAssertFalse(NornFleetDraftRevisionPoll.exactShape(Data(raw.replacingOccurrences(of: "\"recency\":\"stale\"", with: "\"recency\":\"stale\",\"recency\":\"recent\"").utf8)))
    }
    func testDraftRevisionRequestBindingAndRetainedIdentity() throws {
        let operation = try Self.operation()
        let draft = try JSONDecoder().decode(NornFleetTopologyDraft.self, from: JSONSerialization.data(withJSONObject: Self.report()))
        let successorID = "21234567-89ab-4cde-8123-456789abcdef", commit = String(repeating:"c",count:40)
        let successor = try JSONDecoder().decode(NornFleetLifecycleRecord.self, from: JSONSerialization.data(withJSONObject: ["schemaVersion":"norn.fleet-lifecycle-operation/v1", "id":successorID, "targetId":draft.targetId, "action":"change", "phase":"requested", "revision":1, "sourceCommit":commit]))
        let item: [String: Any] = ["schemaVersion":"norn.fleet-lifecycle-draft-revision-request/v1", "predecessorId":operation.id, "draftId":draft.draftId,
            "successorId":successorID, "targetId":draft.targetId, "sourceCommit":commit, "documentDigest":draft.resultDigest,
            "requestedBy":"operator", "requestedAt":"2026-12-23T12:00:00Z", "authorizesPlan":false, "authorizesApply":false, "releasesFence":false]
        func accepted(_ object: [String: Any]) throws -> Bool {
            let data = try JSONSerialization.data(withJSONObject: object)
            guard NornFleetDraftRevisionRequest.exactShape(data), let value = try? JSONDecoder().decode(NornFleetDraftRevisionRequest.self, from: data) else { return false }
            return value.matches(operation: operation, draft: draft, successor: successor)
        }
        XCTAssertTrue(try accepted(item))
        for (key,value) in [("documentDigest","sha256:"+String(repeating:"0",count:64)), ("successorId",operation.id), ("authorizesApply",true), ("extra",true)] as [(String,Any)] {
            var bad = item; bad[key] = value; XCTAssertFalse(try accepted(bad),key)
        }
        let pending = PendingDraftRevisionRequest(authority: "https://fleet.example.test", operationID: operation.id, draftID: draft.draftId,
            successorID: successorID, targetID: draft.targetId, sourceCommit: commit, documentDigest: draft.resultDigest, actor: String(repeating:"a",count:64))
        let raw = try XCTUnwrap(String(data: JSONEncoder().encode(pending), encoding: .utf8))
        XCTAssertEqual(PendingDraftRevisionRequest.decode(raw), pending)
        XCTAssertTrue(pending.matches(authority: "https://fleet.example.test", operation: operation, draft: draft))
        XCTAssertFalse(pending.matches(authority: "https://other.example.test", operation: operation, draft: draft))
        XCTAssertNil(PendingDraftRevisionRequest.decode(raw.replacingOccurrences(of: successorID, with: "invalid")))
        XCTAssertNil(PendingDraftRevisionRequest.decode(String(raw.dropLast()) + ",\"actor\":\"" + String(repeating:"a",count:64) + "\"}"))
        XCTAssertTrue(NornFleetDraftRevisionRequest.isNotFoundProblem(Data("{\"type\":\"https://norn.dev/problems/draft_revision_request_not_found\",\"status\":404,\"code\":\"draft_revision_request_not_found\"}".utf8)))
        XCTAssertFalse(NornFleetDraftRevisionRequest.isNotFoundProblem(Data("{\"type\":\"https://norn.dev/problems/draft_revision_request_not_found\",\"status\":404,\"code\":\"draft_revision_request_not_found\",\"code\":\"other\"}".utf8)))
    }
    func testDraftRevisionChecksDraftSuccessorAndNonAuthorizingFlags() throws {
        let operation = try Self.operation()
        let draft = try JSONDecoder().decode(NornFleetTopologyDraft.self, from: JSONSerialization.data(withJSONObject: Self.report()))
        let successorID = "21234567-89ab-4cde-8123-456789abcdef"
        let successorJSON: [String: Any] = ["schemaVersion":"norn.fleet-lifecycle-operation/v1", "id":successorID,
            "targetId":operation.targetId, "action":"change", "phase":"requested", "revision":1, "sourceCommit":String(repeating:"c",count:40)]
        let successor = try JSONDecoder().decode(NornFleetLifecycleRecord.self, from: JSONSerialization.data(withJSONObject: successorJSON))
        let report: [String: Any] = ["schemaVersion":"norn.fleet-lifecycle-draft-revision/v1", "predecessorId":operation.id,
            "draftId":draft.draftId, "successorId":successor.id, "targetId":draft.targetId, "sourceCommit":successor.sourceCommit,
            "sourcePath":"environments/staging/nyc3/cluster.yaml", "documentDigest":draft.resultDigest,
            "reportedBy":"verifier", "recordedAt":"2026-12-23T12:00:00Z", "authorizesPlan":false, "authorizesApply":false, "releasesFence":false]
        func accepted(_ value: [String: Any]) throws -> Bool {
            let bytes = try JSONSerialization.data(withJSONObject: value)
            guard NornFleetDraftRevision.exactShape(bytes), let decoded = try? JSONDecoder().decode(NornFleetDraftRevision.self, from: bytes) else { return false }
            return decoded.matches(operation: operation, draft: draft, successor: successor)
        }
        XCTAssertTrue(try accepted(report))
        for (key, value) in [("documentDigest", "sha256:" + String(repeating:"0",count:64)), ("sourceCommit", operation.sourceCommit), ("successorId", operation.id), ("authorizesApply", true), ("releasesFence", true), ("extra", true)] as [(String, Any)] {
            var invalid = report; invalid[key] = value
            XCTAssertFalse(try accepted(invalid), key)
        }
        let raw = String(decoding: try JSONSerialization.data(withJSONObject: report), as: UTF8.self)
        XCTAssertFalse(NornFleetDraftRevision.exactShape(Data(raw.replacingOccurrences(of: "\"authorizesApply\":false", with: "\"authorizesApply\":false,\"authorizesApply\":true").utf8)))
    }
    func testDraftHandoffRequiresSameAuthorityAndFreshCommit() {
        let context = NornMutationContext.loopbackUITest(profileID: UUID())
        let otherContext = NornMutationContext.loopbackUITest(profileID: UUID())
        let original = String(repeating: "b", count: 40)
        let updated = String(repeating: "c", count: 40)
        let target = NornFleetTopologyDraft.stagingTarget
        let handoff = LifecycleDraftChangeHandoff(operationID: Self.operationID, targetID: target, sourceCommit: original, authority: "https://fleet.example.test", context: context)
        func permits(_ target: String, _ action: String, _ source: String, _ authority: String, _ context: NornMutationContext?) -> Bool {
            handoff.permits(target: target, action: action, source: source, authority: authority, context: context)
        }
        XCTAssertTrue(permits(target, "change", updated, "https://fleet.example.test", context))
        XCTAssertFalse(permits(target, "change", original, "https://fleet.example.test", context))
        XCTAssertFalse(permits(target, "change", "", "https://fleet.example.test", context))
        XCTAssertFalse(permits(target, "refresh", updated, "https://fleet.example.test", context))
        XCTAssertFalse(permits("other", "change", updated, "https://fleet.example.test", context))
        XCTAssertFalse(permits(target, "change", updated, "https://other.example.test", context))
        XCTAssertFalse(permits(target, "change", updated, "https://fleet.example.test", otherContext))
        XCTAssertFalse(permits(target, "change", updated, "https://fleet.example.test", nil))
    }
    static let operationID = "01234567-89ab-4cde-8123-456789abcdef"
    static let draftID = "11234567-89ab-4cde-8123-456789abcdef"
    static func operation() throws -> NornFleetLifecycleRecord {
        let value: [String: Any] = ["schemaVersion":"norn.fleet-lifecycle-operation/v1", "id":operationID,
            "targetId":NornFleetTopologyDraft.stagingTarget, "action":"change", "phase":"requested", "revision":1,
            "sourceCommit":String(repeating:"b",count:40)]
        return try JSONDecoder().decode(NornFleetLifecycleRecord.self, from: JSONSerialization.data(withJSONObject:value))
    }
    static func report() -> [String: Any] {
        let source=Data("original".utf8), document=Data("draft".utf8)
        func digest(_ data: Data) -> String { "sha256:" + SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined() }
        return ["schemaVersion":"norn.fleet-lifecycle-topology-draft/v1", "operationId":operationID, "draftId":draftID,
                "targetId":NornFleetTopologyDraft.stagingTarget, "sourceCommit":String(repeating:"b",count:40),
                "repository":"antiartificial/norn-fleet", "sourcePath":"environments/staging/nyc3/cluster.yaml",
                "sourceDigest":digest(source), "resultDigest":digest(document), "source":source.base64EncodedString(),
                "document":document.base64EncodedString(), "change":["pool":"app","desired":3],
                "changes":[["field":"desired","before":2,"after":3]], "reportedBy":"verifier",
                "recordedAt":"2026-12-23T12:00:00Z", "requiresNewCommit":true, "authorizesPlan":false,
                "authorizesApply":false, "releasesFence":false]
    }
    func testNewTopologyRequestRequiresRequestedUnplannedOperation() throws {
        func operation(_ phase: String, _ revision: Int, _ action: String) throws -> NornFleetLifecycleRecord {
            let body: [String: Any] = ["schemaVersion":"norn.fleet-lifecycle-operation/v1", "id":Self.operationID,
                "targetId":NornFleetTopologyDraft.stagingTarget, "action":action, "phase":phase, "revision":revision,
                "sourceCommit":String(repeating:"b", count:40)]
            return try JSONDecoder().decode(NornFleetLifecycleRecord.self, from: JSONSerialization.data(withJSONObject: body))
        }
        XCTAssertTrue(NornFleetTopologyRequest.canRequest(operation: try operation("requested", 1, "change")))
        XCTAssertFalse(NornFleetTopologyRequest.canRequest(operation: try operation("planned", 1, "change")))
        XCTAssertFalse(NornFleetTopologyRequest.canRequest(operation: try operation("requested", 2, "change")))
        XCTAssertFalse(NornFleetTopologyRequest.canRequest(operation: try operation("requested", 1, "teardown")))
    }
    func testPendingTopologyRequestRetainsExactAuthorityAndOperation() throws {
        let operation = try Self.operation()
        XCTAssertTrue(NornFleetTopologyRequest.canRequest(operation: operation))
        let pending = PendingTopologyRequest(authority: "https://fleet.example.test", operationID: Self.operationID, draftID: Self.draftID,
            targetID: NornFleetTopologyDraft.stagingTarget, sourceCommit: String(repeating: "b", count: 40), actor: String(repeating: "a", count: 64),
            change: NornFleetTopologyRequestChange(pool: "app", size: nil, min: nil, desired: 3, max: nil))
        let raw = try XCTUnwrap(String(data: JSONEncoder().encode(pending), encoding: .utf8))
        let suite = "dev.norn.topology-test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(raw, forKey: "pending")
        XCTAssertTrue(PendingTopologyRequest.confirmStored(raw, key: "pending", defaults: defaults))
        XCTAssertFalse(PendingTopologyRequest.confirmStored(raw, key: "missing", defaults: defaults))
        XCTAssertEqual(PendingTopologyRequest.decode(raw), pending)
        XCTAssertTrue(pending.matches(authority: "https://fleet.example.test", operation: operation))
        XCTAssertFalse(pending.matches(authority: "https://other.example.test", operation: operation))
        let invalid = raw.replacingOccurrences(of: Self.draftID, with: "invalid")
        XCTAssertNil(PendingTopologyRequest.decode(invalid))
    }
    func testTopologyRequestRejectsDuplicateReceiptAndInvalidChange() throws {
        let change = NornFleetTopologyRequestChange(pool: "app", size: nil, min: nil, desired: 3, max: nil)
        XCTAssertTrue(change.isValid)
        XCTAssertEqual(change.displayedFields, ["Pool: app", "Desired: 3"])
        let complete = NornFleetTopologyRequestChange(pool: "db", size: "s-2", min: 0, desired: 2, max: 4)
        XCTAssertEqual(complete.displayedFields, ["Pool: db", "Size: s-2", "Minimum: 0", "Desired: 2", "Maximum: 4"])
        XCTAssertFalse(NornFleetTopologyRequestChange(pool: "app", size: nil, min: nil, desired: -1, max: nil).isValid)
        let raw = Data("{\"request\":{},\"replayed\":false,\"replayed\":true}".utf8)
        var receipt = TopologyReceiptKeys(data: raw)
        XCTAssertNil(receipt.requestData())
    }
    func testDiagnosticChecksExactShapeAndBinding() throws {
        let operation = try Self.operation()
        let valid: [String: Any] = ["schemaVersion": "norn.fleet-lifecycle-topology-draft-diagnostic/v1", "operationId": Self.operationID,
            "draftId": Self.draftID, "targetId": NornFleetTopologyDraft.stagingTarget, "code": "publication_unconfirmed",
            "reportedBy": "verifier", "recordedAt": "2026-12-23T12:00:00Z", "authorizesPlan": false,
            "authorizesApply": false, "releasesFence": false]
        func accepted(_ object: [String: Any]) throws -> Bool {
            let data = try JSONSerialization.data(withJSONObject: object)
            guard NornFleetTopologyDiagnostic.exactShape(data), let value = try? JSONDecoder().decode(NornFleetTopologyDiagnostic.self, from: data) else { return false }
            return value.matches(operation: operation, draft: Self.draftID)
        }
        XCTAssertTrue(try accepted(valid))
        for (key, value) in [("draftId", Self.operationID), ("code", "unknown"), ("authorizesApply", true), ("releasesFence", true), ("extra", true)] as [(String, Any)] {
            var bad = valid; bad[key] = value
            XCTAssertFalse(try accepted(bad), key)
        }
        let raw = String(decoding: try JSONSerialization.data(withJSONObject: valid), as: UTF8.self)
        XCTAssertFalse(NornFleetTopologyDiagnostic.exactShape(Data(raw.replacingOccurrences(of: "\"authorizesApply\":false", with: "\"authorizesApply\":false,\"authorizesApply\":true").utf8)))
    }
    func testReportChecksBindingDocumentsAndNonAuthorizingFlags() throws {
        let operation=try Self.operation()
        func valid(_ object:[String:Any]) throws -> Bool {
            let data=try JSONSerialization.data(withJSONObject:object)
            guard NornFleetTopologyDraft.exactShape(data), let value=try? JSONDecoder().decode(NornFleetTopologyDraft.self,from:data) else {return false}
            return value.matches(operation:operation,draft:Self.draftID)
        }
        XCTAssertTrue(try valid(Self.report()))
        let json = try JSONSerialization.data(withJSONObject: Self.report(), options: [.sortedKeys])
        let raw = String(decoding: json, as: UTF8.self)
        XCTAssertFalse(NornFleetTopologyDraft.exactShape(Data(raw.replacingOccurrences(of: "\"authorizesApply\":false", with: "\"authorizesApply\":false,\"authorizesApply\":true").utf8)))
        XCTAssertFalse(NornFleetTopologyDraft.exactShape(Data(raw.replacingOccurrences(of: "\"desired\":3", with: "\"desired\":3,\"des\\u0069red\":4").utf8)))
        for (key, value) in [("authorizesApply",true),("releasesFence",true),("targetId","tgt_"+String(repeating:"a",count:64)),("resultDigest","sha256:"+String(repeating:"a",count:64)),("unknown","unexpected")] as [(String,Any)] {
            var bad=Self.report();bad[key]=value
            XCTAssertFalse(try valid(bad),key)
        }
        var mismatch=Self.report();mismatch["changes"]=[["field":"desired","before":2,"after":4]]
        XCTAssertFalse(try valid(mismatch))
    }
}
