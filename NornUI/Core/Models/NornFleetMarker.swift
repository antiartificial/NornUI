import Foundation
import CryptoKit

nonisolated struct NornFleetMarkerRequest: Decodable, Sendable {
    let schemaVersion: String
    let operationId: String
    let candidateId: String
    let targetId: String
    let sourceCommit: String
    let terminalEvidenceSha256: String
    let postStateSha256: String
    let postBackendVersionId: String
    let postLineage: String
    let postSerial: UInt64
    let requestedBy: String
    let requestedAt: String
    let authorizesApply: Bool
    let releasesFence: Bool

    func matches(operation: String, candidate: String) -> Bool {
        schemaVersion == "norn.external-removal-marker-request/v1" && operationId == operation && candidateId == candidate &&
        Self.validIDs(operation: operation, candidate: candidate) && targetId.matchesMarkerPattern("^tgt_[0-9a-f]{64}$") &&
        sourceCommit.matchesMarkerPattern("^[0-9a-f]{40}$") && terminalEvidenceSha256.matchesMarkerPattern("^[0-9a-f]{64}$") &&
        postStateSha256.matchesMarkerPattern("^[0-9a-f]{64}$") && !postBackendVersionId.isEmpty && postBackendVersionId != "null" &&
        postBackendVersionId.utf8.count <= 1024 && Self.canonicalUUID(postLineage) && postSerial <= 9_007_199_254_740_991 &&
        !requestedBy.isEmpty && Self.validDate(requestedAt) && !authorizesApply && !releasesFence
    }

    static func canonicalUUID(_ value: String) -> Bool { UUID(uuidString: value)?.uuidString.lowercased() == value }
    static func validIDs(operation: String, candidate: String) -> Bool { canonicalUUID(operation) && canonicalUUID(candidate) && operation != candidate }
    static func validDate(_ value: String) -> Bool {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: value) != nil || ISO8601DateFormatter().date(from: value) != nil
    }
}

nonisolated struct NornFleetMarkerReview: Decodable, Equatable, Sendable {
    struct Output: Decodable, Equatable, Sendable { let name: String; let sensitive: Bool }
    struct Evidence: Decodable, Equatable, Sendable { let planSha256: String; let planJsonSha256: String; let markerIdSha256: String; let outputs: [Output] }
    let schemaVersion: String
    let operationId: String
    let candidateId: String
    let targetId: String
    let account: String
    let stateBackend: String
    let sourceCommit: String
    let terminalEvidenceSha256: String
    let postStateSha256: String
    let postBackendVersionId: String
    let postLineage: String
    let postSerial: UInt64
    let fenceGeneration: Int64
    let authorityEpoch: Int64
    let evidence: Evidence
    let reportedBy: String
    let recordedAt: String
    let authorizesApply: Bool
    let releasesFence: Bool

    func matches(_ request: NornFleetMarkerRequest) -> Bool {
        guard schemaVersion == "norn.external-removal-marker-review/v1", request.matches(operation: operationId, candidate: candidateId),
              targetId == request.targetId, sourceCommit == request.sourceCommit, terminalEvidenceSha256 == request.terminalEvidenceSha256,
              postStateSha256 == request.postStateSha256, postBackendVersionId == request.postBackendVersionId,
              postLineage == request.postLineage, postSerial == request.postSerial, !account.isEmpty,
              let backend = URLComponents(string: stateBackend), backend.scheme == "s3", backend.host != nil,
              backend.user == nil, backend.password == nil, backend.query == nil, backend.fragment == nil,
              fenceGeneration > 0, authorityEpoch > 0, evidence.planSha256.matchesMarkerPattern("^[0-9a-f]{64}$"),
              evidence.planJsonSha256.matchesMarkerPattern("^[0-9a-f]{64}$"), evidence.markerIdSha256.matchesMarkerPattern("^[0-9a-f]{64}$"),
              evidence.outputs.count <= 256, !reportedBy.isEmpty, NornFleetMarkerRequest.validDate(recordedAt), !authorizesApply, !releasesFence
        else { return false }
        return evidence.outputs.enumerated().allSatisfy { index, output in
            output.name.matchesMarkerPattern("^[A-Za-z_][A-Za-z0-9_-]{0,127}$") && (index == 0 || evidence.outputs[index - 1].name < output.name)
        }
    }
}

