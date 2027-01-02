import Foundation
import CryptoKit

enum NornClientError: LocalizedError, Sendable, Equatable {
    case invalidBaseURL
    case missingCredential
    case invalidIdempotencyKey
    case invalidResponse
    case topologyRequestNotFound
    case draftRevisionRequestNotFound
    case http(status: Int, message: String?, requestID: String?)
    case decoding(message: String)
    case transport(message: String)
    case unsupportedWebSocketMessage

    var errorDescription: String? {
        switch self {
        case .invalidBaseURL:
            return "The Norn server address must use HTTPS, or HTTP on a loopback address."
        case .missingCredential:
            return "No access token is available for this server profile."
        case .invalidIdempotencyKey:
            return "A non-empty idempotency key is required for this operation."
        case .invalidResponse:
            return "Norn returned an invalid response."
        case .topologyRequestNotFound:
            return "The exact topology request was not found."
        case .draftRevisionRequestNotFound:
            return "The exact draft revision request was not found."
        case let .http(status, message, requestID):
            let detail = message.map { ": \($0)" } ?? ""
            let request = requestID.map { " (request \($0))" } ?? ""
            return "Norn request failed (HTTP \(status))\(detail)\(request)"
        case let .decoding(message):
            return "Norn returned data the app could not read: \(message)"
        case let .transport(message):
            return "Norn could not be reached: \(message)"
        case .unsupportedWebSocketMessage:
            return "Norn sent an unsupported event-stream message."
        }
    }
}

/// The authenticated v1 Norn transport. All mutable work is queued on the server
/// so an operation survives this client process and an API restart.
actor NornClient: NornClientProtocol {
    private let profile: NornServerProfile
    private let credentialVault: any NornCredentialVault
    private let session: URLSession

    init(
        profile: NornServerProfile,
        credentialVault: some NornCredentialVault,
        session: URLSession = .shared
    ) throws {
        guard Self.isAllowedBaseURL(profile.baseURL) else {
            throw NornClientError.invalidBaseURL
        }
        self.profile = profile
        self.credentialVault = credentialVault
        self.session = session
    }

    func capabilities() async throws -> NornCapabilities {
        try await get("api/v1/capabilities")
    }

    func hostMetrics() async throws -> NornHostMetrics {
        try await get("api/v1/host/metrics")
    }

    func hostMetricsHistory(range: NornHistoryRange) async throws -> NornHostHistoryPage {
        var components = URLComponents(url: try url(path: "api/v1/host/metrics/history"), resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "start", value: range.start.ISO8601Format()),
            URLQueryItem(name: "end", value: range.end.ISO8601Format()),
            URLQueryItem(name: "step", value: String(range.step)),
            URLQueryItem(name: "includeServices", value: range.includesServices ? "true" : "false")
        ]
        guard let endpoint = components?.url else { throw NornClientError.invalidBaseURL }
        return try await perform(url: endpoint, method: "GET")
    }

    func resourceSuggestions() async throws -> [NornResourceSuggestion] {
        let response: NornResourceSuggestionList = try await get("api/resources/suggestions")
        return response.suggestions
    }

    func health() async throws -> NornHealth {
        try await get("api/health")
    }

    func hostStatus() async throws -> NornHostStatus {
        try await get("api/v1/host/status")
    }

    func serviceManifest() async throws -> NornServiceManifest {
        do {
            return try await get("api/v1/services/manifest")
        } catch let NornClientError.http(status, _, _) where status == 404 {
            // Norn v2.20 and earlier expose the same authenticated manifest
            // schema on this compatibility route. Keep the fallback limited to
            // a missing versioned endpoint: authentication, decoding, TLS, and
            // server failures must remain visible to the operator.
            return try await get("api/services/manifest")
        }
    }

	func apps() async throws -> [NornAppStatus] { try await get("api/v1/apps") }

    func operations(activeOnly: Bool, limit: Int) async throws -> [NornOperation] {
        var components = URLComponents(url: try url(path: "api/operations"), resolvingAgainstBaseURL: false)
        let boundedLimit = min(max(limit, 1), 200)
        var items = [URLQueryItem(name: "limit", value: String(boundedLimit))]
        if activeOnly {
            items.append(URLQueryItem(name: "active", value: "true"))
        }
        components?.queryItems = items
        guard let endpoint = components?.url else {
            throw NornClientError.invalidBaseURL
        }
        let result: NornOperationList = try await perform(url: endpoint, method: "GET")
        return result.operations
    }

    func operation(id: String) async throws -> NornOperation {
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NornClientError.invalidResponse
        }
        return try await get("api/v1/operations/\(id.pathComponentEncoded)")
    }

    func auditMutations(limit: Int) async throws -> [MutationAuditEvent] {
        var components = URLComponents(url: try url(path: "api/v1/audit/mutations"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "limit", value: String(min(max(limit, 1), 500)))]
        guard let endpoint = components?.url else {
            throw NornClientError.invalidBaseURL
        }
        let result: MutationAuditList = try await perform(url: endpoint, method: "GET")
        return result.events
    }

    func beaconEvents(limit: Int) async throws -> [NornBeaconEvent] {
        var components = URLComponents(url: try url(path: "api/events"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "limit", value: String(min(max(limit, 1), 200)))]
        guard let endpoint = components?.url else {
            throw NornClientError.invalidBaseURL
        }
        let result: NornBeaconList = try await perform(url: endpoint, method: "GET")
        return result.events
    }

    func releases() async throws -> NornReleaseList {
        do {
            let releases: NornReleaseList = try await get("api/v1/releases")
            return releases.canonicalized()
        } catch let NornClientError.http(status, _, _) where status == 404 {
            // Older servers exposed only the compatibility route. Keep the
            // fallback narrow so authorization and decoding failures remain
            // visible instead of being silently masked.
            let releases: NornReleaseList = try await get("api/platform/releases")
            return releases.canonicalized()
        }
    }

    /// Rotates a managed device token and writes the replacement to Keychain
    /// before returning metadata to the app model. The server revokes the old
    /// token atomically; a storage failure therefore requires re-enrollment.
    func rotateCredential() async throws -> NornIssuedToken {
        let issued: NornIssuedToken = try await perform(
            path: "api/v1/auth/rotate",
            method: "POST",
            body: Data("{}".utf8)
        )
        do {
            try await credentialVault.store(
                NornCredential(accessToken: issued.token),
                for: profile.credentialID
            )
        } catch {
            throw NornClientError.transport(message: "The replacement token could not be saved. Re-enroll this Mac.")
        }
        return issued
    }

    func revokeCredential() async throws {
        try await performEmpty(
            path: "api/v1/auth/revoke",
            method: "POST",
            body: Data("{}".utf8)
        )
        try await credentialVault.removeCredential(for: profile.credentialID)
    }

	func fleetInventory() async throws -> NornFleetInventory {
		try await get("api/v1/fleet/node-pools")
	}

    func fleetTargetDirectory(cursor: String) async throws -> NornFleetTargetDirectory {
        guard cursor.isEmpty || cursor.range(of: "^[A-Za-z0-9_-]{1,256}$", options: .regularExpression) != nil else { throw NornClientError.invalidResponse }
        var components = URLComponents(url: try url(path: "api/v1/fleet/targets"), resolvingAgainstBaseURL: false)
        if !cursor.isEmpty { components?.queryItems = [URLQueryItem(name: "cursor", value: cursor)] }
        guard let endpoint = components?.url else { throw NornClientError.invalidBaseURL }
        let page: NornFleetTargetDirectory = try await perform(url: endpoint, method: "GET")
        guard page.schemaVersion == "norn.fleet-target-directory/v1", page.items.count <= 50,
              page.nextCursor.isEmpty || (page.items.count == 50 && page.nextCursor.range(of: "^[A-Za-z0-9_-]{1,256}$", options: .regularExpression) != nil),
              Set(page.items.map(\.targetId)).count == page.items.count,
              page.items.allSatisfy({ item in
                  guard item.targetId.range(of: "^tgt_[0-9a-f]{64}$", options: .regularExpression) != nil,
                        !item.provider.isEmpty, !item.providerAccount.isEmpty, !item.createdAt.isEmpty,
                        let backend = URLComponents(string: item.stateBackend), backend.scheme != nil, backend.host != nil,
                        backend.user == nil, backend.password == nil, backend.query == nil, backend.fragment == nil,
                        Set(item.aliases).count == item.aliases.count else { return false }
                  return item.aliases.allSatisfy { $0.range(of: "^(cluster|environment):.+", options: .regularExpression) != nil }
              }) else { throw NornClientError.invalidResponse }
        return page
    }

    func fleetRegisteredTarget(id: String) async throws -> NornFleetRegisteredTarget {
        guard id.range(of: "^tgt_[0-9a-f]{64}$", options: .regularExpression) != nil else { throw NornClientError.invalidResponse }
        let target: NornFleetRegisteredTarget = try await get("api/v1/fleet/targets/\(id.pathComponentEncoded)")
        guard target.targetId == id else { throw NornClientError.invalidResponse }
        return target
    }

    func fleetLifecycleControllerPoll() async throws -> NornFleetControllerPoll {
        let value: NornFleetControllerPoll = try await get("api/v1/fleet/lifecycle/execution-controller/poll")
        guard value.readiness == "not_checked", !value.authorizesApply else { throw NornClientError.invalidResponse }
        if let report = value.report {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let date = formatter.date(from: report.recordedAt) ?? ISO8601DateFormatter().date(from: report.recordedAt)
            guard report.schemaVersion == "norn.fleet-lifecycle-controller-poll/v1",
                  ["poll_completed", "poll_failed"].contains(report.status), !report.reportedBy.isEmpty,
                  date != nil, !report.authorizesApply, ["recent", "stale", "clock_unconfirmed"].contains(value.recency)
            else { throw NornClientError.invalidResponse }
        } else if value.recency != "never_recorded" { throw NornClientError.invalidResponse }
        return value
    }

    func fleetLifecycleDirectory(cursor: String) async throws -> NornFleetLifecycleDirectory {
        guard cursor.isEmpty || UUID(uuidString: cursor) != nil else { throw NornClientError.invalidResponse }
        var components = URLComponents(url: try url(path: "api/v1/fleet/lifecycle/operations"), resolvingAgainstBaseURL: false)
        if !cursor.isEmpty { components?.queryItems = [URLQueryItem(name: "cursor", value: cursor)] }
        guard let endpoint = components?.url else { throw NornClientError.invalidBaseURL }
        let page: NornFleetLifecycleDirectory = try await perform(url: endpoint, method: "GET")
        let actions = ["install", "change", "refresh", "teardown", "reconcile_external_removal"]
        guard page.schemaVersion == "norn.fleet-lifecycle-directory/v1", page.items.count <= 50,
              page.nextCursor.isEmpty || (page.items.count == 50 && page.items.last?.id == page.nextCursor),
              Set(page.items.map(\.id)).count == page.items.count,
              page.items.allSatisfy({ UUID(uuidString: $0.id) != nil && $0.targetId.range(of: "^tgt_[0-9a-f]{64}$", options: .regularExpression) != nil && actions.contains($0.action) && !$0.createdAt.isEmpty })
        else { throw NornClientError.invalidResponse }
        return page
    }

    func fleetDraftRevisionPoll() async throws -> NornFleetDraftRevisionPoll {
        let (data, truncated) = try await performBoundedData(path: "api/v1/fleet/lifecycle/draft-revision-controller/poll", maximumBytes: 8192)
        guard !truncated, NornFleetDraftRevisionPoll.exactShape(data), let value = try? JSONDecoder().decode(NornFleetDraftRevisionPoll.self, from: data), value.valid else { throw NornClientError.invalidResponse }
        return value
    }

	func fleetLifecycleOperation(id: String) async throws -> NornFleetLifecycleRecord {
        let value = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard UUID(uuidString: value) != nil else { throw NornClientError.invalidResponse }
        let result: NornFleetLifecycleRecord = try await get("api/v1/fleet/lifecycle/operations/\(value.pathComponentEncoded)")
        guard result.schemaVersion == "norn.fleet-lifecycle-operation/v1", result.id == value, result.revision > 0, !result.phase.isEmpty else { throw NornClientError.invalidResponse }
        try Self.validateLifecycleEvidence(result)
        return result
    }

    func fleetTopologyDirectory(operation: NornFleetLifecycleRecord, cursor: String) async throws -> NornFleetTopologyDirectory {
        guard NornFleetTopologyDraft.validID(operation.id), operation.action == "change", operation.targetId == NornFleetTopologyDraft.stagingTarget,
              cursor.isEmpty || NornFleetTopologyDraft.validID(cursor) else { throw NornClientError.invalidResponse }
        let path = "api/v1/fleet/lifecycle/operations/\(operation.id.pathComponentEncoded)/topology-draft-requests"
        let (data, truncated) = try await performBoundedData(path: path, maximumBytes: 512 * 1024, query: cursor.isEmpty ? nil : [URLQueryItem(name: "cursor", value: cursor)])
        guard !truncated, NornFleetTopologyDirectory.exactShape(data), let value = try? JSONDecoder().decode(NornFleetTopologyDirectory.self, from: data), value.matches(operation: operation, cursor: cursor) else { throw NornClientError.invalidResponse }
        return value
    }

    func fleetTopologyRequest(operation: NornFleetLifecycleRecord, draftID: String) async throws -> NornFleetTopologyRequest {
        guard NornFleetTopologyDraft.validID(operation.id), NornFleetTopologyDraft.validID(draftID), operation.action == "change", operation.targetId == NornFleetTopologyDraft.stagingTarget else { throw NornClientError.invalidResponse }
        let path = "api/v1/fleet/lifecycle/operations/\(operation.id.pathComponentEncoded)/topology-draft-requests/\(draftID.pathComponentEncoded)"
        let (data, truncated) = try await performBoundedData(path: path, maximumBytes: 8192, recognizeTopologyRequestNotFound: true)
        guard !truncated, NornFleetTopologyRequest.exactShape(data), let value = try? JSONDecoder().decode(NornFleetTopologyRequest.self, from: data), value.matches(operation: operation, draft: draftID) else { throw NornClientError.invalidResponse }
        return value
    }

    func requestFleetTopologyDraft(operation: NornFleetLifecycleRecord, draftID: String, change: NornFleetTopologyRequestChange, actorBinding: String) async throws -> NornFleetTopologyRequest {
        guard NornFleetTopologyDraft.validID(operation.id), NornFleetTopologyDraft.validID(draftID), operation.action == "change", operation.targetId == NornFleetTopologyDraft.stagingTarget, change.isValid, NornFleetLifecycleRequestActor.isValidBinding(actorBinding) else { throw NornClientError.invalidResponse }
        struct Input: Encodable { let change: NornFleetTopologyRequestChange }
        let path = "api/v1/fleet/lifecycle/operations/\(operation.id.pathComponentEncoded)/topology-draft-requests/\(draftID.pathComponentEncoded)"
        let (data, truncated) = try await performBoundedData(path: path, maximumBytes: 16384, method: "POST", body: Self.encoder.encode(Input(change: change)), actorBinding: actorBinding)
        var keys = TopologyReceiptKeys(data: data)
        guard !truncated, let requestData = keys.requestData(), NornFleetTopologyRequest.exactShape(requestData), let receipt = try? JSONDecoder().decode(NornFleetTopologyRequest.self, from: requestData), receipt.matches(operation: operation, draft: draftID, expected: change) else { throw NornClientError.invalidResponse }
        let confirmed = try await fleetTopologyRequest(operation: operation, draftID: draftID)
        guard confirmed.matches(operation: operation, draft: draftID, expected: change) else { throw NornClientError.invalidResponse }
        return confirmed
    }

    func fleetTopologyDiagnostic(operation: NornFleetLifecycleRecord, draftID: String) async throws -> NornFleetTopologyDiagnostic {
        guard NornFleetTopologyDraft.validID(operation.id), NornFleetTopologyDraft.validID(draftID),
              operation.action == "change", operation.targetId == NornFleetTopologyDraft.stagingTarget else { throw NornClientError.invalidResponse }
        let path = "api/v1/fleet/lifecycle/operations/\(operation.id.pathComponentEncoded)/topology-draft-requests/\(draftID.pathComponentEncoded)/diagnostic"
        let (data, truncated) = try await performBoundedData(path: path, maximumBytes: 8192)
        guard !truncated, NornFleetTopologyDiagnostic.exactShape(data),
              let value = try? JSONDecoder().decode(NornFleetTopologyDiagnostic.self, from: data), value.matches(operation: operation, draft: draftID)
        else { throw NornClientError.invalidResponse }
        return value
    }

    func fleetTopologyDraft(operation: NornFleetLifecycleRecord, draftID: String) async throws -> NornFleetTopologyDraft {
        guard NornFleetTopologyDraft.validID(operation.id), NornFleetTopologyDraft.validID(draftID),
              operation.action == "change", operation.targetId == NornFleetTopologyDraft.stagingTarget else { throw NornClientError.invalidResponse }
        let path = "api/v1/fleet/lifecycle/operations/\(operation.id.pathComponentEncoded)/topology-drafts/\(draftID.pathComponentEncoded)"
        let (data, truncated) = try await performBoundedData(path: path, maximumBytes: 512 * 1024)
        guard !truncated, NornFleetTopologyDraft.exactShape(data),
              let value = try? JSONDecoder().decode(NornFleetTopologyDraft.self, from: data), value.matches(operation: operation, draft: draftID)
        else { throw NornClientError.invalidResponse }
        return value
    }

    func fleetDraftRevision(operation: NornFleetLifecycleRecord, draft: NornFleetTopologyDraft, successorID: String) async throws -> NornFleetDraftRevision {
        guard draft.matches(operation: operation, draft: draft.draftId), NornFleetTopologyDraft.validID(successorID), successorID != operation.id else { throw NornClientError.invalidResponse }
        let successor = try await fleetLifecycleOperation(id: successorID)
        let path = "api/v1/fleet/lifecycle/operations/\(operation.id.pathComponentEncoded)/topology-drafts/\(draft.draftId.pathComponentEncoded)/successors/\(successorID.pathComponentEncoded)/revision-report"
        let (data, truncated) = try await performBoundedData(path: path, maximumBytes: 65_536)
        guard !truncated, NornFleetDraftRevision.exactShape(data), let value = try? JSONDecoder().decode(NornFleetDraftRevision.self, from: data),
              value.matches(operation: operation, draft: draft, successor: successor) else { throw NornClientError.invalidResponse }
        return value
    }

    func fleetDraftRevisionRequest(operation: NornFleetLifecycleRecord, draft: NornFleetTopologyDraft, successorID: String) async throws -> NornFleetDraftRevisionRequest {
        guard draft.matches(operation: operation, draft: draft.draftId), NornFleetTopologyDraft.validID(successorID), successorID != operation.id else { throw NornClientError.invalidResponse }
        let successor = try await fleetLifecycleOperation(id: successorID)
        let path = "api/v1/fleet/lifecycle/operations/\(operation.id.pathComponentEncoded)/topology-drafts/\(draft.draftId.pathComponentEncoded)/successors/\(successorID.pathComponentEncoded)/revision-request"
        let (data, truncated) = try await performBoundedData(path: path, maximumBytes: 8192, recognizeDraftRevisionRequestNotFound: true)
        guard !truncated, NornFleetDraftRevisionRequest.exactShape(data), let value = try? JSONDecoder().decode(NornFleetDraftRevisionRequest.self, from: data),
              value.matches(operation: operation, draft: draft, successor: successor) else { throw NornClientError.invalidResponse }
        return value
    }

    func requestFleetDraftRevision(operation: NornFleetLifecycleRecord, draft: NornFleetTopologyDraft, successorID: String, expectedCommit: String, actorBinding: String) async throws -> NornFleetDraftRevisionRequest {
        guard draft.matches(operation: operation, draft: draft.draftId), NornFleetTopologyDraft.validID(successorID), successorID != operation.id,
              NornFleetLifecycleRequestActor.isValidBinding(actorBinding) else { throw NornClientError.invalidResponse }
        let successor = try await fleetLifecycleOperation(id: successorID)
        guard successor.targetId == draft.targetId, successor.action == "change", successor.sourceCommit == expectedCommit,
              expectedCommit != draft.sourceCommit, expectedCommit.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil else { throw NornClientError.invalidResponse }
        let path = "api/v1/fleet/lifecycle/operations/\(operation.id.pathComponentEncoded)/topology-drafts/\(draft.draftId.pathComponentEncoded)/successors/\(successorID.pathComponentEncoded)/revision-request"
        let (data, truncated) = try await performBoundedData(path: path, maximumBytes: 16384, method: "POST", actorBinding: actorBinding)
        var keys = TopologyReceiptKeys(data: data)
        guard !truncated, let requestData = keys.requestData(), NornFleetDraftRevisionRequest.exactShape(requestData),
              let receipt = try? JSONDecoder().decode(NornFleetDraftRevisionRequest.self, from: requestData),
              receipt.matches(operation: operation, draft: draft, successor: successor) else { throw NornClientError.invalidResponse }
        let confirmed = try await fleetDraftRevisionRequest(operation: operation, draft: draft, successorID: successorID)
        guard confirmed == receipt else { throw NornClientError.invalidResponse }
        return confirmed
    }

    func requestFleetMarker(operation: String, candidate: String) async throws -> NornFleetMarkerRequest {
        guard NornFleetMarkerRequest.validIDs(operation: operation, candidate: candidate) else { throw NornClientError.invalidResponse }
        let path = "api/v1/fleet/lifecycle/operations/\(operation.pathComponentEncoded)/external-removal-marker-requests"
        let value: NornFleetMarkerRequest = try await perform(path: path, method: "POST", body: Data(), idempotencyKey: candidate)
        guard value.matches(operation: operation, candidate: candidate) else { throw NornClientError.invalidResponse }
        return value
    }

    func fleetMarkerRequest(operation: String, candidate: String) async throws -> NornFleetMarkerRequest {
        guard NornFleetMarkerRequest.validIDs(operation: operation, candidate: candidate) else { throw NornClientError.invalidResponse }
        let value: NornFleetMarkerRequest = try await get("api/v1/fleet/lifecycle/operations/\(operation.pathComponentEncoded)/external-removal-marker-requests/\(candidate.pathComponentEncoded)")
        guard value.matches(operation: operation, candidate: candidate) else { throw NornClientError.invalidResponse }
        return value
    }

    func fleetMarkerReview(request: NornFleetMarkerRequest) async throws -> NornFleetMarkerReview {
        guard request.matches(operation: request.operationId, candidate: request.candidateId) else { throw NornClientError.invalidResponse }
        let value: NornFleetMarkerReview = try await get("api/v1/fleet/lifecycle/operations/\(request.operationId.pathComponentEncoded)/external-removal-marker-requests/\(request.candidateId.pathComponentEncoded)/review")
        guard value.matches(request) else { throw NornClientError.invalidResponse }
        return value
    }

    func fleetMarkerChallenge(review: NornFleetMarkerReview, create: Bool) async throws -> NornFleetMarkerChallenge {
        guard NornFleetMarkerRequest.validIDs(operation: review.operationId, candidate: review.candidateId) else { throw NornClientError.invalidResponse }
        let path = "api/v1/fleet/lifecycle/operations/\(review.operationId.pathComponentEncoded)/external-removal-marker-requests/\(review.candidateId.pathComponentEncoded)/approval-challenge"
        let value: NornFleetMarkerChallenge = try await (create ? perform(path: path, method: "POST", body: Data()) : get(path))
        guard value.matches(review) else { throw NornClientError.invalidResponse }
        return value
    }

    func selectFleetMarkerReview(challenge: NornFleetMarkerChallenge, run: UInt64, replaces: UInt64) async throws -> NornFleetMarkerReviewSelection {
        guard challenge.matches(challenge.binding.review), run > 0, run <= 9_007_199_254_740_991,
              replaces <= 9_007_199_254_740_991, run != replaces else { throw NornClientError.invalidResponse }
        struct Input: Encodable { let reviewRunId: UInt64; let replacesReviewRunId: UInt64 }
        let path = "api/v1/fleet/lifecycle/operations/\(challenge.binding.operationId.pathComponentEncoded)/external-removal-marker-requests/\(challenge.binding.candidateId.pathComponentEncoded)/review-selection"
        let value: NornFleetMarkerReviewSelection = try await perform(path: path, method: "POST", body: Self.encoder.encode(Input(reviewRunId: run, replacesReviewRunId: replaces)))
        guard value.matches(challenge), value.reviewRunId == run, value.replacesReviewRunId == replaces else { throw NornClientError.invalidResponse }
        return value
    }

    func fleetMarkerSelection(challenge: NornFleetMarkerChallenge) async throws -> NornFleetMarkerReviewSelection {
        guard challenge.matches(challenge.binding.review) else { throw NornClientError.invalidResponse }
        let path = "api/v1/fleet/lifecycle/operations/\(challenge.binding.operationId.pathComponentEncoded)/external-removal-marker-requests/\(challenge.binding.candidateId.pathComponentEncoded)/review-selection"
        let value: NornFleetMarkerReviewSelection = try await get(path)
        guard value.matches(challenge) else { throw NornClientError.invalidResponse }
        return value
    }

    func fleetMarkerApproval(challenge: NornFleetMarkerChallenge, selection: NornFleetMarkerReviewSelection) async throws -> NornFleetMarkerApprovalObservation {
        guard selection.matches(challenge) else { throw NornClientError.invalidResponse }
        let path = "api/v1/fleet/lifecycle/operations/\(challenge.binding.operationId.pathComponentEncoded)/external-removal-marker-requests/\(challenge.binding.candidateId.pathComponentEncoded)/review-observation"
        let value: NornFleetMarkerApprovalObservation = try await get(path)
        guard value.matches(selection, challenge: challenge), try await fleetMarkerSelection(challenge: challenge) == selection else { throw NornClientError.invalidResponse }
        return value
    }

    func registerFleetLifecycleTarget(_ request: NornFleetTargetRegistration, idempotencyKey: String) async throws -> NornFleetRegisteredTarget {
        try await registerFleetLifecycleTarget(request, idempotencyKey: idempotencyKey, actorBinding: nil)
    }

    func fleetTargetRegistrationActor() async throws -> NornFleetTargetRegistrationActor {
        let actor: NornFleetTargetRegistrationActor = try await get("api/v1/fleet/target-registration-actor")
        guard actor.schemaVersion == "norn.fleet-target-registration-actor/v1", !actor.authorizesApply,
              NornFleetLifecycleRequestActor.isValidBinding(actor.actorSha256) else { throw NornClientError.invalidResponse }
        return actor
    }

    func registerFleetLifecycleTarget(_ request: NornFleetTargetRegistration, idempotencyKey: String, actorBinding: String?) async throws -> NornFleetRegisteredTarget {
        guard request.provider == "digitalocean", request.aliases.count == 1,
              NornFleetTargetRegistration.make(account: request.providerAccount, backend: request.stateBackend, alias: request.aliases[0]) == request,
              !idempotencyKey.isEmpty, idempotencyKey.count <= 200,
              idempotencyKey == idempotencyKey.trimmingCharacters(in: .whitespacesAndNewlines),
              actorBinding.map(NornFleetLifecycleRequestActor.isValidBinding) ?? true else { throw NornClientError.invalidResponse }
        struct Receipt: Decodable { let id: String; let kind: String; let status: String; let ref: String; let targetActorSha256: String? }
        let receipt: Receipt = try await perform(path: "api/v1/fleet/targets", method: "POST", body: Self.encoder.encode(request), idempotencyKey: idempotencyKey, targetActorBinding: actorBinding)
        guard !receipt.id.isEmpty, receipt.kind == "fleet.target.register", receipt.status == "succeeded",
              receipt.ref.range(of: "^tgt_[0-9a-f]{64}$", options: .regularExpression) != nil,
              actorBinding == nil || receipt.targetActorSha256 == actorBinding else { throw NornClientError.invalidResponse }
        let target: NornFleetRegisteredTarget = try await get("api/v1/fleet/targets/\(receipt.ref.pathComponentEncoded)")
        guard target.targetId == receipt.ref, target.provider == request.provider, target.providerAccount == request.providerAccount,
              target.stateBackend == request.stateBackend, target.aliases.contains(request.aliases[0]) else { throw NornClientError.invalidResponse }
        return target
    }

    func requestFleetLifecycle(_ request: NornFleetLifecycleRequest, idempotencyKey: String) async throws -> NornFleetLifecycleRecord {
        try await requestFleetLifecycle(request, idempotencyKey: idempotencyKey, actorBinding: nil)
    }

    func fleetLifecycleRequestActor() async throws -> NornFleetLifecycleRequestActor {
        let actor: NornFleetLifecycleRequestActor = try await get("api/v1/fleet/lifecycle/request-actor")
        guard actor.schemaVersion == "norn.fleet-lifecycle-request-actor/v1", !actor.authorizesApply,
              NornFleetLifecycleRequestActor.isValidBinding(actor.actorSha256) else { throw NornClientError.invalidResponse }
        return actor
    }

    func requestFleetLifecycle(_ request: NornFleetLifecycleRequest, idempotencyKey: String, actorBinding: String?) async throws -> NornFleetLifecycleRecord {
        guard request.targetId.range(of: "^tgt_[0-9a-f]{64}$", options: .regularExpression) != nil,
              request.sourceCommit.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil,
              ["install", "change", "refresh", "teardown", "reconcile_external_removal"].contains(request.action),
              !idempotencyKey.isEmpty, idempotencyKey.count <= 200,
              idempotencyKey == idempotencyKey.trimmingCharacters(in: .whitespacesAndNewlines),
              actorBinding.map(NornFleetLifecycleRequestActor.isValidBinding) ?? true else { throw NornClientError.invalidResponse }
        let record: NornFleetLifecycleRecord = try await perform(path: "api/v1/fleet/lifecycle/requests", method: "POST", body: Self.encoder.encode(request), idempotencyKey: idempotencyKey, actorBinding: actorBinding)
        guard record.schemaVersion == "norn.fleet-lifecycle-operation/v1", UUID(uuidString: record.id) != nil,
              record.targetId == request.targetId, record.action == request.action, record.sourceCommit == request.sourceCommit,
              record.revision > 0, !record.phase.isEmpty, actorBinding == nil || record.requestActorSha256 == actorBinding else { throw NornClientError.invalidResponse }
        try Self.validateLifecycleEvidence(record)
        return record
    }

    func requestExternalRemovalStage(operationID: String, stage: String) async throws -> NornFleetLifecycleRecord.Stage {
        guard UUID(uuidString: operationID) != nil, ["refresh-inputs", "plan", "reserve", "approval-request", "admit"].contains(stage) else { throw NornClientError.invalidResponse }
        let result: NornFleetLifecycleRecord.Stage = try await perform(path: "api/v1/fleet/lifecycle/operations/\(operationID.pathComponentEncoded)/external-removal-stages/\(stage.pathComponentEncoded)", method: "POST", body: Data())
        guard result.request.operationId == operationID, result.request.stage == stage, !result.request.targetId.isEmpty,
              !result.request.requestedAt.isEmpty, !result.request.authorizesApply, !result.authorizesApply,
              ["queued", "dispatch_unconfirmed", "evidence_unconfirmed", "evidence_recorded"].contains(result.status) else { throw NornClientError.invalidResponse }
        return result
    }

    func requestLifecycleExecution(operation: NornFleetLifecycleRecord) async throws -> NornFleetLifecycleRecord.ExecutionRequest {
        guard UUID(uuidString: operation.id)?.uuidString.lowercased() == operation.id, operation.phase == "planned",
              operation.plan?.sourceManifestSha256?.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
              operation.plan?.teardownOverlaySha256 == nil,
              operation.executionRequest == nil, operation.effectStart == nil, let challenge = operation.approvalChallenge,
              let selected = operation.approvalReviewSelection, let review = operation.approvalReview,
              review.reviewRunId == selected.reviewRunId, review.challengeSha256 == challenge.bindingSha256 else { throw NornClientError.invalidResponse }
        let result: NornFleetLifecycleRecord.ExecutionRequest = try await perform(path: "api/v1/fleet/lifecycle/operations/\(operation.id.pathComponentEncoded)/execution-request", method: "POST", body: Data())
        try Self.validateExecutionRequest(result, record: operation)
        guard result.request.reviewRunId == review.reviewRunId else { throw NornClientError.invalidResponse }
        return result
    }

    func requestExternalRemovalExecution(operation: NornFleetLifecycleRecord) async throws -> NornFleetLifecycleRecord.ExternalRemovalExecutionRequest {
        guard UUID(uuidString: operation.id)?.uuidString.lowercased() == operation.id,
              operation.action == "reconcile_external_removal", operation.phase == "planned",
              operation.externalRemovalExecutionRequest == nil, operation.effectStart == nil,
              operation.approvalRequest?.binding.sourceManifestSHA256?.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
              let admission = operation.admissionObservation, !admission.expired, admission.backendFenceHeldAtObservation,
              operation.reservationObservation?.status == "held" else { throw NornClientError.invalidResponse }
        try Self.validateLifecycleEvidence(operation)
        let result: NornFleetLifecycleRecord.ExternalRemovalExecutionRequest = try await perform(path: "api/v1/fleet/lifecycle/operations/\(operation.id.pathComponentEncoded)/external-removal-execution-request", method: "POST", body: Data())
        try Self.validateExternalRemovalExecutionRequest(result, record: operation)
        return result
    }

    func withdrawLifecycleExecution(operation: NornFleetLifecycleRecord) async throws -> NornFleetLifecycleRecord.ExecutionRequest {
        guard UUID(uuidString: operation.id)?.uuidString.lowercased() == operation.id,
              let existing = operation.executionRequest, ["queued", "review_superseded", "withdrawn"].contains(existing.status) else { throw NornClientError.invalidResponse }
        try Self.validateLifecycleEvidence(operation)
        let result: NornFleetLifecycleRecord.ExecutionRequest = try await perform(path: "api/v1/fleet/lifecycle/operations/\(operation.id.pathComponentEncoded)/execution-request/withdraw", method: "POST", body: Data())
        try Self.validateExecutionRequest(result, record: operation)
        let expected = existing.request, actual = result.request
        guard result.status == "withdrawn", actual.schemaVersion == expected.schemaVersion,
              actual.operationId == expected.operationId, actual.targetId == expected.targetId,
              actual.action == expected.action, actual.planDigest == expected.planDigest,
              actual.challengeSha256 == expected.challengeSha256, actual.reviewRunId == expected.reviewRunId,
              actual.requestedBy == expected.requestedBy, actual.requestedAt == expected.requestedAt,
              actual.authorizesApply == expected.authorizesApply else { throw NornClientError.invalidResponse }
        return result
    }

    func retireLifecycleExecutionClaim(operation: NornFleetLifecycleRecord) async throws -> NornFleetLifecycleRecord.ExecutionRequest {
        guard UUID(uuidString: operation.id)?.uuidString.lowercased() == operation.id,
              let execution = operation.executionRequest, execution.status == "dispatch_unconfirmed", let claim = execution.claim,
              operation.reservationObservation == nil, operation.admissionObservation == nil, operation.executionDispatch == nil, operation.effectStart == nil else { throw NornClientError.invalidResponse }
        try Self.validateLifecycleEvidence(operation)
        let body = try JSONSerialization.data(withJSONObject: ["attemptId": claim.attemptId])
        let result: NornFleetLifecycleRecord.ExecutionRequest = try await perform(path: "api/v1/fleet/lifecycle/operations/\(operation.id.pathComponentEncoded)/execution-request/retire-claim", method: "POST", body: body)
        try Self.validateExecutionRequest(result, record: operation)
        let expected = execution.request, actual = result.request
        guard result.status == "withdrawn", let retired = result.retiredClaim,
              retired.schemaVersion == claim.schemaVersion, retired.operationId == claim.operationId,
              retired.attemptId == claim.attemptId, retired.claimedBy == claim.claimedBy, retired.claimedAt == claim.claimedAt,
              actual.schemaVersion == expected.schemaVersion, actual.operationId == expected.operationId,
              actual.targetId == expected.targetId, actual.action == expected.action, actual.planDigest == expected.planDigest,
              actual.challengeSha256 == expected.challengeSha256, actual.reviewRunId == expected.reviewRunId,
              actual.requestedBy == expected.requestedBy, actual.requestedAt == expected.requestedAt,
              actual.authorizesApply == expected.authorizesApply else { throw NornClientError.invalidResponse }
        return result
    }

    func withdrawExternalRemovalExecution(operation: NornFleetLifecycleRecord) async throws -> NornFleetLifecycleRecord.ExternalRemovalExecutionWithdrawal {
        guard UUID(uuidString: operation.id)?.uuidString.lowercased() == operation.id,
              operation.action == "reconcile_external_removal", let request = operation.externalRemovalExecutionRequest,
              operation.externalRemovalExecutionDispatch == nil, operation.effectStart == nil else { throw NornClientError.invalidResponse }
        try Self.validateLifecycleEvidence(operation)
        let result: NornFleetLifecycleRecord.ExternalRemovalExecutionWithdrawal = try await perform(path: "api/v1/fleet/lifecycle/operations/\(operation.id.pathComponentEncoded)/external-removal-execution-request/withdraw", method: "POST", body: Data())
        try Self.validateExternalRemovalWithdrawal(result, request: request, record: operation)
        return result
    }

    private static func validateExternalRemovalWithdrawal(_ v: NornFleetLifecycleRecord.ExternalRemovalExecutionWithdrawal, request: NornFleetLifecycleRecord.ExternalRemovalExecutionRequest, record: NornFleetLifecycleRecord) throws {
        guard record.externalRemovalExecutionDispatch == nil, record.effectStart == nil,
              v.schemaVersion == "norn.external-removal-execution-withdrawal/v1", v.operationId == record.id,
              v.targetId == record.targetId, v.planDigest == request.planDigest, v.bindingSha256 == request.bindingSha256,
              v.writerGeneration == request.writerGeneration, v.writerHolder == request.writerHolder,
              !v.withdrawnBy.isEmpty, !v.withdrawnAt.isEmpty, !v.authorizesApply, !v.releasesFence else { throw NornClientError.invalidResponse }
    }

    func requestLifecyclePlanLaunch(operationID: String) async throws -> NornFleetLifecycleRecord.PlanLaunch {
        guard UUID(uuidString: operationID) != nil else { throw NornClientError.invalidResponse }
        let launch: NornFleetLifecycleRecord.PlanLaunch = try await perform(path: "api/v1/fleet/lifecycle/operations/\(operationID.pathComponentEncoded)/plan-launch", method: "POST", body: Data())
        try Self.validatePlanLaunch(launch, operationID: operationID, targetID: nil, action: nil, sourceCommit: nil, selectionPresent: nil)
        return launch
    }

    func selectLifecyclePlan(operationID: String, runID: UInt64) async throws -> NornFleetLifecycleRecord.PlanSelection {
        guard UUID(uuidString: operationID) != nil, runID > 0, runID <= 9007199254740991 else { throw NornClientError.invalidResponse }
        let selection: NornFleetLifecycleRecord.PlanSelection = try await perform(path: "api/v1/fleet/lifecycle/operations/\(operationID.pathComponentEncoded)/plan-selection", method: "POST", body: Self.encoder.encode(["planRunId":runID]))
        guard selection.schemaVersion == "norn.fleet-lifecycle-plan-selection/v1", selection.operationId == operationID,
              selection.planRunId == runID, !selection.targetId.isEmpty, !selection.sourceCommit.isEmpty,
              !selection.requestedBy.isEmpty, !selection.requestedAt.isEmpty, !selection.authorizesApply else { throw NornClientError.invalidResponse }
        return selection
    }

    func selectLifecycleApprovalReview(operationID:String,challenge:String,runID:UInt64,replacesID:UInt64) async throws -> NornFleetLifecycleRecord.ApprovalReviewSelection {
        guard UUID(uuidString:operationID) != nil, runID>0, runID<=9007199254740991, replacesID<=9007199254740991, runID != replacesID else {throw NornClientError.invalidResponse}
        struct Payload:Encodable {let reviewRunId:UInt64;let replacesReviewRunId:UInt64}
        let body=try JSONEncoder().encode(Payload(reviewRunId:runID,replacesReviewRunId:replacesID))
        let result:NornFleetLifecycleRecord.ApprovalReviewSelection=try await perform(path:"api/v1/fleet/lifecycle/operations/\(operationID.pathComponentEncoded)/approval-review-selection",method:"POST",body:body)
        try Self.validateApprovalReviewSelection(result,operationID:operationID,targetID:nil,challenge:challenge)
        guard result.reviewRunId==runID, result.replacesReviewRunId==replacesID else {throw NornClientError.invalidResponse}
        return result
    }
    private static func validateApprovalReviewSelection(_ value:NornFleetLifecycleRecord.ApprovalReviewSelection,operationID:String,targetID:String?,challenge:String) throws {
        guard value.schemaVersion=="norn.fleet-lifecycle-approval-review-selection/v1",value.operationId==operationID,!value.targetId.isEmpty,
              targetID==nil || value.targetId==targetID,value.challengeSha256==challenge,value.reviewRunId>0,value.reviewRunId<=9007199254740991,
              value.replacesReviewRunId<=9007199254740991,value.reviewRunId != value.replacesReviewRunId,!value.requestedBy.isEmpty,!value.requestedAt.isEmpty,!value.authorizesApply else {throw NornClientError.invalidResponse}
    }

    func requestLifecycleApprovalChallenge(operationID: String) async throws -> NornFleetLifecycleRecord.ApprovalChallenge {
        guard UUID(uuidString:operationID) != nil else { throw NornClientError.invalidResponse }
        let value: NornFleetLifecycleRecord.ApprovalChallenge = try await perform(path:"api/v1/fleet/lifecycle/operations/\(operationID.pathComponentEncoded)/approval-challenge", method:"POST", body:Data())
        try Self.validateApprovalChallenge(value, operationID:operationID)
        return value
    }
    private static func validateApprovalChallenge(_ value: NornFleetLifecycleRecord.ApprovalChallenge, operationID: String) throws {
        let b=value.binding
        guard value.schemaVersion == "norn.fleet-lifecycle-approval-challenge/v1", b.schemaVersion == "norn.fleet-lifecycle-approval-binding/v1", b.operationId == operationID,
              !b.targetId.isEmpty, !b.target.provider.isEmpty, !b.target.providerAccount.isEmpty, !b.target.stateBackend.isEmpty,
              !b.action.isEmpty, !b.sourceCommit.isEmpty, b.plan.sourceCommit == b.sourceCommit, !(b.plan.databaseScopeSha256 ?? "").isEmpty, b.planRunId > 0, UUID(uuidString:b.verificationAttemptId) != nil,
              !value.requestedBy.isEmpty, !value.requestedAt.isEmpty, value.requiresFreshStateVerification, !value.approved, !value.authorizesApply,
              let data=value.bindingJson.data(using:.utf8), let decoded=try? JSONDecoder().decode(NornFleetLifecycleRecord.ApprovalChallenge.Binding.self,from:data), decoded == b else { throw NornClientError.invalidResponse }
        let digest=SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined()
        guard digest == value.bindingSha256 else { throw NornClientError.invalidResponse }
    }

    func requestExternalRemovalInspection(operationID: String, attemptID: String, replacesID: String) async throws -> NornFleetLifecycleRecord.Inspection {
        guard UUID(uuidString: operationID) != nil, UUID(uuidString: attemptID) != nil, replacesID.isEmpty || UUID(uuidString: replacesID) != nil, attemptID != replacesID else { throw NornClientError.invalidResponse }
        struct Payload: Encodable { let replacesAttemptId: String }
        let body = try JSONEncoder().encode(Payload(replacesAttemptId: replacesID))
        let value: NornFleetLifecycleRecord.Inspection = try await perform(path: "api/v1/fleet/lifecycle/operations/\(operationID.pathComponentEncoded)/external-removal-inspection", method: "POST", body: body, idempotencyKey: attemptID)
        try Self.validateInspection(value, operationID: operationID, targetID: nil)
        guard value.request.attemptId == attemptID, value.request.replacesAttemptId == replacesID else { throw NornClientError.invalidResponse }
        return value
    }
    func requestExternalRemovalInterruptionInspection(operationID: String, attemptID: String, replacesID: String) async throws -> NornFleetLifecycleRecord.Inspection {
        guard UUID(uuidString: operationID) != nil, UUID(uuidString: attemptID) != nil, replacesID.isEmpty || UUID(uuidString: replacesID) != nil, attemptID != replacesID else { throw NornClientError.invalidResponse }
        struct Payload: Encodable { let replacesAttemptId: String }
        let body = try JSONEncoder().encode(Payload(replacesAttemptId: replacesID))
        let value: NornFleetLifecycleRecord.Inspection = try await perform(path: "api/v1/fleet/lifecycle/operations/\(operationID.pathComponentEncoded)/external-removal-interruption-inspection", method: "POST", body: body, idempotencyKey: attemptID)
        try Self.validateInspection(value, operationID: operationID, targetID: nil, interruption: true)
        guard value.request.attemptId == attemptID, value.request.replacesAttemptId == replacesID else { throw NornClientError.invalidResponse }
        return value
    }
    func requestLifecycleInterruptionInspection(operationID: String, attemptID: String, replacesID: String) async throws -> NornFleetLifecycleRecord.Inspection {
        guard UUID(uuidString: operationID) != nil, UUID(uuidString: attemptID) != nil, replacesID.isEmpty || UUID(uuidString: replacesID) != nil, attemptID != replacesID else { throw NornClientError.invalidResponse }
        struct Payload: Encodable { let replacesAttemptId: String }
        let body = try JSONEncoder().encode(Payload(replacesAttemptId: replacesID))
        let value: NornFleetLifecycleRecord.Inspection = try await perform(path: "api/v1/fleet/lifecycle/operations/\(operationID.pathComponentEncoded)/interruption-inspection", method: "POST", body: body, idempotencyKey: attemptID)
        try Self.validateInspection(value, operationID: operationID, targetID: nil, lifecycleInterruption: true)
        guard value.request.attemptId == attemptID, value.request.replacesAttemptId == replacesID else { throw NornClientError.invalidResponse }
        return value
    }
    private static func validateInspection(_ value: NornFleetLifecycleRecord.Inspection, operationID: String, targetID: String?, interruption: Bool = false, lifecycleInterruption: Bool = false) throws {
        let r=value.request
        let prefix = lifecycleInterruption ? "norn.reviewed-lifecycle-interruption-inspection-" : (interruption ? "norn.external-removal-interruption-inspection-" : "norn.external-removal-inspection-")
        guard r.schemaVersion == prefix + "request/v1", r.operationId == operationID, !r.targetId.isEmpty,
              targetID == nil || r.targetId == targetID, UUID(uuidString:r.attemptId) != nil,
              r.replacesAttemptId.isEmpty || UUID(uuidString:r.replacesAttemptId) != nil, r.writerGeneration > 0,
              !r.requestedBy.isEmpty, !r.requestedAt.isEmpty, !r.authorizesRelease, !value.authorizesRelease else { throw NornClientError.invalidResponse }
        if value.status == "queued" { guard value.claim == nil, value.failure == nil else { throw NornClientError.invalidResponse }; return }
        let failed = ["inspection_failed", "publication_unconfirmed"].contains(value.status)
        guard failed == (value.failure != nil) else { throw NornClientError.invalidResponse }
        if let f = value.failure { guard f.operationId == operationID, f.attemptId == r.attemptId, f.code == value.status, !f.reportedBy.isEmpty, !f.recordedAt.isEmpty, !f.authorizesRelease else { throw NornClientError.invalidResponse } }
        guard ["inspection_unconfirmed", "observed", "inspection_failed", "publication_unconfirmed"].contains(value.status), let c=value.claim,
              c.schemaVersion == prefix + "claim/v1", c.operationId == operationID, c.attemptId == r.attemptId,
              !c.claimedBy.isEmpty, !c.claimedAt.isEmpty, !c.authorizesRelease else { throw NornClientError.invalidResponse }
    }

    func requestLifecyclePlanVerification(operationID: String, runID: UInt64) async throws -> NornFleetLifecycleRecord.PlanVerification {
        guard UUID(uuidString: operationID) != nil, runID > 0, runID <= 9007199254740991 else { throw NornClientError.invalidResponse }
        let value: NornFleetLifecycleRecord.PlanVerification = try await perform(path: "api/v1/fleet/lifecycle/operations/\(operationID.pathComponentEncoded)/plan-verification", method: "POST", body: Data())
        try Self.validatePlanVerification(value, operationID: operationID, targetID: nil, runID: runID)
        return value
    }

    func retryLifecyclePlanVerification(operationID: String, runID: UInt64, attemptID: String) async throws -> NornFleetLifecycleRecord.PlanVerification {
        guard UUID(uuidString: operationID) != nil, UUID(uuidString: attemptID) != nil, runID > 0, runID <= 9007199254740991 else { throw NornClientError.invalidResponse }
        struct Payload: Encodable { let attemptId: String }
        let body = try JSONEncoder().encode(Payload(attemptId: attemptID))
        let value: NornFleetLifecycleRecord.PlanVerification = try await perform(path: "api/v1/fleet/lifecycle/operations/\(operationID.pathComponentEncoded)/plan-verification/retry", method: "POST", body: body)
        try Self.validatePlanVerification(value, operationID: operationID, targetID: nil, runID: runID)
        guard value.status == "retry_queued", value.retry?.previousAttemptId == attemptID else { throw NornClientError.invalidResponse }
        return value
    }

    private static func validatePlanVerification(_ value: NornFleetLifecycleRecord.PlanVerification, operationID: String, targetID: String?, runID: UInt64) throws {
        guard value.request.schemaVersion == "norn.fleet-lifecycle-plan-verification-request/v1", value.request.operationId == operationID,
              targetID == nil || value.request.targetId == targetID, value.request.planRunId == runID,
              !value.request.requestedBy.isEmpty, !value.request.requestedAt.isEmpty, !value.request.authorizesApply, !value.authorizesApply else { throw NornClientError.invalidResponse }
        if let retry = value.claimedRetry {
            guard let claim = value.claim, let generation = claim.generation, generation > 1,
                  let attempt = claim.attemptId, UUID(uuidString: attempt) != nil,
                  retry.schemaVersion == "norn.fleet-lifecycle-plan-verification-retry/v1", retry.operationId == operationID,
                  retry.planRunId == runID, retry.generation == generation, UUID(uuidString: retry.previousAttemptId) != nil,
                  retry.previousAttemptId != attempt, !retry.requestedBy.isEmpty, !retry.requestedAt.isEmpty,
                  !retry.authorizesApply, value.status != "queued" else { throw NornClientError.invalidResponse }
        }
        if let diagnostic = value.diagnostic {
            guard let claim=value.claim, diagnostic.schemaVersion == "norn.fleet-lifecycle-plan-verification-diagnostic/v1",
                  diagnostic.operationId == operationID, diagnostic.planRunId == runID, diagnostic.attemptId == claim.attemptId,
                  diagnostic.generation == claim.generation, ["plan_checks_unqualified", "plan_state_review_required", "plan_inputs_changed"].contains(diagnostic.code), diagnostic.reportedBy == claim.claimedBy,
                  !diagnostic.recordedAt.isEmpty, !diagnostic.authorizesApply, value.status != "review_recorded" else { throw NornClientError.invalidResponse }
        }
        if value.status == "queued" { guard value.claim == nil && value.diagnostic == nil else { throw NornClientError.invalidResponse }; return }
        guard ["dispatch_unconfirmed", "retry_queued", "review_recorded"].contains(value.status), let claim = value.claim,
              claim.schemaVersion == "norn.fleet-lifecycle-plan-verification-claim/v1", claim.operationId == operationID,
              claim.planRunId == runID, !claim.claimedBy.isEmpty, !claim.claimedAt.isEmpty, !claim.authorizesApply else { throw NornClientError.invalidResponse }
        if value.status == "retry_queued" {
            guard let retry = value.retry, let attempt = claim.attemptId, UUID(uuidString: attempt) != nil, let generation = claim.generation, generation > 0, generation < 1000000,
                  retry.schemaVersion == "norn.fleet-lifecycle-plan-verification-retry/v1", retry.operationId == operationID, retry.planRunId == runID,
                  retry.generation == generation + 1, retry.previousAttemptId == attempt, !retry.requestedBy.isEmpty, !retry.requestedAt.isEmpty, !retry.authorizesApply else { throw NornClientError.invalidResponse }
        }
    }

    private static func validatePlanLaunch(_ launch: NornFleetLifecycleRecord.PlanLaunch, operationID: String, targetID: String?, action: String?, sourceCommit: String?, selectionPresent: Bool?) throws {
            let request = launch.request
            guard request.schemaVersion == "norn.fleet-lifecycle-plan-launch-request/v1", request.operationId == operationID,
                  !request.targetId.isEmpty, !request.sourceCommit.isEmpty, ["install", "change", "refresh", "teardown"].contains(request.action),
                  targetID == nil || request.targetId == targetID, action == nil || request.action == action, sourceCommit == nil || request.sourceCommit == sourceCommit,
                  !request.requestedBy.isEmpty, !request.requestedAt.isEmpty, !request.authorizesApply, !launch.authorizesApply,
                  ["queued", "dispatch_unconfirmed", "dispatch_reported", "run_selected"].contains(launch.status),
                  launch.status != "queued" || (launch.claim == nil && launch.report == nil),
                  launch.status != "dispatch_unconfirmed" || (launch.claim != nil && launch.report == nil),
                  launch.status != "dispatch_reported" || launch.report != nil,
                  launch.status != "run_selected" || selectionPresent != false else { throw NornClientError.invalidResponse }
            if let claim = launch.claim {
                guard claim.schemaVersion == "norn.fleet-lifecycle-plan-launch-claim/v1", claim.operationId == operationID,
                      UUID(uuidString: claim.attemptId) != nil, !claim.claimedBy.isEmpty, !claim.claimedAt.isEmpty,
                      !claim.authorizesApply else { throw NornClientError.invalidResponse }
            }
            if let report = launch.report {
                guard let claim = launch.claim, report.schemaVersion == "norn.fleet-lifecycle-plan-launch-report/v1", report.operationId == operationID,
                      report.attemptId == claim.attemptId, report.reportedBy == claim.claimedBy, report.runId > 0, report.runId <= 9007199254740991,
                      !report.reportedAt.isEmpty, !report.independentlyVerified, !report.authorizesApply else { throw NornClientError.invalidResponse }
            }
    }

    private static func validateExecutionRequest(_ execution: NornFleetLifecycleRecord.ExecutionRequest, record: NornFleetLifecycleRecord) throws {
            let req = execution.request
            guard let plan = record.plan, let challenge = record.approvalChallenge,
                  req.schemaVersion == "norn.fleet-lifecycle-execution-request/v1", req.operationId == record.id,
                  req.targetId == record.targetId, req.action == record.action, req.planDigest == plan.digest,
                  req.challengeSha256 == challenge.bindingSha256, req.reviewRunId > 0, req.reviewRunId <= 9007199254740991,
                  !req.requestedBy.isEmpty, !req.requestedAt.isEmpty, !req.authorizesApply, !execution.authorizesApply,
                  ["queued", "dispatch_unconfirmed", "review_superseded", "withdrawn"].contains(execution.status),
                  execution.status != "queued" || (execution.reviewCurrent && execution.claim == nil),
                  execution.status != "review_superseded" || (!execution.reviewCurrent && execution.claim == nil),
                  execution.status != "dispatch_unconfirmed" || execution.claim != nil,
                  !execution.reviewCurrent || req.reviewRunId == record.approvalReviewSelection?.reviewRunId else { throw NornClientError.invalidResponse }
            guard (execution.status == "withdrawn") == (execution.withdrawal != nil) else { throw NornClientError.invalidResponse }
            if let withdrawal = execution.withdrawal {
                guard execution.claim == nil, record.effectStart == nil, record.admissionObservation == nil,
                      withdrawal.schemaVersion == "norn.fleet-lifecycle-execution-withdrawal/v1",
                      withdrawal.operationId == record.id, withdrawal.targetId == record.targetId,
                      withdrawal.challengeSha256 == req.challengeSha256, withdrawal.reviewRunId == req.reviewRunId,
                      !withdrawal.withdrawnBy.isEmpty, !withdrawal.withdrawnAt.isEmpty, !withdrawal.authorizesApply else { throw NornClientError.invalidResponse }
            }
            guard (execution.retiredClaim != nil) == (execution.withdrawal?.retiredClaimSha256 != nil) else { throw NornClientError.invalidResponse }
            if let retired = execution.retiredClaim, let digest = execution.withdrawal?.retiredClaimSha256 {
                guard execution.status == "withdrawn", record.reservationObservation == nil, record.executionDispatch == nil,
                      retired.schemaVersion == "norn.fleet-lifecycle-execution-claim/v1", retired.operationId == record.id,
                      UUID(uuidString: retired.attemptId)?.uuidString.lowercased() == retired.attemptId,
                      !retired.claimedBy.isEmpty, !retired.claimedAt.isEmpty, !retired.authorizesApply,
                      digest.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else { throw NornClientError.invalidResponse }
            }
            if let claim = execution.claim {
                guard claim.schemaVersion == "norn.fleet-lifecycle-execution-claim/v1", claim.operationId == record.id,
                      UUID(uuidString: claim.attemptId) != nil, !claim.claimedBy.isEmpty, !claim.claimedAt.isEmpty, !claim.authorizesApply else { throw NornClientError.invalidResponse }
            }
    }

    private static func validateExternalRemovalExecutionRequest(_ request: NornFleetLifecycleRecord.ExternalRemovalExecutionRequest, record: NornFleetLifecycleRecord) throws {
        guard record.action == "reconcile_external_removal", let plan = record.plan, let admission = record.admissionObservation,
              request.schemaVersion == "norn.external-removal-execution-request/v1", request.operationId == record.id,
              request.targetId == record.targetId, request.planDigest == plan.digest,
              request.bindingSha256.count == 64, request.bindingSha256.allSatisfy({ $0.isHexDigit && !$0.isUppercase }),
              request.writerGeneration == admission.writerGeneration, request.writerGeneration > 0,
              UUID(uuidString: request.writerHolder)?.uuidString.lowercased() == request.writerHolder,
              !request.requestedBy.isEmpty, !request.requestedAt.isEmpty, !request.authorizesApply else { throw NornClientError.invalidResponse }
    }

    private static func validateLifecycleEvidence(_ record: NornFleetLifecycleRecord) throws {
        if let progress = record.progress {
            guard progress.schemaVersion == "norn.fleet-lifecycle-progress/v1",
                  progress.code.range(of: "^[a-z][a-z0-9_]{0,63}$", options: .regularExpression) != nil,
                  !progress.message.isEmpty, progress.message.utf8.count <= 512, !progress.authorizesApply, !progress.releasesFence else { throw NornClientError.invalidResponse }
        }
        if let overlay = record.plan?.teardownOverlaySha256 {
            guard record.action == "teardown", overlay.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else { throw NornClientError.invalidResponse }
        }
        if let manifest = record.plan?.sourceManifestSha256 {
            guard manifest.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else { throw NornClientError.invalidResponse }
        }
        if let request = record.externalRemovalExecutionRequest {
            try validateExternalRemovalExecutionRequest(request, record: record)
            if let withdrawal = record.externalRemovalExecutionWithdrawal { try validateExternalRemovalWithdrawal(withdrawal, request: request, record: record) }
        } else if record.externalRemovalExecutionWithdrawal != nil { throw NornClientError.invalidResponse }
        if let preflight = record.externalRemovalExecutionPreflight {
            guard let request = record.externalRemovalExecutionRequest,
                  preflight.schemaVersion == "norn.external-removal-execution-preflight/v1", preflight.operationId == request.operationId,
                  preflight.targetId == request.targetId, preflight.bindingSha256 == request.bindingSha256, preflight.writerGeneration == request.writerGeneration,
                  ["authority_unconfirmed", "admission_expired", "containment_unavailable", "containment_unconfirmed", "executor_unavailable", "executor_not_ready"].contains(preflight.code),
                  !preflight.reportedBy.isEmpty, !preflight.recordedAt.isEmpty, !preflight.authorizesApply else { throw NornClientError.invalidResponse }
        }
        if let dispatch = record.externalRemovalExecutionDispatch {
            guard let request = record.externalRemovalExecutionRequest,
                  dispatch.schemaVersion == "norn.external-removal-execution-dispatch/v1", dispatch.operationId == request.operationId,
                  dispatch.targetId == request.targetId, dispatch.planDigest == request.planDigest, dispatch.bindingSha256 == request.bindingSha256,
                  dispatch.writerGeneration == request.writerGeneration, dispatch.writerHolder == request.writerHolder,
                  UUID(uuidString: dispatch.dispatchId)?.uuidString.lowercased() == dispatch.dispatchId,
                  !dispatch.recordedBy.isEmpty, !dispatch.recordedAt.isEmpty, !dispatch.deliveryConfirmed, !dispatch.authorizesApply else { throw NornClientError.invalidResponse }
        }
        if let execution = record.executionRequest { try validateExecutionRequest(execution, record: record) }
        if let diagnostic = record.terminalDiagnostic {
            guard let returned = record.executionReturned,
                  diagnostic.schemaVersion == "norn.fleet-lifecycle-terminal-diagnostic/v1", diagnostic.operationId == record.id,
                  diagnostic.targetId == record.targetId, diagnostic.attemptId == returned.attemptId,
                  diagnostic.bindingSha256 == returned.bindingSha256, diagnostic.writerGeneration == returned.writerGeneration,
                  diagnostic.code == "verification_unconfirmed", !diagnostic.reportedBy.isEmpty, !diagnostic.recordedAt.isEmpty,
                  !diagnostic.releasesFence, !diagnostic.authorizesApply else { throw NornClientError.invalidResponse }
        }
        if let returned = record.executionReturned {
            guard let dispatch = record.executionDispatch,
                  returned.schemaVersion == "norn.fleet-lifecycle-execution-returned/v1", returned.operationId == record.id,
                  returned.targetId == record.targetId, returned.attemptId == dispatch.attemptId, returned.planDigest == dispatch.planDigest,
                  returned.bindingSha256 == dispatch.bindingSha256, returned.writerGeneration == dispatch.writerGeneration,
                  returned.reportedBy == dispatch.recordedBy, !returned.recordedAt.isEmpty, !returned.scopeVerified,
                  returned.workloadReadiness == "not_checked", !returned.releasesFence, !returned.authorizesApply else { throw NornClientError.invalidResponse }
        }
        if let dispatch = record.executionDispatch {
            guard let execution = record.executionRequest, let claim = execution.claim,
                  dispatch.schemaVersion == "norn.fleet-lifecycle-execution-dispatch/v1", dispatch.operationId == record.id,
                  dispatch.targetId == record.targetId, dispatch.attemptId == claim.attemptId, dispatch.recordedBy == claim.claimedBy,
                  dispatch.planDigest == execution.request.planDigest, dispatch.bindingSha256.count == 64,
                  dispatch.bindingSha256.allSatisfy({ $0.isHexDigit && !$0.isUppercase }), dispatch.writerGeneration > 0,
                  !dispatch.recordedAt.isEmpty, !dispatch.deliveryConfirmed, !dispatch.authorizesApply else { throw NornClientError.invalidResponse }
        }
        if let preflight = record.executionPreflight {
            guard let execution = record.executionRequest,
                  preflight.schemaVersion == "norn.fleet-lifecycle-execution-preflight/v1", preflight.operationId == record.id,
                  preflight.targetId == record.targetId, preflight.challengeSha256 == execution.request.challengeSha256,
                  preflight.reviewRunId == execution.request.reviewRunId,
                  ["review_unconfirmed", "broker_unavailable", "containment_unavailable", "containment_unconfirmed", "isolation_unconfirmed", "protected_scope_unconfirmed", "executor_unavailable", "executor_not_ready", "source_unconfirmed", "state_unconfirmed", "authority_changed"].contains(preflight.code),
                  preflight.detail == nil || (preflight.code == "isolation_unconfirmed" && ["containment_unavailable", "containment_unconfirmed"].contains(preflight.detail!)) || (preflight.code == "protected_scope_unconfirmed" && ["load_balancer_vpc_unknown", "load_balancer_vpc_protected"].contains(preflight.detail!)),
                  !preflight.reportedBy.isEmpty, !preflight.recordedAt.isEmpty, !preflight.authorizesApply else { throw NornClientError.invalidResponse }
        }

        if let launch = record.planLaunch {
            try validatePlanLaunch(launch, operationID: record.id, targetID: record.targetId, action: record.action, sourceCommit: record.sourceCommit, selectionPresent: record.planSelection != nil)
        }
        if let selection = record.planSelection {
            guard selection.schemaVersion == "norn.fleet-lifecycle-plan-selection/v1", selection.operationId == record.id,
                  selection.targetId == record.targetId, selection.action == record.action, selection.sourceCommit == record.sourceCommit,
                  selection.planRunId > 0, selection.planRunId <= 9007199254740991, !selection.requestedBy.isEmpty,
                  !selection.requestedAt.isEmpty, !selection.authorizesApply else { throw NornClientError.invalidResponse }
        }
        if let verification = record.planVerification {
            guard let selection = record.planSelection else { throw NornClientError.invalidResponse }
            try validatePlanVerification(verification, operationID: record.id, targetID: record.targetId, runID: selection.planRunId)
            if verification.status == "review_recorded" && record.lifecyclePlanReview == nil { throw NornClientError.invalidResponse }
        }
        if let state = record.plan?.state, state.absent == true {
            guard record.action == "install", state.lineage.isEmpty, state.serial == 0, state.backendVersion.isEmpty, (state.snapshotSha256 ?? "").isEmpty else { throw NornClientError.invalidResponse }
        }
        if let review = record.lifecyclePlanReview {
            if let verification = record.planVerification {
                guard verification.status == "review_recorded", let claim = verification.claim,
                      claim.attemptId == review.verificationAttemptId else { throw NornClientError.invalidResponse }
            }
            guard let plan = record.plan, let selection = record.planSelection, review.planRunId == selection.planRunId, record.action != "reconcile_external_removal",
                  review.schemaVersion == "norn.fleet-lifecycle-plan-review/v1", review.reviewSha256 == plan.resourceReviewSha256,
                  review.action == record.action, review.resources.allSatisfy({ !$0.address.isEmpty && !$0.type.isEmpty && ["create", "update", "delete", "replace", "unknown"].contains($0.change) }),
                  review.outputs.allSatisfy({ !$0.name.isEmpty && ($0.sensitive ? ($0.beforeJson == nil && $0.afterJson == nil) : ($0.beforeJson != nil && ($0.afterUnknown == true ? $0.afterJson == nil : $0.afterJson != nil))) }) else { throw NornClientError.invalidResponse }
            let fields: [String: Set<String>] = [
                "digitalocean_droplet": ["backups", "image", "ipv6", "monitoring", "name", "region", "size"],
                "digitalocean_database_cluster": ["engine", "name", "node_count", "region", "size", "version"],
                "digitalocean_loadbalancer": ["algorithm", "name", "region", "size_unit"]
            ]
            func scalar(_ raw: String) -> Bool {
                guard !raw.isEmpty, raw.utf8.count <= 512, let data = raw.data(using: .utf8), let value = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return false }
                return value is NSNull || value is String || value is NSNumber
            }
            for resource in review.resources {
                let details = resource.topologyDetails ?? []
                guard details.count <= 16 else { throw NornClientError.invalidResponse }
                var previous = ""
                for detail in details {
                    guard fields[resource.type]?.contains(detail.field) == true, previous.isEmpty || previous < detail.field,
                          scalar(detail.beforeJson), detail.afterUnknown == true ? detail.afterJson == nil : detail.afterJson.map(scalar) == true else { throw NornClientError.invalidResponse }
                    previous = detail.field
                }
            }
            let databaseTypes: Set<String> = ["digitalocean_database_cluster", "digitalocean_database_db", "digitalocean_database_firewall"]
            guard review.resources.filter({ databaseTypes.contains($0.type) }).map(\.address) == review.databaseAddresses else { throw NornClientError.invalidResponse }
            let outcome = review.resources.contains(where: { $0.change == "unknown" }) || review.outputs.contains(where: { $0.afterUnknown == true }) ? "unknown" : review.resources.isEmpty && review.outputs.isEmpty ? "no_changes" : "changes"
            guard review.outcome == outcome,
                  record.action != "refresh" || review.resources.allSatisfy({ $0.change == "unknown" }),
                  record.action != "install" || review.resources.allSatisfy({ !["delete", "replace"].contains($0.change) }),
                  record.action != "teardown" || review.resources.allSatisfy({ ["delete", "unknown"].contains($0.change) }) else { throw NornClientError.invalidResponse }
        }
        for stage in record.stageRequests ?? [] {
            guard stage.request.operationId == record.id, stage.request.targetId == record.targetId,
                  ["refresh-inputs", "plan", "reserve", "approval-request", "admit"].contains(stage.request.stage),
                  !stage.request.requestedAt.isEmpty, !stage.request.authorizesApply, !stage.authorizesApply,
                  ["queued", "dispatch_unconfirmed", "evidence_unconfirmed", "evidence_recorded"].contains(stage.status) else { throw NornClientError.invalidResponse }
            if let claim = stage.claim {
                guard claim.operationId == record.id, claim.stage == stage.request.stage,
                      !claim.claimedAt.isEmpty, !claim.authorizesApply else { throw NornClientError.invalidResponse }
            }
            if let observation = stage.observation {
                guard stage.claim != nil, observation.operationId == record.id, observation.stage == stage.request.stage,
                      ["broker_auth_rejected", "broker_credential_unavailable", "broker_transport_unconfirmed", "broker_response_unconfirmed", "refresh_inputs_reported"].contains(observation.code),
                      observation.code != "refresh_inputs_reported" || stage.request.stage == "refresh-inputs",
                      !observation.recordedAt.isEmpty, !observation.authorizesApply else { throw NornClientError.invalidResponse }
            }
            if stage.request.stage == "refresh-inputs" && stage.status == "evidence_recorded" {
                guard stage.observation?.code == "refresh_inputs_reported" else { throw NornClientError.invalidResponse }
            }
            if let progress = stage.progress {
                guard stage.request.stage == "plan", stage.claim != nil, progress.schemaVersion == "norn.external-removal-stage-progress/v1",
                      progress.operationId == record.id, progress.stage == "plan", !progress.reportedBy.isEmpty,
                      !progress.recordedAt.isEmpty, !progress.authorizesApply, stage.progressRecent != nil else { throw NornClientError.invalidResponse }
            } else if stage.progressRecent == true { throw NornClientError.invalidResponse }
            if let wait = stage.waitObservation {
                guard ["admit", "refresh-inputs", "plan"].contains(stage.request.stage), wait.schemaVersion == "norn.external-removal-stage-wait/v1",
                      wait.operationId == record.id, wait.stage == stage.request.stage,
                      (["implementation_unavailable", "implementation_unconfirmed"].contains(wait.code) || (stage.request.stage == "plan" && ["broker_auth_rejected", "broker_credential_unavailable"].contains(wait.code))),
                      !wait.reportedBy.isEmpty, !wait.recordedAt.isEmpty, !wait.authorizesApply else { throw NornClientError.invalidResponse }
            }
        }
        if let review = record.planReview {
            guard record.action == "reconcile_external_removal", let plan = record.plan,
                  review.schemaVersion == "norn.external-removal-plan-review/v1", review.reviewSha256 == plan.resourceReviewSha256,
                  !review.resources.isEmpty, review.resources.allSatisfy({ !$0.address.isEmpty && !$0.type.isEmpty && !$0.id.isEmpty && $0.change == "state_forget_external_absence" }),
                  review.outputs.allSatisfy({ output in
                      !output.name.isEmpty && output.afterUnknown != true && (output.sensitive ? (output.beforeJson == nil && output.afterJson == nil) : (output.beforeJson != nil && output.afterJson != nil))
                  }) else { throw NornClientError.invalidResponse }
            let databaseTypes: Set<String> = ["digitalocean_database_cluster", "digitalocean_database_db", "digitalocean_database_firewall"]
            guard review.resources.filter({ databaseTypes.contains($0.type) }).map(\.address) == review.databaseAddresses else {
                throw NornClientError.invalidResponse
            }
        }
        if let reservation = record.reservationObservation {
            guard record.plan != nil, !reservation.authorizesApply else { throw NornClientError.invalidResponse }
            switch reservation.status {
            case "held":
                guard let observed = reservation.observedAt, !observed.isEmpty,
                      let generation = reservation.fenceGeneration, generation > 0,
                      let epoch = reservation.authorityEpoch, epoch > 0 else { throw NornClientError.invalidResponse }
            case "unconfirmed": break
            default: throw NornClientError.invalidResponse
            }
        }
        if let request = record.approvalRequest {
            guard let plan = record.plan, record.planReview != nil,
                  request.schemaVersion == "norn.external-removal-approval-request/v1",
                  request.operationId == record.id, request.binding.operationId == record.id,
                  request.binding.targetId == record.targetId, request.binding.planBinarySHA256 == plan.digest,
                  !request.binding.hostId.isEmpty, !request.binding.invocationId.isEmpty, !request.recordedAt.isEmpty,
                  request.binding.spacesWriterKeySHA256 == nil || request.binding.spacesWriterKeySHA256?.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
                  request.binding.sourceManifestSHA256 == nil || request.binding.sourceManifestSHA256?.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
                  request.approvalBindingSHA256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
                  !request.authorizesApply, request.requiresFreshVerification else { throw NornClientError.invalidResponse }
        }
        if let admission = record.admissionObservation {
            guard (record.action == "reconcile_external_removal" ? record.approvalRequest != nil : record.approvalReview != nil), !admission.recordedAt.isEmpty, !admission.journalAdmittedAt.isEmpty,
                  !admission.journalExpiresAt.isEmpty, !admission.observedAt.isEmpty, admission.writerGeneration > 0,
                  !admission.authorizesApply else { throw NornClientError.invalidResponse }
        }
        if let approval = record.approvalObservation {
            guard record.planReview != nil, !approval.recordedAt.isEmpty, !approval.expiresAt.isEmpty,
                  !approval.ownerApprovalSha256.isEmpty, !approval.githubReviewSha256.isEmpty, !approval.authorizesApply,
                  approval.githubRunUrl.range(of: "^https://github\\.com/antiartificial/norn-fleet/actions/runs/[1-9][0-9]*$", options: .regularExpression) != nil else {
                throw NornClientError.invalidResponse
            }
        }
        if let backend = record.backendObservation {
            guard record.terminalObservation != nil, !backend.recordedAt.isEmpty, !backend.journalCompletedAt.isEmpty,
                  backend.writerGeneration > 0, backend.backendFenceHeldAtObservation, !backend.receiptReleasesFence else {
                throw NornClientError.invalidResponse
            }
        }
        if let challenge = record.approvalChallenge {
            try validateApprovalChallenge(challenge, operationID:record.id)
            guard let plan=record.plan, let selection=record.planSelection, let verification=record.planVerification,
                  let claim=verification.claim, let review=record.lifecyclePlanReview, verification.status == "review_recorded", !review.resources.contains(where: { $0.change == "unknown" }),
                  challenge.binding.targetId == record.targetId, challenge.binding.action == record.action,
                  challenge.binding.sourceCommit == record.sourceCommit, challenge.binding.plan == plan,
                  challenge.binding.target.providerAccount == plan.account, challenge.binding.planRunId == selection.planRunId,
                  challenge.binding.verificationAttemptId == claim.attemptId else { throw NornClientError.invalidResponse }
        }
        if let selection=record.approvalReviewSelection {
            guard let challenge=record.approvalChallenge else {throw NornClientError.invalidResponse}
            try validateApprovalReviewSelection(selection,operationID:record.id,targetID:record.targetId,challenge:challenge.bindingSha256)
        }
        if let denial = record.approvalDenial {
            let evidence = denial.evidence
            guard let target = record.approvalChallenge?.binding.target, denial.matches(target),
                  let selection = record.approvalReviewSelection, record.phase == "planned",
                  record.approvalReview == nil, record.executionRequest == nil,
                  record.reservationObservation == nil, record.admissionObservation == nil, record.effectStart == nil,
                  denial.schemaVersion == "norn.fleet-lifecycle-approval-denial/v1",
                  denial.operationId == record.id, denial.targetId == record.targetId,
                  !denial.authorizesApply, !denial.releasesFence, evidence.decision == "deny",
                  evidence.sourceCommit == record.sourceCommit, evidence.challengeSha256 == selection.challengeSha256,
                  evidence.reviewRunId == selection.reviewRunId, evidence.requestRunId != evidence.reviewRunId,
                  (1...9007199254740991).contains(evidence.requestRunId),
                  evidence.repositoryId == 1344250967, evidence.environmentId == 24542354162, evidence.reviewerId == 3674118,
                  evidence.workflowSha256 == "95971883e5e1904ae6ed00077b279d4e8c08a881a0fbfb785f9242fe45748ad7",
                  evidence.transcriptSha256.range(of: #"^[0-9a-f]{64}\z"#, options: .regularExpression) != nil,
                  Self.lifecycleUTCInstant(evidence.observedAt) != nil, Self.lifecycleUTCInstant(denial.recordedAt) != nil
            else { throw NornClientError.invalidResponse }
        }
        if let review=record.approvalReview {
            guard let selection=record.approvalReviewSelection,review.challengeSha256==selection.challengeSha256,review.reviewRunId==selection.reviewRunId,
                  review.githubRunUrl=="https://github.com/antiartificial/norn-fleet/actions/runs/\(selection.reviewRunId)",!review.observedAt.isEmpty,!review.recordedAt.isEmpty,
                  review.requiresFreshStateVerification,!review.authorizesApply else {throw NornClientError.invalidResponse}
        }
        if let check = record.lifecycleInterruptionInspection {
            try validateInspection(check, operationID: record.id, targetID: record.targetId, lifecycleInterruption: true)
            guard record.action != "reconcile_external_removal", let admission = record.admissionObservation,
                  admission.writerGeneration == check.request.writerGeneration,
                  (check.status == "observed") == (record.lifecycleInterruptionObservation != nil) else { throw NornClientError.invalidResponse }
        } else if record.lifecycleInterruptionObservation != nil { throw NornClientError.invalidResponse }
        if let receipt = record.lifecycleInterruptionObservation {
            guard let check = record.lifecycleInterruptionInspection, let claim = check.claim, let plan = record.plan else { throw NornClientError.invalidResponse }
            let e = receipt.evidence
            guard receipt.schemaVersion == "norn.reviewed-lifecycle-interruption-observation/v1", receipt.operationId == record.id,
                  receipt.targetId == record.targetId, receipt.planDigest == plan.digest, receipt.fenceGeneration > 0, receipt.authorityEpoch > 0,
                  receipt.inspectedBy == claim.claimedBy, !receipt.recordedAt.isEmpty, !receipt.authorizesApply, !receipt.authorizesRetry,
                  !receipt.releasesFence, receipt.workloadReadiness == "not_checked", e.attemptId == check.request.attemptId,
                  e.writerGeneration == check.request.writerGeneration, e.bindingSha256.range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil,
                  (e.observedStateSha256.isEmpty && e.observedBackendVersionId.isEmpty) || (e.observedStateSha256.range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil && !e.observedBackendVersionId.isEmpty),
                  !e.writerHolder.isEmpty, !e.observedAt.isEmpty, e.targetFenceHeld, e.backendFenceHeld,
                  ["matches_authority_terminal","matches_reviewed_state","same_bytes_different_version","different_state","state_absent"].contains(e.stateRelation),
                  ["inspect_unconfirmed_start","inspect_interrupted_effect","inspect_terminal_and_journal","investigate_conflicting_records","investigate_current_state","review_held_fence_recovery"].contains(e.nextAction) else { throw NornClientError.invalidResponse }
        }
        if let check = record.interruptionInspection {
            try validateInspection(check, operationID: record.id, targetID: record.targetId, interruption: true)
            guard record.action == "reconcile_external_removal", let admission = record.admissionObservation,
                  admission.writerGeneration == check.request.writerGeneration,
                  (check.status == "observed") == (record.interruptionObservation != nil) else { throw NornClientError.invalidResponse }
        } else if record.interruptionObservation != nil { throw NornClientError.invalidResponse }
        if let receipt = record.interruptionObservation {
            guard let check = record.interruptionInspection, let claim = check.claim, let plan = record.plan else { throw NornClientError.invalidResponse }
            let e = receipt.evidence
            guard receipt.schemaVersion == "norn.external-removal-interruption-observation/v1", receipt.operationId == record.id,
                  receipt.targetId == record.targetId, receipt.planDigest == plan.digest, receipt.fenceGeneration > 0, receipt.authorityEpoch > 0,
                  receipt.inspectedBy == claim.claimedBy, !receipt.recordedAt.isEmpty, !receipt.authorizesApply, !receipt.authorizesRetry,
                  !receipt.releasesFence, !receipt.providerAbsenceEstablished, !receipt.protectedDestroyPerformed,
                  e.attemptId == check.request.attemptId, e.writerGeneration == check.request.writerGeneration,
                  e.bindingSha256.range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil,
                  e.observedStateSha256.range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil,
                  !e.writerHolder.isEmpty, !e.observedBackendVersionId.isEmpty, !e.observedAt.isEmpty, e.targetFenceHeld, e.backendFenceHeld,
                  ["matches_authority_terminal","matches_reviewed_state","same_bytes_different_version","different_state"].contains(e.stateRelation),
                  ["inspect_unconfirmed_start","inspect_interrupted_effect","inspect_terminal_and_journal","investigate_conflicting_records","investigate_current_state","review_held_fence_recovery"].contains(e.nextAction) else { throw NornClientError.invalidResponse }
        }
        if let inspection = record.inspection {
            try validateInspection(inspection, operationID: record.id, targetID: record.targetId)
            guard let backend = record.backendObservation, backend.writerGeneration == inspection.request.writerGeneration,
                  inspection.status != "observed" || record.releasePreflightObservation?.attemptId == inspection.request.attemptId else { throw NornClientError.invalidResponse }
        }
        if let preflight = record.releasePreflightObservation {
            guard let backend = record.backendObservation, UUID(uuidString: preflight.attemptId) != nil,
                  preflight.visibleWritableKeyCount.map({ (0...20000).contains($0) }) ?? true,
                  !preflight.observedAt.isEmpty, !preflight.recordedAt.isEmpty, preflight.writerGeneration == backend.writerGeneration,
                  preflight.executorIsolatedAtObservation, preflight.writerKeyAbsentAtObservation, preflight.nativeLockAbsentAtObservation,
                  preflight.backendFenceHeldAtObservation, preflight.targetFenceHeldAtObservation,
                  !preflight.credentialsRevoked, !preflight.authorizesRelease else { throw NornClientError.invalidResponse }
        }
        if let handoff = record.handoffObservation {
            guard let backend = record.backendObservation, UUID(uuidString: handoff.inspectionAttemptId) != nil,
                  UUID(uuidString: handoff.handoffAttemptId) != nil,
                  handoff.handoffIntentSha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
                  !handoff.observedAt.isEmpty, !handoff.recordedAt.isEmpty, handoff.writerGeneration == backend.writerGeneration,
                  handoff.backendFenceHeldAtObservation, !handoff.authorizesRelease, !handoff.authorizesApply else { throw NornClientError.invalidResponse }
        }
        if let observation = record.workloadObservation {
            let digestPattern = #"^[0-9a-f]{64}\z"#
            guard [record.plan?.digest, observation.planDigest, observation.postStateSha256,
                   observation.terminalEvidenceSha256, observation.contractSha256,
                   observation.observationSha256, observation.nonceSha256,
                   observation.responseSha256].allSatisfy({ $0?.range(of: digestPattern, options: .regularExpression) != nil }),
                  ["install", "change"].contains(record.action),
                  record.effectStart?.status == "scope_verified",
                  let terminal = record.scopedTerminalObservation,
                  terminal.workloadReadiness == "not_checked",
                  observation.schemaVersion == "norn.fleet-lifecycle-workload-observation/v1",
                  observation.operationId == record.id,
                  observation.targetId == record.targetId,
                  observation.planDigest == record.plan?.digest,
                  observation.postStateSha256 == terminal.postStateSha256,
                  observation.terminalEvidenceSha256 == terminal.terminalEvidenceSha256,
                  observation.applicationRequestVerified,
                  !observation.currentReadinessEstablished,
                  !observation.authorizesApply,
                  !observation.releasesFence,
                  let terminalRecordedAt = lifecycleUTCInstant(terminal.recordedAt),
                  let observedAt = lifecycleUTCInstant(observation.observedAt),
                  let recordedAt = lifecycleUTCInstant(observation.recordedAt),
                  terminalRecordedAt <= observedAt,
                  observedAt <= recordedAt,
                  recordedAt - observedAt <= .seconds(120)
            else { throw NornClientError.invalidResponse }
        }
        guard let start = record.effectStart else {
            if record.terminalObservation != nil || record.scopedTerminalObservation != nil || record.workloadObservation != nil { throw NornClientError.invalidResponse }
            return
        }
        guard !start.recordedAt.isEmpty, start.fenceGeneration > 0, start.authorityEpoch > 0 else { throw NornClientError.invalidResponse }
        switch start.status {
        case "outcome_unknown":
            guard record.terminalObservation == nil, record.scopedTerminalObservation == nil else { throw NornClientError.invalidResponse }
        case "scope_verified":
            guard record.action != "reconcile_external_removal", record.approvalReview != nil, record.admissionObservation != nil, record.terminalObservation == nil, let terminal=record.scopedTerminalObservation,
                  !terminal.recordedAt.isEmpty, !terminal.postLineage.isEmpty, !terminal.postBackendVersionId.isEmpty,
                  !terminal.postStateSha256.isEmpty, !terminal.terminalEvidenceSha256.isEmpty,
                  terminal.workloadReadiness == "not_checked", !terminal.releasesFence else { throw NornClientError.invalidResponse }
        case "poststate_verified":
            guard record.scopedTerminalObservation == nil, let terminal = record.terminalObservation, !terminal.recordedAt.isEmpty, !terminal.postLineage.isEmpty,
                  !terminal.postBackendVersionId.isEmpty, !terminal.postStateSha256.isEmpty, !terminal.terminalEvidenceSha256.isEmpty,
                  !terminal.receiptReleasesFence, !terminal.protectedDestroyPerformed else { throw NornClientError.invalidResponse }
            if terminal.postVersion != nil || terminal.firstProviderZeroSha256 != nil || terminal.secondProviderZeroSha256 != nil {
                guard let version = terminal.postVersion, version > 0,
                      let first = terminal.firstProviderZeroSha256, let second = terminal.secondProviderZeroSha256,
                      first.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
                      second.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
                      first != second else { throw NornClientError.invalidResponse }
            }
            if let report = terminal.contractReport {
                let digestPattern = #"^[0-9a-f]{64}\z"#
                guard report.status == "reported_passed", report.planJsonSha256.range(of: digestPattern, options: .regularExpression) != nil,
                      report.planJsonSha256 == record.approvalRequest?.binding.planJSONSHA256,
                      report.postStateSha256.range(of: digestPattern, options: .regularExpression) != nil,
                      report.postStateSha256 == terminal.postStateSha256, (1...256).contains(report.instanceCount) else { throw NornClientError.invalidResponse }
            }
        default: throw NornClientError.invalidResponse
        }
    }

    // Date alone rounds away sub-microsecond differences at the freshness boundary.
    private nonisolated static func lifecycleUTCInstant(_ value: String) -> Duration? {
        guard value.range(
            of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]{1,9})?Z\z"#,
            options: .regularExpression
        ) != nil else { return nil }
        let whole = String(value.prefix(19)) + "Z"
        let parser = ISO8601DateFormatter()
        guard let date = parser.date(from: whole), parser.string(from: date) == whole else { return nil }
        let digits = value.dropFirst(20).dropLast()
        guard let nanos = Int64(digits + String(repeating: "0", count: 9 - digits.count)) else { return nil }
        return .seconds(Int64(date.timeIntervalSince1970)) + .nanoseconds(nanos)
    }

	func fleetPlans() async throws -> [NornOperation] {
		let result: NornFleetPlanList = try await get("api/v1/fleet/plans")
		return result.plans
	}

    func containedLifecycleBotRequest(operation: NornFleetLifecycleRecord) async throws -> NornContainedBotRequest {
        guard Self.isContainedQualification(operation), let challenge = operation.approvalChallenge else {
            throw NornClientError.invalidResponse
        }
        let (data, truncated) = try await performBoundedData(
            path: "api/v1/fleet/lifecycle/contained/operations/\(operation.id.pathComponentEncoded)/bot-request",
            maximumBytes: 4096
        )
        guard !truncated, NornContainedBotRequest.exactShape(data),
              let value = try? JSONDecoder().decode(NornContainedBotRequest.self, from: data) else {
            throw NornClientError.invalidResponse
        }
        let safe = UInt64(9_007_199_254_740_991)
        guard value.operationId == operation.id, value.targetId == operation.targetId,
              value.challengeSha256 == challenge.bindingSha256,
              (1...safe).contains(value.requestRunId), (1...safe).contains(value.observedUnixMicros),
              value.challengeSha256.range(of: #"^[0-9a-f]{64}\z"#, options: .regularExpression) != nil,
              value.signature.range(of: #"^[0-9a-f]{128}\z"#, options: .regularExpression) != nil else {
            throw NornClientError.invalidResponse
        }
        return value
    }

    func containedLifecycleStartHistory(operation: NornFleetLifecycleRecord) async throws -> NornContainedStartHistory {
        guard Self.isApprovedContainedOperation(operation) else { throw NornClientError.invalidResponse }
        let (data, truncated) = try await performBoundedData(
            path: "api/v1/fleet/lifecycle/contained/operations/\(operation.id.pathComponentEncoded)/start-history",
            maximumBytes: 32_768
        )
        guard !truncated, NornContainedStartHistory.exactShape(data),
              let value = try? Self.decoder.decode(NornContainedStartHistory.self, from: data),
              value.matches(operation: operation) else { throw NornClientError.invalidResponse }
        return value
    }

    nonisolated static func isContainedQualification(_ operation: NornFleetLifecycleRecord) -> Bool {
        guard operation.action == "install", operation.phase == "planned", operation.approvalReviewSelection == nil, operation.approvalDenial == nil, operation.effectStart == nil,
              let challenge = operation.approvalChallenge,
              challenge.binding.operationId == operation.id, challenge.binding.targetId == operation.targetId,
              challenge.binding.action == "install", challenge.binding.target.provider == "none",
              challenge.binding.target.providerAccount == "isolated-loopback",
              challenge.binding.target.stateBackend.range(
                of: #"^contained://qualification/[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z"#,
                options: .regularExpression
              ) != nil,
              challenge.bindingSha256.range(of: #"^[0-9a-f]{64}\z"#, options: .regularExpression) != nil else { return false }
        return true
    }

    nonisolated static func isApprovedContainedOperation(_ operation: NornFleetLifecycleRecord) -> Bool {
        guard operation.action == "install", operation.approvalDenial == nil,
              let challenge = operation.approvalChallenge, let review = operation.approvalReview,
              challenge.binding.operationId == operation.id, challenge.binding.targetId == operation.targetId,
              challenge.binding.action == operation.action, challenge.binding.sourceCommit == operation.sourceCommit,
              challenge.binding.target.provider == "none",
              challenge.binding.target.providerAccount == "isolated-loopback",
              challenge.binding.target.stateBackend.range(
                of: #"^contained://qualification/[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z"#,
                options: .regularExpression
              ) != nil,
              review.challengeSha256 == challenge.bindingSha256,
              review.requiresFreshStateVerification, !review.authorizesApply else { return false }
        return true
    }

	func planFleetCapacity(pool: String, request: NornFleetPlanRequest, idempotencyKey: String) async throws -> NornOperation {
		let key = idempotencyKey.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !key.isEmpty, key.count <= 200 else { throw NornClientError.invalidIdempotencyKey }
		return try await perform(
			path: "api/v1/fleet/node-pools/\(pool.pathComponentEncoded)/plan",
			method: "POST",
			body: Self.encoder.encode(request),
			idempotencyKey: key
		)
	}

	func fleetReconciliations(planID: String) async throws -> NornFleetReconciliationList {
		let value = planID.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !value.isEmpty else { throw NornClientError.invalidResponse }
		let response: NornFleetReconciliationList = try await get("api/v1/fleet/plans/\(value.pathComponentEncoded)/reconciliations")
		guard response.schemaVersion == "norn.fleet-reconciliation/v1" else { throw NornClientError.invalidResponse }
		return response
	}

	func fleetRunnerAttempts(planID: String) async throws -> NornFleetRunnerAttemptList {
		let value = planID.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !value.isEmpty else { throw NornClientError.invalidResponse }
		return try await get("api/v1/fleet/plans/\(value.pathComponentEncoded)/attempts")
	}

	func fleetGitHubStatus() async throws -> NornFleetGitHubStatus {
		try await get("api/v1/fleet/github")
	}

	func createFleetPullRequest(planID: String) async throws -> NornOperation {
		let value = planID.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !value.isEmpty else { throw NornClientError.invalidResponse }
		return try await perform(path: "api/v1/fleet/plans/\(value.pathComponentEncoded)/github/pull-request", method: "POST", body: Data("{}".utf8))
	}

	func dispatchFleetApply(planID: String, allowDestructive: Bool) async throws -> NornOperation {
		struct Body: Encodable { let allowDestructive: Bool }
		let value = planID.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !value.isEmpty else { throw NornClientError.invalidResponse }
		return try await perform(path: "api/v1/fleet/plans/\(value.pathComponentEncoded)/github/dispatch", method: "POST", body: Self.encoder.encode(Body(allowDestructive: allowDestructive)))
	}

	func fleetResources() async throws -> [NornFleetResource] {
		var items: [NornFleetResource] = []
		var after: String?
		for _ in 0 ..< 10 {
			var components = URLComponents(url: try url(path: "api/v1/fleet/resources"), resolvingAgainstBaseURL: false)
			var query = [URLQueryItem(name: "limit", value: "100")]
			if let after { query.append(URLQueryItem(name: "after", value: after)) }
			components?.queryItems = query
			guard let endpoint = components?.url else { throw NornClientError.invalidBaseURL }
			let page: NornFleetResourceList = try await perform(url: endpoint, method: "GET")
			items += page.items
			guard let next = page.next, !next.isEmpty else { break }
			after = next
		}
		return items
	}

	/// The 200 body is the watcher's `FleetWatchDecision`. Callers re-read the resource view.
	func rescanFleetResource(name: String, idempotencyKey: String) async throws -> NornFleetWatchDecision {
		let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
		let key = idempotencyKey.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !value.isEmpty else { throw NornClientError.invalidResponse }
		guard !key.isEmpty, key.count <= 200 else { throw NornClientError.invalidIdempotencyKey }
		return try await perform(path: "api/v1/fleet/resources/\(value.pathComponentEncoded)/converge", method: "POST", idempotencyKey: key)
	}

	func approveFleetConverge(planID: String, request: NornFleetConvergeApproveRequest, idempotencyKey: String) async throws -> NornOperation {
		let value = planID.trimmingCharacters(in: .whitespacesAndNewlines)
		let key = idempotencyKey.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !value.isEmpty else { throw NornClientError.invalidResponse }
		guard !key.isEmpty, key.count <= 200 else { throw NornClientError.invalidIdempotencyKey }
		return try await perform(
			path: "api/v1/fleet/plans/\(value.pathComponentEncoded)/converge/approve",
			method: "POST",
			body: Self.encoder.encode(request),
			idempotencyKey: key
		)
	}

	func deployments() async throws -> [NornDeployment] {
        var components = URLComponents(url: try url(path: "api/v1/deployments"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "limit", value: "100")]
        guard let endpoint = components?.url else { throw NornClientError.invalidBaseURL }
        let result: NornDeploymentList = try await perform(url: endpoint, method: "GET")
		return result.deployments
	}

	func deploymentSteps(deploymentID: String) async throws -> [NornDeploymentStep] {
		let value = deploymentID.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !value.isEmpty else { throw NornClientError.invalidResponse }
		let result: NornDeploymentStepList = try await get("api/v1/deployments/\(value.pathComponentEncoded)/steps")
		return result.steps
	}

	func createApp(_ request: NornCreateAppRequest) async throws -> NornAppMutationReceipt {
		try await perform(path: "api/v1/apps", method: "POST", body: Self.encoder.encode(request))
	}

	func createLaunchReview(_ request: NornLaunchReviewRequest) async throws -> NornLaunchReview {
		let response: NornLaunchReview = try await perform(
			path: "api/v1/launch/reviews",
			method: "POST",
			body: Self.encoder.encode(request)
		)
		return try Self.validatedLaunchReview(response)
	}

	func launchHistory(inbox: Bool) async throws -> [NornLaunchSummary] {
		let path = inbox ? "api/v1/launch/inbox" : "api/v1/launch/reviews"
		let response: NornLaunchSummaryList = try await get(path)
		return try Self.validatedLaunchHistory(response.reviews, inbox: inbox)
	}

	func launchReview(id: String) async throws -> NornLaunchReview {
		let value = id.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !value.isEmpty else { throw NornClientError.invalidResponse }
		let response: NornLaunchReview = try await get("api/v1/launch/reviews/\(value.pathComponentEncoded)")
		return try Self.validatedLaunchReview(response)
	}

	func launchReviewStatus(id: String) async throws -> NornLaunchReviewStatusLookup {
		let value = id.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !value.isEmpty else { throw NornClientError.invalidResponse }
		do {
			let response: NornLaunchReviewReceipt = try await get("api/v1/launch/reviews/\(value.pathComponentEncoded)/status")
			return .receipt(try Self.validatedLaunchReceipt(response, reviewID: value))
		} catch let NornClientError.http(status, _, _) where status == 404 {
			return .missing
		}
	}

	func launchReviewRehearsal(id: String) async throws -> NornLaunchRehearsal {
		let value = id.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !value.isEmpty else { throw NornClientError.invalidResponse }
		let response: NornLaunchRehearsal = try await get("api/v1/launch/reviews/\(value.pathComponentEncoded)/rehearsals")
		return try Self.validatedLaunchRehearsal(response, reviewID: value)
	}

	func performLaunchReviewAction(
		id: String,
		request: NornLaunchReviewActionRequest,
		idempotencyKey: String
	) async throws -> NornLaunchReviewReceipt {
		let value = id.trimmingCharacters(in: .whitespacesAndNewlines)
		let key = idempotencyKey.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !value.isEmpty else { throw NornClientError.invalidResponse }
		guard !key.isEmpty, key.count <= 200 else { throw NornClientError.invalidIdempotencyKey }
		let response: NornLaunchReviewReceipt = try await perform(
			path: "api/v1/launch/reviews/\(value.pathComponentEncoded)/actions",
			method: "POST",
			body: Self.encoder.encode(request),
			idempotencyKey: key
		)
		return try Self.validatedLaunchReceipt(response, reviewID: value, digest: request.digest)
	}

	func localDeployment(reviewID: String) async throws -> NornLocalDeployment {
		guard Self.isLowerHex(reviewID, count: 32) else { throw NornClientError.invalidResponse }
		let response: NornLocalDeployment = try await localDeploymentResponse(
			path: "api/v1/launch/reviews/\(reviewID)/deployment",
			method: "GET"
		)
		return try Self.validatedLocalDeployment(response, reviewID: reviewID)
	}

	func performLocalDeployment(
		reviewID: String,
		request: NornLocalDeploymentRequest,
		idempotencyKey: String
	) async throws -> NornLocalDeployment {
		let key = idempotencyKey.trimmingCharacters(in: .whitespacesAndNewlines)
		guard Self.isLowerHex(reviewID, count: 32),
			  Self.validLocalDeploymentRequest(request) else {
			throw NornClientError.invalidResponse
		}
		guard !key.isEmpty, key.count <= 200 else { throw NornClientError.invalidIdempotencyKey }
		let response: NornLocalDeployment = try await localDeploymentResponse(
			path: "api/v1/launch/reviews/\(reviewID)/deployment",
			method: "POST",
			body: Self.encoder.encode(request),
			idempotencyKey: key
		)
		return try Self.validatedLocalDeployment(response, reviewID: reviewID, request: request)
	}

	func setAppDeployment(app: String, enabled: Bool) async throws -> NornAppMutationReceipt {
		struct Body: Encodable { let enabled: Bool }
		return try await perform(path: "api/v1/apps/\(app.pathComponentEncoded)/deployment", method: "PUT", body: Self.encoder.encode(Body(enabled: enabled)))
	}

	func releaseQualifications(app: String) async throws -> [NornReleaseQualification] {
		let value = app.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !value.isEmpty else { throw NornClientError.invalidResponse }
		let response: NornReleaseQualificationList = try await get("api/v1/apps/\(value.pathComponentEncoded)/qualifications")
		guard response.schemaVersion == "norn.release-qualifications/v2", response.qualifications.allSatisfy(\.isV2Signed) else { throw NornClientError.invalidResponse }
		return response.qualifications
	}

	func preflightRelease(app: String, request: NornReleaseActionRequest, idempotencyKey: String) async throws -> NornOperation {
		try await releaseQueue(app: app, path: "releases/preflight", body: request, idempotencyKey: idempotencyKey)
	}

	func deployRelease(app: String, request: NornReleaseActionRequest, idempotencyKey: String) async throws -> NornOperation {
		try await releaseQueue(app: app, path: "releases/deployments", body: request, idempotencyKey: idempotencyKey)
	}

	func qualifyRelease(app: String, deploymentID: String, idempotencyKey: String) async throws -> NornReleaseQualification {
		struct Body: Encodable { let deploymentID: String; enum CodingKeys: String, CodingKey { case deploymentID = "deploymentId" } }
		let value = app.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !value.isEmpty, !deploymentID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw NornClientError.invalidResponse }
		let receipt: NornReleaseQualification = try await perform(path: "api/v1/apps/\(value.pathComponentEncoded)/qualifications", method: "POST", body: Self.encoder.encode(Body(deploymentID: deploymentID)), idempotencyKey: idempotencyKey)
		guard receipt.isV2Signed else { throw NornClientError.invalidResponse }
		return receipt
	}

	func promoteRelease(app: String, request: NornReleasePromotionRequest, idempotencyKey: String) async throws -> NornOperation {
		try await releaseQueue(app: app, path: "promotions", body: request, idempotencyKey: idempotencyKey)
	}

	/// Reads the compatibility log stream without following it. It is a snapshot
	/// of the current Nomad job output, not a durable historical log archive.
	func appLogs(app: String) async throws -> String {
		let value = app.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !value.isEmpty else { throw NornClientError.invalidResponse }
		let maximumDisplayedBytes = 256 * 1_024
		let (data, isTruncated) = try await performBoundedData(
			path: "api/apps/\(value.pathComponentEncoded)/logs",
			maximumBytes: maximumDisplayedBytes
		)
		let logs = String(decoding: data, as: UTF8.self)
		return isTruncated ? "[Showing first 256 KB of app output]\n\(logs)" : logs
	}

	/// Restarts active Nomad allocations using Norn's compatibility control
	/// surface. This direct action deliberately has no durable operation receipt.
	func restartApp(app: String) async throws {
		let value = app.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !value.isEmpty else { throw NornClientError.invalidResponse }
		try await performEmpty(path: "api/apps/\(value.pathComponentEncoded)/restart", method: "POST", body: Data("{}".utf8))
	}
    /// Direct scheduler update; acceptance is not allocation convergence.
    func scaleApp(app: String, process: String, count: Int) async throws {
        guard !app.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !process.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              count >= 0 else { throw NornClientError.invalidResponse }
        struct Payload: Encodable { let group: String; let count: Int }
        try await performEmpty(path: "api/apps/\(app.pathComponentEncoded)/scale", method: "POST",
                               body: JSONEncoder().encode(Payload(group: process, count: count)))
    }

	func fetchSecretStatus(appID: String) async throws -> NornSecretStatus {
		let value = appID.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !value.isEmpty else { throw NornClientError.invalidResponse }
		return try await get("api/v1/apps/\(value.pathComponentEncoded)/secrets/status")
	}

	func updateSecrets(appID: String, values: [String: String]) async throws {
		let value = appID.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !value.isEmpty,
			  !values.isEmpty,
			  values.keys.allSatisfy(NornSecretEnvParser.isValidKey) else {
			throw NornClientError.invalidResponse
		}
		try await performEmpty(
			path: "api/v1/apps/\(value.pathComponentEncoded)/secrets",
			method: "PUT",
			body: try Self.encoder.encode(values)
		)
	}

	func deleteSecret(appID: String, key: String) async throws {
		let appValue = appID.trimmingCharacters(in: .whitespacesAndNewlines)
		let keyValue = key.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !appValue.isEmpty, NornSecretEnvParser.isValidKey(keyValue) else {
			throw NornClientError.invalidResponse
		}
		try await performEmpty(
			path: "api/v1/apps/\(appValue.pathComponentEncoded)/secrets/\(keyValue.pathComponentEncoded)",
			method: "DELETE"
		)
	}

	func appSnapshots(app: String) async throws -> [NornAppSnapshot] {
		try await get("api/v1/apps/\(app.pathComponentEncoded)/snapshots")
	}

	func queueAppOperation(_ request: NornAppOperationRequest, idempotencyKey: String) async throws -> NornOperation {
		let key = idempotencyKey.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !key.isEmpty, key.count <= 200 else { throw NornClientError.invalidIdempotencyKey }
		struct Confirmation: Encodable { let confirm = true }
		struct Retention: Encodable { let keep: Int; let confirm = true }
		struct Migration: Encodable { let ref: String; let confirm = true }
		struct Rollback: Encodable { let regions: [String]; let confirm = true }
		switch request {
		case let .snapshot(app):
			return try await queue(path: "api/v1/apps/\(app.pathComponentEncoded)/snapshots", body: EmptyRequest(), idempotencyKey: key)
		case let .pruneSnapshots(app, keep):
			return try await queue(path: "api/v1/apps/\(app.pathComponentEncoded)/snapshots/retention", body: Retention(keep: keep), idempotencyKey: key)
		case let .restoreSnapshot(app, snapshot):
			return try await queue(path: "api/v1/apps/\(app.pathComponentEncoded)/snapshots/\(snapshot.pathComponentEncoded)/restore", body: Confirmation(), idempotencyKey: key)
		case let .migrate(app, ref):
			return try await queue(path: "api/v1/apps/\(app.pathComponentEncoded)/migrations", body: Migration(ref: ref), idempotencyKey: key)
		case let .rollback(app, regions):
			return try await queue(path: "api/v1/apps/\(app.pathComponentEncoded)/rollbacks", body: Rollback(regions: regions), idempotencyKey: key)
		}
	}

    func queue(_ request: NornMaintenanceRequest, idempotencyKey: String) async throws -> NornOperation {
        let key = idempotencyKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.count <= 200 else {
            throw NornClientError.invalidIdempotencyKey
        }

        switch request {
        case let .platformPreflight(ref):
            return try await queue(
                path: "api/v1/platform/preflights",
                body: PlatformRequest(ref: ref, mode: nil, drainMode: nil),
                idempotencyKey: key
            )
        case let .platformUpgrade(ref, mode, drainMode):
            return try await queue(
                path: "api/v1/platform/upgrades",
                body: PlatformRequest(ref: ref, mode: mode, drainMode: drainMode),
                idempotencyKey: key
            )
        case let .platformRollback(sha):
            return try await queue(
                path: "api/v1/platform/rollbacks",
                body: RollbackRequest(sha: sha),
                idempotencyKey: key
            )
        case .platformSmoke:
            return try await queue(path: "api/v1/platform/smoke", body: EmptyRequest(), idempotencyKey: key)
        case .hostAssurance:
            return try await queue(path: "api/v1/host/assurances", body: EmptyRequest(), idempotencyKey: key)
        }
    }

    nonisolated func events(after cursor: Int64?) -> AsyncThrowingStream<NornControlEvent, Error> {
        AsyncThrowingStream { continuation in
            let connection = EventConnection()
            let receiveTask = Task {
                await self.receiveEvents(after: cursor, continuation: continuation, connection: connection)
            }
            continuation.onTermination = { @Sendable _ in
                connection.cancel()
                receiveTask.cancel()
            }
        }
    }

    func eventStreamInfo() async throws -> NornEventStreamInfo {
        try await get("api/v1/events/info")
    }

    private func get<Value: Decodable>(_ path: String) async throws -> Value {
        try await perform(path: path, method: "GET")
    }

	private func performBoundedData(path: String, maximumBytes: Int, method: String = "GET", body: Data? = nil, actorBinding: String? = nil, recognizeTopologyRequestNotFound: Bool = false, recognizeDraftRevisionRequestNotFound: Bool = false, query: [URLQueryItem]? = nil) async throws -> (Data, Bool) {
        var components = URLComponents(url: try url(path: path), resolvingAgainstBaseURL: false)
        components?.queryItems = query
        guard let endpoint = components?.url else { throw NornClientError.invalidBaseURL }
		var request = try await authorizedRequest(url: endpoint, method: method)
        if let body { request.httpBody = body; request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let actorBinding { request.setValue(actorBinding, forHTTPHeaderField: "X-Norn-Lifecycle-Request-Actor") }
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
		do {
			let (bytes, response) = try await session.bytes(for: request)
			guard let http = response as? HTTPURLResponse else {
				throw NornClientError.invalidResponse
			}

			var iterator = bytes.makeAsyncIterator()
			if !(200 ... 299).contains(http.statusCode) {
				var problem = Data()
				while problem.count < 64 * 1_024, let byte = try await iterator.next() {
					problem.append(byte)
				}
				if recognizeTopologyRequestNotFound && method == "GET" && http.statusCode == 404 && problem.count < 64 * 1_024 && NornFleetTopologyRequest.isNotFoundProblem(problem) { throw NornClientError.topologyRequestNotFound }
				if recognizeDraftRevisionRequestNotFound && method == "GET" && http.statusCode == 404 && problem.count < 64 * 1_024 && NornFleetDraftRevisionRequest.isNotFoundProblem(problem) { throw NornClientError.draftRevisionRequestNotFound }
				throw Self.httpError(response: http, body: problem)
			}

			var data = Data()
			data.reserveCapacity(maximumBytes)
			while data.count < maximumBytes, let byte = try await iterator.next() {
				data.append(byte)
			}
			let isTruncated = try await iterator.next() != nil
			return (data, isTruncated)
		} catch is CancellationError {
			throw CancellationError()
		} catch let error as NornClientError {
			throw error
		} catch {
			throw NornClientError.transport(message: Self.transportMessage(error))
		}
	}

    private func queue<Body: Encodable>(
        path: String,
        body: Body,
        idempotencyKey: String
    ) async throws -> NornOperation {
        try await perform(path: path, method: "POST", body: Self.encoder.encode(body), idempotencyKey: idempotencyKey)
    }

	private func releaseQueue<Body: Encodable>(app: String, path: String, body: Body, idempotencyKey: String) async throws -> NornOperation {
		let value = app.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !value.isEmpty else { throw NornClientError.invalidResponse }
		return try await queue(path: "api/v1/apps/\(value.pathComponentEncoded)/\(path)", body: body, idempotencyKey: idempotencyKey)
	}

    private func perform<Value: Decodable>(
        path: String,
        method: String,
        body: Data? = nil,
        idempotencyKey: String? = nil,
        actorBinding: String? = nil,
        targetActorBinding: String? = nil
    ) async throws -> Value {
        try await perform(
            url: url(path: path),
            method: method,
            body: body,
            idempotencyKey: idempotencyKey,
            actorBinding: actorBinding,
            targetActorBinding: targetActorBinding
        )
    }

	private func localDeploymentResponse<Value: Decodable>(
		path: String,
		method: String,
		body: Data? = nil,
		idempotencyKey: String? = nil
	) async throws -> Value {
		do {
			return try await perform(
				path: path,
				method: method,
				body: body,
				idempotencyKey: idempotencyKey
			)
		} catch let error as NornClientError {
			switch error {
			case .decoding:
				throw NornClientError.invalidResponse
			case let .http(status, _, requestID):
				let message: String?
				switch status {
				case 404:
					message = "No local deployment grant is available."
				case 409:
					message = "The local deployment is held or conflicts with current state."
				case 503:
					message = "The local deployment executor is unavailable."
				default:
					message = nil
				}
				throw NornClientError.http(status: status, message: message, requestID: requestID)
			default:
				throw error
			}
		}
	}

    private func perform<Value: Decodable>(
        url: URL,
        method: String,
        body: Data? = nil,
        idempotencyKey: String? = nil,
        actorBinding: String? = nil,
        targetActorBinding: String? = nil
    ) async throws -> Value {
        var request = try await authorizedRequest(url: url, method: method)
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let idempotencyKey {
            request.setValue(idempotencyKey, forHTTPHeaderField: "Idempotency-Key")
        }
        if let actorBinding { request.setValue(actorBinding, forHTTPHeaderField: "X-Norn-Lifecycle-Request-Actor") }
        if let targetActorBinding { request.setValue(targetActorBinding, forHTTPHeaderField: "X-Norn-Target-Registration-Actor") }
        let data = try await responseData(for: request)
        do {
            return try Self.decoder.decode(Value.self, from: data)
        } catch {
            throw NornClientError.decoding(message: String(describing: error))
        }
    }

    private func performEmpty(path: String, method: String, body: Data? = nil, idempotencyKey: String? = nil) async throws {
        var request = try await authorizedRequest(url: url(path: path), method: method)
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let idempotencyKey {
            request.setValue(idempotencyKey, forHTTPHeaderField: "Idempotency-Key")
        }
        _ = try await responseData(for: request)
    }

    private func responseData(for request: URLRequest) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw NornClientError.transport(message: Self.transportMessage(error))
        }
        guard let http = response as? HTTPURLResponse else {
            throw NornClientError.invalidResponse
        }
        guard 200 ... 299 ~= http.statusCode else {
            throw Self.httpError(response: http, body: data)
        }
        return data
    }

    private func receiveEvents(
        after cursor: Int64?,
        continuation: AsyncThrowingStream<NornControlEvent, Error>.Continuation,
        connection: EventConnection
    ) async {
        do {
            let request = try await eventRequest(after: cursor)
            let socket = session.webSocketTask(with: request)
            connection.install(socket)
            socket.resume()
            defer {
                connection.clear(socket)
                socket.cancel(with: .normalClosure, reason: nil)
            }

            while !Task.isCancelled {
                let message = try await socket.receive()
                let data: Data
                switch message {
                case let .data(value):
                    data = value
                case let .string(value):
                    guard let encoded = value.data(using: .utf8) else {
                        throw NornClientError.unsupportedWebSocketMessage
                    }
                    data = encoded
                @unknown default:
                    throw NornClientError.unsupportedWebSocketMessage
                }
                do {
                    continuation.yield(try Self.decoder.decode(NornControlEvent.self, from: data))
                } catch let error as NornClientError {
                    throw error
                } catch {
                    throw NornClientError.decoding(message: String(describing: error))
                }
            }
            continuation.finish()
        } catch is CancellationError {
            continuation.finish()
        } catch {
            // The caller retains the last event ID and can create a new stream to replay.
            continuation.finish(throwing: Self.normalizeStreamError(error))
        }
    }

    /// Internal contract seam: event authentication is verified without opening a socket.
    func eventRequest(after cursor: Int64?) async throws -> URLRequest {
        var components = URLComponents(url: try url(path: "api/v1/events"), resolvingAgainstBaseURL: false)
        if let cursor, cursor >= 0 {
            components?.queryItems = [URLQueryItem(name: "after", value: String(cursor))]
        }
        guard let endpoint = components?.url else {
            throw NornClientError.invalidBaseURL
        }
        return try await authorizedRequest(url: Self.webSocketURL(from: endpoint), method: "GET")
    }

    private func authorizedRequest(url: URL, method: String) async throws -> URLRequest {
        guard let credential = try await credentialVault.credential(for: profile.credentialID) else {
            throw NornClientError.missingCredential
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 30
        request.setValue("Bearer \(credential.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private func url(path: String) throws -> URL {
        guard !path.hasPrefix("/") else {
            throw NornClientError.invalidBaseURL
        }
        return profile.baseURL.appendingPathComponent(path)
    }

    nonisolated static func isAllowedBaseURL(_ url: URL) -> Bool {
        guard url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else {
            return false
        }
        if scheme == "https" {
            return true
        }
        guard scheme == "http" else { return false }
        return host == "localhost" || host == "127.0.0.1" || host == "::1"
    }

    nonisolated static func webSocketURL(from url: URL) -> URL {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.scheme = url.scheme?.lowercased() == "https" ? "wss" : "ws"
        return components?.url ?? url
    }

    private nonisolated static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    private nonisolated static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .nornISO8601
        return decoder
    }()

	private nonisolated static func validatedLaunchReview(_ review: NornLaunchReview) throws -> NornLaunchReview {
		guard !review.id.isEmpty,
			  !review.digest.isEmpty,
			  review.scenario.version == "norn.launch/v1",
			  let revision = review.scenario.plan.intent.revision,
			  !revision.isEmpty else {
			throw NornClientError.invalidResponse
		}
		return review
	}

	private nonisolated static func validatedLaunchHistory(
		_ reviews: [NornLaunchSummary],
		inbox: Bool
	) throws -> [NornLaunchSummary] {
		let statuses = ["draft", "pending", "approved", "rejected", "cancelled", "rehearsed", "unavailable"]
		let rehearsalStatuses = ["verified", "rolled-back", "blocked", "interrupted"]
		var reviewIDs = Set<String>()
		var previousUpdate: Date?

		guard reviews.count <= 100 else { throw NornClientError.invalidResponse }
		for review in reviews {
			guard !review.reviewId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
				  !review.app.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
				  !review.environment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
				  !review.revision.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
				  statuses.contains(review.status),
				  !inbox || review.status == "pending",
				  reviewIDs.insert(review.reviewId).inserted,
				  [review.requester, review.operationId, review.activeRevision]
					.allSatisfy({ $0.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? true }),
				  review.rehearsalStatus.map(rehearsalStatuses.contains) ?? true,
				  review.observedAt.map(validLaunchTime) ?? true else {
				throw NornClientError.invalidResponse
			}

			if let updatedAt = review.updatedAt {
				guard validLaunchTime(updatedAt),
					  let update = launchDate(updatedAt),
					  !inbox || (previousUpdate.map({ $0 >= update }) ?? true) else {
					throw NornClientError.invalidResponse
				}
				previousUpdate = update
			}
		}
		return reviews
	}

	private nonisolated static func validLaunchTime(_ value: String) -> Bool {
		launchDate(value) != nil
	}

	private nonisolated static func launchDate(_ value: String) -> Date? {
        let parser = ISO8601DateFormatter()
		if let date = parser.date(from: value) { return date }
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
		return parser.date(from: value)
    }

    private nonisolated static func validatedLaunchReceipt(
		_ receipt: NornLaunchReviewReceipt,
		reviewID: String,
		digest: String? = nil
	) throws -> NornLaunchReviewReceipt {
		guard receipt.reviewId == reviewID,
			  digest.map({ receipt.digest == $0 }) ?? !receipt.digest.isEmpty,
			  !receipt.requester.isEmpty,
			  receipt.status != .rehearsed || !(receipt.operationId ?? "").isEmpty,
			  validLaunchTime(receipt.updatedAt) else {
			throw NornClientError.invalidResponse
		}
		return receipt
	}

	private nonisolated static func validatedLaunchRehearsal(
		_ rehearsal: NornLaunchRehearsal,
		reviewID: String
	) throws -> NornLaunchRehearsal {
		guard rehearsal.reviewId == reviewID,
			  !rehearsal.operationId.isEmpty,
			  !rehearsal.revision.isEmpty,
			  (!rehearsal.activeRevision.isEmpty || rehearsal.status == .blocked || rehearsal.status == .interrupted),
			  !rehearsal.verification.status.isEmpty,
			  validLaunchTime(rehearsal.updatedAt),
			  rehearsal.observations.allSatisfy({ observation in
				  !observation.name.isEmpty
					  && !observation.revision.isEmpty
					  && validLaunchTime(observation.observedAt)
			  }) else {
			throw NornClientError.invalidResponse
		}
		return rehearsal
	}

	private nonisolated static func validLocalDeploymentRequest(_ request: NornLocalDeploymentRequest) -> Bool {
		["deploy", "recover"].contains(request.action)
			&& isSHA256(request.digest)
			&& isLowerHex(request.revision, count: 40)
			&& isSHA256(request.artifact)
			&& request.target == "local-guest"
	}

	private nonisolated static func validatedLocalDeployment(
		_ deployment: NornLocalDeployment,
		reviewID: String,
		request: NornLocalDeploymentRequest? = nil
	) throws -> NornLocalDeployment {
		let statuses = ["ready", "running", "verified", "rolled-back", "blocked", "attention", "interrupted"]
		let deployBlockingReasons = ["inventory_clock_skew", "inventory_unavailable", "admission_hold"]
		guard deployment.reviewId == reviewID,
			  isSHA256(deployment.digest),
			  isLowerHex(deployment.revision, count: 40),
			  isSHA256(deployment.artifact),
			  deployment.target == "local-guest",
			  statuses.contains(deployment.status),
			  !deployment.operationId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
			  deployment.activeRevision.isEmpty || isLowerHex(deployment.activeRevision, count: 40),
			  deployment.observedAt.isEmpty || validUTCDateTime(deployment.observedAt),
			  deployment.reason.isEmpty || isSafeReason(deployment.reason),
			  !deployBlockingReasons.contains(deployment.reason) || !deployment.canDeploy,
			  validLocalDeploymentTimeline(deployment.timeline),
			  validLocalDeploymentDiagnostics(deployment.diagnostics),
			  request.map({ deployment.digest == $0.digest
				  && deployment.revision == $0.revision
				  && deployment.artifact == $0.artifact
				  && deployment.target == $0.target }) ?? true else {
			throw NornClientError.invalidResponse
		}
		return deployment
	}

	private nonisolated static func validLocalDeploymentDiagnostics(_ diagnostics: NornLocalDeployment.Diagnostics?) -> Bool {
		guard let diagnostics else { return true }
		return ["healthy", "unhealthy", "unknown", "idle"].contains(diagnostics.health)
			&& validUTCDateTime(diagnostics.checkedAt)
			&& ["manual", "enabled", "paused", "unknown"].contains(diagnostics.repair)
			&& ["none", "verified", "rollback", "attention", "blocked", "unhealthy", "repair-paused", "unavailable"].contains(diagnostics.alert)
	}

	private nonisolated static func validLocalDeploymentTimeline(_ timeline: [NornLocalDeployment.Event]?) -> Bool {
		guard let timeline else { return true }
		let stages = ["starting", "verifying", "promoting", "verified", "rolled-back", "blocked", "attention", "interrupted"]
		guard timeline.count <= 32,
			  timeline.allSatisfy({ event in
				  isSafeOperationID(event.operationId)
					  && stages.contains(event.stage)
					  && validUTCDateTime(event.observedAt)
					  && (event.reason.isEmpty || isSafeReason(event.reason))
			  }) else { return false }
		return zip(timeline, timeline.dropFirst()).allSatisfy { newer, older in
			guard let newerDate = utcDate(newer.observedAt),
				  let olderDate = utcDate(older.observedAt) else { return false }
			return newerDate >= olderDate
		}
	}

	private nonisolated static func isSafeOperationID(_ value: String) -> Bool {
		let bytes = Array(value.utf8)
		return !bytes.isEmpty && bytes.count <= 128 && bytes.allSatisfy { byte in
			(byte >= 48 && byte <= 57)
				|| (byte >= 65 && byte <= 90)
				|| (byte >= 97 && byte <= 122)
				|| byte == 46
				|| byte == 58
				|| byte == 95
				|| byte == 45
		}
	}

	private nonisolated static func isSHA256(_ value: String) -> Bool {
		value.hasPrefix("sha256:") && isLowerHex(String(value.dropFirst(7)), count: 64)
	}

	private nonisolated static func isLowerHex(_ value: String, count: Int) -> Bool {
		value.utf8.count == count && value.utf8.allSatisfy { byte in
			(byte >= 48 && byte <= 57) || (byte >= 97 && byte <= 102)
		}
	}

	private nonisolated static func validUTCDateTime(_ value: String) -> Bool {
		utcDate(value) != nil
	}

	private nonisolated static func utcDate(_ value: String) -> Date? {
		guard value.hasSuffix("Z") else { return nil }
		let parser = ISO8601DateFormatter()
		if let date = parser.date(from: value) { return date }
		parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
		return parser.date(from: value)
	}

	private nonisolated static func isSafeReason(_ value: String) -> Bool {
		let bytes = Array(value.utf8)
		guard !bytes.isEmpty, bytes.count <= 100,
			  bytes[0] >= 97, bytes[0] <= 122,
			  let last = bytes.last,
			  (last >= 97 && last <= 122) || (last >= 48 && last <= 57) else { return false }
		return bytes.allSatisfy { byte in
			(byte >= 97 && byte <= 122)
				|| (byte >= 48 && byte <= 57)
				|| byte == 45
				|| byte == 95
		}
	}

    private nonisolated static func httpError(response: HTTPURLResponse, body: Data) -> NornClientError {
        let message = (try? decoder.decode(ErrorPayload.self, from: body))?.error
        return .http(
            status: response.statusCode,
            message: message,
            requestID: response.value(forHTTPHeaderField: "X-Request-ID")
        )
    }

    private nonisolated static func transportMessage(_ error: Error) -> String {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            switch URLError.Code(rawValue: nsError.code) {
            case .secureConnectionFailed:
                return "The secure connection failed. Check that this address and port serve HTTPS; an HTTP-only API port cannot accept HTTPS. For a private cluster, use its HTTPS endpoint or an SSH tunnel to localhost."
            case .serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .serverCertificateHasBadDate, .serverCertificateNotYetValid:
                return "The server certificate could not be verified. Use the hostname covered by its certificate and check the certificate's trust and expiry."
            default:
                break
            }
        }
        return nsError.localizedDescription.isEmpty ? "network request failed" : nsError.localizedDescription
    }

    private nonisolated static func normalizeStreamError(_ error: Error) -> NornClientError {
        if let nornError = error as? NornClientError {
            return nornError
        }
        return .transport(message: transportMessage(error))
    }
}