nonisolated struct NornFleetMarkerChallenge: Decodable, Sendable {
    struct Binding: Decodable, Equatable, Sendable {
        let schemaVersion: String
        let operationId: String
        let candidateId: String
        let review: NornFleetMarkerReview
    }
    let schemaVersion: String
    let binding: Binding
    let bindingJson: String
    let bindingSha256: String
    let requestedBy: String
    let requestedAt: String
    let requiresFreshStateVerification: Bool
    let requiresFreshContainmentVerification: Bool
    let approved: Bool
    let authorizesApply: Bool
    let releasesFence: Bool

    func matches(_ review: NornFleetMarkerReview) -> Bool {
        guard schemaVersion == "norn.external-removal-marker-challenge/v1",
              binding.schemaVersion == "norn.external-removal-marker-approval-binding/v1",
              binding.operationId == review.operationId, binding.candidateId == review.candidateId,
              NornFleetMarkerRequest.validIDs(operation: binding.operationId, candidate: binding.candidateId),
              binding.review == review, !requestedBy.isEmpty, NornFleetMarkerRequest.validDate(requestedAt),
              requiresFreshStateVerification, requiresFreshContainmentVerification, !approved, !authorizesApply, !releasesFence,
              bindingSha256.matchesMarkerPattern("^[0-9a-f]{64}$"), let data = bindingJson.data(using: .utf8),
              !data.isEmpty, data.count <= 65_536, Self.exactBindingShape(data),
              let decoded = try? JSONDecoder().decode(Binding.self, from: data), decoded == binding
        else { return false }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == bindingSha256
    }

    private static func exactBindingShape(_ data: Data) -> Bool {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              Set(object.keys) == Set(["schemaVersion", "operationId", "candidateId", "review"]),
              let review = object["review"] as? [String: Any],
              Set(review.keys) == Set(["schemaVersion", "operationId", "candidateId", "targetId", "account", "stateBackend", "sourceCommit", "terminalEvidenceSha256", "postStateSha256", "postBackendVersionId", "postLineage", "postSerial", "fenceGeneration", "authorityEpoch", "evidence", "reportedBy", "recordedAt", "authorizesApply", "releasesFence"]),
              let evidence = review["evidence"] as? [String: Any],
              Set(evidence.keys) == Set(["planSha256", "planJsonSha256", "markerIdSha256", "outputs"]),
              let outputs = evidence["outputs"] as? [[String: Any]] else { return false }
        return outputs.allSatisfy { Set($0.keys) == Set(["name", "sensitive"]) }
    }
}

nonisolated struct NornFleetMarkerReviewSelection: Decodable, Equatable, Sendable {
    let schemaVersion: String
    let operationId: String
    let candidateId: String
    let targetId: String
    let challengeSha256: String
    let reviewRunId: UInt64
    let replacesReviewRunId: UInt64
    let requestedBy: String
    let requestedAt: String
    let authorizesApply: Bool
    let releasesFence: Bool

    func matches(_ challenge: NornFleetMarkerChallenge) -> Bool {
        challenge.matches(challenge.binding.review) && schemaVersion == "norn.external-removal-marker-review-selection/v1" &&
        operationId == challenge.binding.operationId && candidateId == challenge.binding.candidateId &&
        targetId == challenge.binding.review.targetId && challengeSha256 == challenge.bindingSha256 &&
        reviewRunId > 0 && reviewRunId <= 9_007_199_254_740_991 && replacesReviewRunId <= 9_007_199_254_740_991 &&
        reviewRunId != replacesReviewRunId && !requestedBy.isEmpty && NornFleetMarkerRequest.validDate(requestedAt) && !authorizesApply && !releasesFence
    }
}

nonisolated struct NornFleetMarkerApprovalObservation: Decodable, Sendable {
    struct Evidence: Decodable, Sendable {
        let challengeSha256: String
        let reviewRunId: UInt64
        let repositoryId: UInt64
        let environmentId: UInt64
        let reviewerId: UInt64
        let workflowSha256: String
        let workflowCommit: String
        let transcriptSha256: String
        let sourceCommit: String
        let observedAt: String
    }
    let schemaVersion: String
    let operationId: String
    let candidateId: String
    let targetId: String
    let evidence: Evidence
    let recordedAt: String
    let requiresFreshStateVerification: Bool
    let requiresFreshContainmentVerification: Bool
    let authorizesApply: Bool
    let releasesFence: Bool

    func matches(_ selection: NornFleetMarkerReviewSelection, challenge: NornFleetMarkerChallenge) -> Bool {
        selection.matches(challenge) && schemaVersion == "norn.external-removal-marker-approval-observation/v1" &&
        operationId == selection.operationId && candidateId == selection.candidateId && targetId == selection.targetId &&
        evidence.challengeSha256 == selection.challengeSha256 && evidence.reviewRunId == selection.reviewRunId &&
        [evidence.repositoryId, evidence.environmentId, evidence.reviewerId].allSatisfy { $0 > 0 && $0 <= 9_007_199_254_740_991 } &&
        evidence.workflowSha256 == "4ac1d6c859786f4cb2a6ff3978dea6f6ec51e763b1d59ffaf714091593423c69" &&
        evidence.workflowCommit.matchesMarkerPattern("^[0-9a-f]{40}$") && evidence.transcriptSha256.matchesMarkerPattern("^[0-9a-f]{64}$") &&
        evidence.sourceCommit == challenge.binding.review.sourceCommit && NornFleetMarkerRequest.validDate(evidence.observedAt) &&
        NornFleetMarkerRequest.validDate(recordedAt) && requiresFreshStateVerification && requiresFreshContainmentVerification && !authorizesApply && !releasesFence
    }
}

private extension String {
    nonisolated func matchesMarkerPattern(_ pattern: String) -> Bool { range(of: pattern, options: .regularExpression) != nil }
}