nonisolated private struct ErrorPayload: Decodable {
    let error: String?
}

nonisolated private struct PlatformRequest: Encodable {
    let ref: String
    let mode: String?
    let drainMode: String?
}

nonisolated private struct RollbackRequest: Encodable {
    let sha: String
}

nonisolated private struct EmptyRequest: Encodable {}

/// Allows an `AsyncThrowingStream` cancellation handler to promptly close a
/// socket even while its receive loop is suspended.
nonisolated private final class EventConnection: @unchecked Sendable {
    private let lock = NSLock()
    private var socket: URLSessionWebSocketTask?
    private var cancelled = false

    func install(_ socket: URLSessionWebSocketTask) {
        let shouldCancel = lock.withLock { () -> Bool in
            if cancelled { return true }
            self.socket = socket
            return false
        }
        if shouldCancel {
            socket.cancel(with: .goingAway, reason: nil)
        }
    }

    func clear(_ socket: URLSessionWebSocketTask) {
        lock.withLock {
            guard self.socket === socket else { return }
            self.socket = nil
        }
    }

    func cancel() {
        let socket = lock.withLock { () -> URLSessionWebSocketTask? in
            cancelled = true
            let activeSocket = self.socket
            self.socket = nil
            return activeSocket
        }
        socket?.cancel(with: .goingAway, reason: nil)
    }
}

private extension String {
    nonisolated var pathComponentEncoded: String {
        addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? self
    }
}
