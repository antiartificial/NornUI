import Foundation

nonisolated struct NornContainedStartHistory: Decodable, Sendable {
    static let schema = "norn.contained-lifecycle-start-history/v1"

    nonisolated struct Binding: Decodable, Sendable, Equatable {
        let operationId, targetId, backend, stateBackend, sourceCommit, planDigest, challengeSha256: String
        let reviewRunId: UInt64
        let fenceGeneration, authorityEpoch: Int64
    }

    nonisolated struct Attempt: Decodable, Sendable, Equatable {
        let binding: Binding
        let invocationId, executorId: String
        let gatewayGeneration: Int64
        let gatewayHolder, preflightSha256, gatewaySha256: String
        let expiresAt: Date
    }

    nonisolated struct Grant: Decodable, Sendable, Equatable {
        let targetId, operationId: String
        let generation: Int64
        let holder, grantSha256: String
    }

    nonisolated struct Snapshot: Decodable, Sendable, Equatable {
        let grant: Grant
        let revision: Int64
        let admittedAt, expiresAt, observedAt, startedAt: Date
    }

    nonisolated struct Phase: Decodable, Sendable {
        let gateway: Snapshot
        let grantSha256, schemaVersion: String
        let attempt: Attempt
        let bindingSha256: String
        let recordedAt: Date
        let authorizesApply, releasesFence: Bool
    }

    let schemaVersion, operationId: String
    let admission: Phase
    let start, observed: Phase?
    let authorizesApply, releasesFence: Bool

    static func exactShape(_ data: Data) -> Bool {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              keys(root, equal: ["schemaVersion", "operationId", "admission", "start", "observed", "authorizesApply", "releasesFence"], optional: ["start", "observed"]),
              let admission = root["admission"] as? [String: Any], phaseShape(admission) else { return false }
        if let start = root["start"] { guard let value = start as? [String: Any], phaseShape(value) else { return false } }
        if let observed = root["observed"] { guard let value = observed as? [String: Any], phaseShape(value) else { return false } }
        return true
    }

    func matches(operation: NornFleetLifecycleRecord, now: Date = Date()) -> Bool {
        guard schemaVersion == Self.schema, operationId == operation.id,
              !authorizesApply, !releasesFence, observed == nil || start != nil else { return false }
        let phases = [admission, start, observed].compactMap { $0 }
        guard phases.map(\.schemaVersion) == Array(["norn.contained-lifecycle-admission/v1", "norn.contained-lifecycle-start/v1", "norn.contained-lifecycle-start-observation/v1"].prefix(phases.count)),
              let expected = phases.first?.attempt.binding,
              let expectedBindingSHA256 = phases.first?.bindingSha256,
              expected.operationId == operation.id, expected.targetId == operation.targetId,
              expected.sourceCommit == operation.sourceCommit,
              expected.stateBackend == operation.approvalChallenge?.binding.target.stateBackend,
              expected.backend == "contained://" + operation.targetId,
              expected.planDigest == operation.approvalChallenge?.binding.plan.digest,
              expected.fenceGeneration > 0, expected.authorityEpoch > 0,
              expected.challengeSha256 == operation.approvalChallenge?.bindingSha256,
              expected.reviewRunId == operation.approvalReview?.reviewRunId else { return false }
        return phases.allSatisfy { phase in
            let attempt = phase.attempt
            let grant = phase.gateway.grant
            return !phase.authorizesApply && !phase.releasesFence && attempt == admission.attempt &&
                phase.grantSha256 == admission.grantSha256 && phase.gateway.revision == 0 &&
                phase.gateway.admittedAt == admission.gateway.admittedAt &&
                phase.gateway.expiresAt == admission.gateway.expiresAt &&
                phase.bindingSha256 == expectedBindingSHA256 && phase.grantSha256 == grant.grantSha256 &&
                grant.operationId == operation.id && grant.targetId == operation.targetId &&
                grant.generation == attempt.gatewayGeneration && grant.holder == attempt.gatewayHolder &&
                phase.gateway.expiresAt >= attempt.expiresAt && phase.recordedAt < attempt.expiresAt && phase.recordedAt <= now &&
                [phase.bindingSha256, phase.grantSha256, attempt.preflightSha256, attempt.gatewaySha256, grant.grantSha256]
                    .allSatisfy(Self.isSHA256)
        }
    }

    private static func isSHA256(_ value: String) -> Bool {
        value.range(of: #"^[0-9a-f]{64}\z"#, options: .regularExpression) != nil
    }

    private static func keys(_ value: [String: Any], equal required: Set<String>, optional: Set<String> = []) -> Bool {
        let actual = Set(value.keys)
        return actual.subtracting(optional) == required.subtracting(optional) && actual.isSubset(of: required)
    }

    private static func phaseShape(_ value: [String: Any]) -> Bool {
        guard keys(value, equal: ["gateway", "grantSha256", "schemaVersion", "attempt", "bindingSha256", "recordedAt", "authorizesApply", "releasesFence"]),
              let gateway = value["gateway"] as? [String: Any],
              keys(gateway, equal: ["grant", "revision", "admittedAt", "expiresAt", "observedAt", "startedAt"]),
              let grant = gateway["grant"] as? [String: Any],
              keys(grant, equal: ["targetId", "operationId", "generation", "holder", "grantSha256"]),
              let attempt = value["attempt"] as? [String: Any],
              keys(attempt, equal: ["binding", "invocationId", "executorId", "gatewayGeneration", "gatewayHolder", "preflightSha256", "gatewaySha256", "expiresAt"]),
              let binding = attempt["binding"] as? [String: Any] else { return false }
        return keys(binding, equal: ["operationId", "targetId", "backend", "stateBackend", "sourceCommit", "planDigest", "challengeSha256", "reviewRunId", "fenceGeneration", "authorityEpoch"])
    }
}

nonisolated struct NornContainedBotRequest: Decodable, Sendable, Equatable {
    let operationId: String
    let targetId: String
    let challengeSha256: String
    let requestRunId: UInt64
    let observedUnixMicros: UInt64
    let signature: String

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case operationId, targetId, challengeSha256, requestRunId, observedUnixMicros, signature
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard Set(container.allKeys) == Set(CodingKeys.allCases) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Exact bot request fields required"))
        }
        operationId = try container.decode(String.self, forKey: .operationId)
        targetId = try container.decode(String.self, forKey: .targetId)
        challengeSha256 = try container.decode(String.self, forKey: .challengeSha256)
        requestRunId = try container.decode(UInt64.self, forKey: .requestRunId)
        observedUnixMicros = try container.decode(UInt64.self, forKey: .observedUnixMicros)
        signature = try container.decode(String.self, forKey: .signature)
    }

    static func exactShape(_ data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return Set(object.keys) == Set(CodingKeys.allCases.map(\.rawValue))
    }
}

nonisolated protocol NornClientProtocol: Sendable {
    func capabilities() async throws -> NornCapabilities
    func hostMetricsHistory(range: NornHistoryRange) async throws -> NornHostHistoryPage
    func hostMetrics() async throws -> NornHostMetrics
    func resourceSuggestions() async throws -> [NornResourceSuggestion]
    func health() async throws -> NornHealth
	func hostStatus() async throws -> NornHostStatus
    func serviceManifest() async throws -> NornServiceManifest
	func apps() async throws -> [NornAppStatus]
    func operations(activeOnly: Bool, limit: Int) async throws -> [NornOperation]
    func operation(id: String) async throws -> NornOperation
    func auditMutations(limit: Int) async throws -> [MutationAuditEvent]
    func beaconEvents(limit: Int) async throws -> [NornBeaconEvent]
    func releases() async throws -> NornReleaseList
	func rotateCredential() async throws -> NornIssuedToken
	func revokeCredential() async throws
	func fleetInventory() async throws -> NornFleetInventory
	func fleetTargetDirectory(cursor: String) async throws -> NornFleetTargetDirectory
	func fleetRegisteredTarget(id: String) async throws -> NornFleetRegisteredTarget
	func fleetLifecycleDirectory(cursor: String) async throws -> NornFleetLifecycleDirectory
	func fleetLifecycleControllerPoll() async throws -> NornFleetControllerPoll
	func fleetDraftRevisionPoll() async throws -> NornFleetDraftRevisionPoll
	func fleetLifecycleOperation(id: String) async throws -> NornFleetLifecycleRecord
	func containedLifecycleStartHistory(operation: NornFleetLifecycleRecord) async throws -> NornContainedStartHistory
	func containedLifecycleBotRequest(operation: NornFleetLifecycleRecord) async throws -> NornContainedBotRequest
	func fleetTopologyDirectory(operation: NornFleetLifecycleRecord, cursor: String) async throws -> NornFleetTopologyDirectory
	func fleetTopologyRequest(operation: NornFleetLifecycleRecord, draftID: String) async throws -> NornFleetTopologyRequest
	func requestFleetTopologyDraft(operation: NornFleetLifecycleRecord, draftID: String, change: NornFleetTopologyRequestChange, actorBinding: String) async throws -> NornFleetTopologyRequest
	func fleetTopologyDiagnostic(operation: NornFleetLifecycleRecord, draftID: String) async throws -> NornFleetTopologyDiagnostic
	func fleetTopologyDraft(operation: NornFleetLifecycleRecord, draftID: String) async throws -> NornFleetTopologyDraft
	func fleetDraftRevision(operation: NornFleetLifecycleRecord, draft: NornFleetTopologyDraft, successorID: String) async throws -> NornFleetDraftRevision
	func fleetDraftRevisionRequest(operation: NornFleetLifecycleRecord, draft: NornFleetTopologyDraft, successorID: String) async throws -> NornFleetDraftRevisionRequest
	func requestFleetDraftRevision(operation: NornFleetLifecycleRecord, draft: NornFleetTopologyDraft, successorID: String, expectedCommit: String, actorBinding: String) async throws -> NornFleetDraftRevisionRequest
	func requestFleetMarker(operation: String, candidate: String) async throws -> NornFleetMarkerRequest
	func fleetMarkerRequest(operation: String, candidate: String) async throws -> NornFleetMarkerRequest
	func fleetMarkerReview(request: NornFleetMarkerRequest) async throws -> NornFleetMarkerReview
	func fleetMarkerChallenge(review: NornFleetMarkerReview, create: Bool) async throws -> NornFleetMarkerChallenge
	func selectFleetMarkerReview(challenge: NornFleetMarkerChallenge, run: UInt64, replaces: UInt64) async throws -> NornFleetMarkerReviewSelection
	func fleetMarkerSelection(challenge: NornFleetMarkerChallenge) async throws -> NornFleetMarkerReviewSelection
	func fleetMarkerApproval(challenge: NornFleetMarkerChallenge, selection: NornFleetMarkerReviewSelection) async throws -> NornFleetMarkerApprovalObservation
	func registerFleetLifecycleTarget(_ request: NornFleetTargetRegistration, idempotencyKey: String) async throws -> NornFleetRegisteredTarget
	func fleetTargetRegistrationActor() async throws -> NornFleetTargetRegistrationActor
	func registerFleetLifecycleTarget(_ request: NornFleetTargetRegistration, idempotencyKey: String, actorBinding: String?) async throws -> NornFleetRegisteredTarget
	func requestFleetLifecycle(_ request: NornFleetLifecycleRequest, idempotencyKey: String) async throws -> NornFleetLifecycleRecord
	func fleetLifecycleRequestActor() async throws -> NornFleetLifecycleRequestActor
	func requestFleetLifecycle(_ request: NornFleetLifecycleRequest, idempotencyKey: String, actorBinding: String?) async throws -> NornFleetLifecycleRecord
	func selectLifecycleApprovalReview(operationID:String,challenge:String,runID:UInt64,replacesID:UInt64) async throws -> NornFleetLifecycleRecord.ApprovalReviewSelection
	func requestLifecycleApprovalChallenge(operationID: String) async throws -> NornFleetLifecycleRecord.ApprovalChallenge
	func requestExternalRemovalInspection(operationID: String, attemptID: String, replacesID: String) async throws -> NornFleetLifecycleRecord.Inspection
	func requestExternalRemovalInterruptionInspection(operationID: String, attemptID: String, replacesID: String) async throws -> NornFleetLifecycleRecord.Inspection
	func requestLifecycleInterruptionInspection(operationID: String, attemptID: String, replacesID: String) async throws -> NornFleetLifecycleRecord.Inspection
	func requestExternalRemovalStage(operationID: String, stage: String) async throws -> NornFleetLifecycleRecord.Stage
	func selectLifecyclePlan(operationID: String, runID: UInt64) async throws -> NornFleetLifecycleRecord.PlanSelection
	func requestLifecycleExecution(operation: NornFleetLifecycleRecord) async throws -> NornFleetLifecycleRecord.ExecutionRequest
	func withdrawLifecycleExecution(operation: NornFleetLifecycleRecord) async throws -> NornFleetLifecycleRecord.ExecutionRequest
	func retireLifecycleExecutionClaim(operation: NornFleetLifecycleRecord) async throws -> NornFleetLifecycleRecord.ExecutionRequest
	func requestExternalRemovalExecution(operation: NornFleetLifecycleRecord) async throws -> NornFleetLifecycleRecord.ExternalRemovalExecutionRequest
	func withdrawExternalRemovalExecution(operation: NornFleetLifecycleRecord) async throws -> NornFleetLifecycleRecord.ExternalRemovalExecutionWithdrawal
	func requestLifecyclePlanLaunch(operationID: String) async throws -> NornFleetLifecycleRecord.PlanLaunch
	func requestLifecyclePlanVerification(operationID: String, runID: UInt64) async throws -> NornFleetLifecycleRecord.PlanVerification
	func retryLifecyclePlanVerification(operationID: String, runID: UInt64, attemptID: String) async throws -> NornFleetLifecycleRecord.PlanVerification
	func fleetPlans() async throws -> [NornOperation]
	func planFleetCapacity(pool: String, request: NornFleetPlanRequest, idempotencyKey: String) async throws -> NornOperation
	func fleetReconciliations(planID: String) async throws -> NornFleetReconciliationList
	func fleetRunnerAttempts(planID: String) async throws -> NornFleetRunnerAttemptList
	func fleetGitHubStatus() async throws -> NornFleetGitHubStatus
	func createFleetPullRequest(planID: String) async throws -> NornOperation
	func dispatchFleetApply(planID: String, allowDestructive: Bool) async throws -> NornOperation
	func fleetResources() async throws -> [NornFleetResource]
	func rescanFleetResource(name: String, idempotencyKey: String) async throws -> NornFleetWatchDecision
	func approveFleetConverge(planID: String, request: NornFleetConvergeApproveRequest, idempotencyKey: String) async throws -> NornOperation
	func deployments() async throws -> [NornDeployment]
	func deploymentSteps(deploymentID: String) async throws -> [NornDeploymentStep]
	func createApp(_ request: NornCreateAppRequest) async throws -> NornAppMutationReceipt
	func createLaunchReview(_ request: NornLaunchReviewRequest) async throws -> NornLaunchReview
	func launchHistory(inbox: Bool) async throws -> [NornLaunchSummary]
	func launchReview(id: String) async throws -> NornLaunchReview
	func launchReviewStatus(id: String) async throws -> NornLaunchReviewStatusLookup
	func launchReviewRehearsal(id: String) async throws -> NornLaunchRehearsal
	func performLaunchReviewAction(id: String, request: NornLaunchReviewActionRequest, idempotencyKey: String) async throws -> NornLaunchReviewReceipt
	func localDeployment(reviewID: String) async throws -> NornLocalDeployment
	func performLocalDeployment(reviewID: String, request: NornLocalDeploymentRequest, idempotencyKey: String) async throws -> NornLocalDeployment
	func setAppDeployment(app: String, enabled: Bool) async throws -> NornAppMutationReceipt
	func releaseQualifications(app: String) async throws -> [NornReleaseQualification]
	func preflightRelease(app: String, request: NornReleaseActionRequest, idempotencyKey: String) async throws -> NornOperation
	func deployRelease(app: String, request: NornReleaseActionRequest, idempotencyKey: String) async throws -> NornOperation
	func qualifyRelease(app: String, deploymentID: String, idempotencyKey: String) async throws -> NornReleaseQualification
	func promoteRelease(app: String, request: NornReleasePromotionRequest, idempotencyKey: String) async throws -> NornOperation
	/// Compatibility runtime observability. This is intentionally separate from
	/// durable app operations because the server streams the current Nomad logs.
	func appLogs(app: String) async throws -> String
	/// Compatibility runtime control. Restarts active Nomad allocations directly
	/// and does not create a durable operation receipt.
	func restartApp(app: String) async throws
    func scaleApp(app: String, process: String, count: Int) async throws
	func fetchSecretStatus(appID: String) async throws -> NornSecretStatus
	func updateSecrets(appID: String, values: [String: String]) async throws
	func deleteSecret(appID: String, key: String) async throws
	func appSnapshots(app: String) async throws -> [NornAppSnapshot]
	func queueAppOperation(_ request: NornAppOperationRequest, idempotencyKey: String) async throws -> NornOperation
    func queue(_ request: NornMaintenanceRequest, idempotencyKey: String) async throws -> NornOperation
    func eventStreamInfo() async throws -> NornEventStreamInfo
    func events(after cursor: Int64?) -> AsyncThrowingStream<NornControlEvent, Error>
}

extension NornClientProtocol {
    func hostMetricsHistory(range: NornHistoryRange) async throws -> NornHostHistoryPage { throw NornClientError.invalidResponse }
	func resourceSuggestions() async throws -> [NornResourceSuggestion] { [] }
	func rotateCredential() async throws -> NornIssuedToken { throw NornClientError.invalidResponse }
	func revokeCredential() async throws { throw NornClientError.invalidResponse }
	func hostStatus() async throws -> NornHostStatus { throw NornClientError.invalidResponse }
	func apps() async throws -> [NornAppStatus] { [] }
	func fleetInventory() async throws -> NornFleetInventory { .unconfigured }
	func fleetTargetDirectory(cursor: String) async throws -> NornFleetTargetDirectory { throw NornClientError.invalidResponse }
	func fleetRegisteredTarget(id: String) async throws -> NornFleetRegisteredTarget { throw NornClientError.invalidResponse }
	func fleetLifecycleDirectory(cursor: String) async throws -> NornFleetLifecycleDirectory { throw NornClientError.invalidResponse }
	func fleetLifecycleControllerPoll() async throws -> NornFleetControllerPoll { throw NornClientError.invalidResponse }
	func fleetDraftRevisionPoll() async throws -> NornFleetDraftRevisionPoll { throw NornClientError.invalidResponse }
	func fleetLifecycleOperation(id: String) async throws -> NornFleetLifecycleRecord { throw NornClientError.invalidResponse }
	func containedLifecycleStartHistory(operation: NornFleetLifecycleRecord) async throws -> NornContainedStartHistory { throw NornClientError.invalidResponse }
	func containedLifecycleBotRequest(operation: NornFleetLifecycleRecord) async throws -> NornContainedBotRequest { throw NornClientError.invalidResponse }
	func fleetTopologyDirectory(operation: NornFleetLifecycleRecord, cursor: String) async throws -> NornFleetTopologyDirectory { throw NornClientError.invalidResponse }
	func fleetTopologyRequest(operation: NornFleetLifecycleRecord, draftID: String) async throws -> NornFleetTopologyRequest { throw NornClientError.invalidResponse }
	func requestFleetTopologyDraft(operation: NornFleetLifecycleRecord, draftID: String, change: NornFleetTopologyRequestChange, actorBinding: String) async throws -> NornFleetTopologyRequest { throw NornClientError.invalidResponse }
	func fleetTopologyDiagnostic(operation: NornFleetLifecycleRecord, draftID: String) async throws -> NornFleetTopologyDiagnostic { throw NornClientError.invalidResponse }
	func fleetTopologyDraft(operation: NornFleetLifecycleRecord, draftID: String) async throws -> NornFleetTopologyDraft { throw NornClientError.invalidResponse }
	func fleetDraftRevision(operation: NornFleetLifecycleRecord, draft: NornFleetTopologyDraft, successorID: String) async throws -> NornFleetDraftRevision { throw NornClientError.invalidResponse }
	func fleetDraftRevisionRequest(operation: NornFleetLifecycleRecord, draft: NornFleetTopologyDraft, successorID: String) async throws -> NornFleetDraftRevisionRequest { throw NornClientError.invalidResponse }
	func requestFleetDraftRevision(operation: NornFleetLifecycleRecord, draft: NornFleetTopologyDraft, successorID: String, expectedCommit: String, actorBinding: String) async throws -> NornFleetDraftRevisionRequest { throw NornClientError.invalidResponse }
	func requestFleetMarker(operation: String, candidate: String) async throws -> NornFleetMarkerRequest { throw NornClientError.invalidResponse }
	func fleetMarkerRequest(operation: String, candidate: String) async throws -> NornFleetMarkerRequest { throw NornClientError.invalidResponse }
	func fleetMarkerReview(request: NornFleetMarkerRequest) async throws -> NornFleetMarkerReview { throw NornClientError.invalidResponse }
	func fleetMarkerChallenge(review: NornFleetMarkerReview, create: Bool) async throws -> NornFleetMarkerChallenge { throw NornClientError.invalidResponse }
	func selectFleetMarkerReview(challenge: NornFleetMarkerChallenge, run: UInt64, replaces: UInt64) async throws -> NornFleetMarkerReviewSelection { throw NornClientError.invalidResponse }
	func fleetMarkerSelection(challenge: NornFleetMarkerChallenge) async throws -> NornFleetMarkerReviewSelection { throw NornClientError.invalidResponse }
	func fleetMarkerApproval(challenge: NornFleetMarkerChallenge, selection: NornFleetMarkerReviewSelection) async throws -> NornFleetMarkerApprovalObservation { throw NornClientError.invalidResponse }
	func registerFleetLifecycleTarget(_ request: NornFleetTargetRegistration, idempotencyKey: String) async throws -> NornFleetRegisteredTarget { throw NornClientError.invalidResponse }
	func fleetTargetRegistrationActor() async throws -> NornFleetTargetRegistrationActor { throw NornClientError.invalidResponse }
	func registerFleetLifecycleTarget(_ request: NornFleetTargetRegistration, idempotencyKey: String, actorBinding: String?) async throws -> NornFleetRegisteredTarget {
		guard actorBinding == nil else { throw NornClientError.invalidResponse }
		return try await registerFleetLifecycleTarget(request, idempotencyKey: idempotencyKey)
	}
	func requestFleetLifecycle(_ request: NornFleetLifecycleRequest, idempotencyKey: String) async throws -> NornFleetLifecycleRecord { throw NornClientError.invalidResponse }
	func fleetLifecycleRequestActor() async throws -> NornFleetLifecycleRequestActor { throw NornClientError.invalidResponse }
	func requestFleetLifecycle(_ request: NornFleetLifecycleRequest, idempotencyKey: String, actorBinding: String?) async throws -> NornFleetLifecycleRecord {
		guard actorBinding == nil else { throw NornClientError.invalidResponse }
		return try await requestFleetLifecycle(request, idempotencyKey: idempotencyKey)
	}
	func selectLifecycleApprovalReview(operationID:String,challenge:String,runID:UInt64,replacesID:UInt64) async throws -> NornFleetLifecycleRecord.ApprovalReviewSelection { throw NornClientError.invalidResponse }
	func requestLifecycleApprovalChallenge(operationID: String) async throws -> NornFleetLifecycleRecord.ApprovalChallenge { throw NornClientError.invalidResponse }
	func requestExternalRemovalInspection(operationID: String, attemptID: String, replacesID: String) async throws -> NornFleetLifecycleRecord.Inspection { throw NornClientError.invalidResponse }
	func requestExternalRemovalInterruptionInspection(operationID: String, attemptID: String, replacesID: String) async throws -> NornFleetLifecycleRecord.Inspection { throw NornClientError.invalidResponse }
	func requestLifecycleInterruptionInspection(operationID: String, attemptID: String, replacesID: String) async throws -> NornFleetLifecycleRecord.Inspection { throw NornClientError.invalidResponse }
	func requestExternalRemovalStage(operationID: String, stage: String) async throws -> NornFleetLifecycleRecord.Stage { throw NornClientError.invalidResponse }
	func selectLifecyclePlan(operationID: String, runID: UInt64) async throws -> NornFleetLifecycleRecord.PlanSelection { throw NornClientError.invalidResponse }
	func requestLifecycleExecution(operation: NornFleetLifecycleRecord) async throws -> NornFleetLifecycleRecord.ExecutionRequest { throw NornClientError.invalidResponse }
	func withdrawLifecycleExecution(operation: NornFleetLifecycleRecord) async throws -> NornFleetLifecycleRecord.ExecutionRequest { throw NornClientError.invalidResponse }
	func retireLifecycleExecutionClaim(operation: NornFleetLifecycleRecord) async throws -> NornFleetLifecycleRecord.ExecutionRequest { throw NornClientError.invalidResponse }
	func requestExternalRemovalExecution(operation: NornFleetLifecycleRecord) async throws -> NornFleetLifecycleRecord.ExternalRemovalExecutionRequest { throw NornClientError.invalidResponse }
	func withdrawExternalRemovalExecution(operation: NornFleetLifecycleRecord) async throws -> NornFleetLifecycleRecord.ExternalRemovalExecutionWithdrawal { throw NornClientError.invalidResponse }
	func requestLifecyclePlanLaunch(operationID: String) async throws -> NornFleetLifecycleRecord.PlanLaunch { throw NornClientError.invalidResponse }
	func requestLifecyclePlanVerification(operationID: String, runID: UInt64) async throws -> NornFleetLifecycleRecord.PlanVerification { throw NornClientError.invalidResponse }
	func retryLifecyclePlanVerification(operationID: String, runID: UInt64, attemptID: String) async throws -> NornFleetLifecycleRecord.PlanVerification { throw NornClientError.invalidResponse }
	func fleetPlans() async throws -> [NornOperation] { [] }
	func planFleetCapacity(pool: String, request: NornFleetPlanRequest, idempotencyKey: String) async throws -> NornOperation { throw NornClientError.invalidResponse }
	func fleetReconciliations(planID: String) async throws -> NornFleetReconciliationList {
		.init(schemaVersion: "norn.fleet-reconciliation/v1", planID: planID, reconciliations: [], count: 0)
	}
	func fleetRunnerAttempts(planID: String) async throws -> NornFleetRunnerAttemptList {
		.init(schemaVersion: "norn.fleet-runner-attempt/v1", planID: planID, attempts: [], count: 0, serverTime: .now)
	}
	func fleetGitHubStatus() async throws -> NornFleetGitHubStatus { .unconfigured }
	func createFleetPullRequest(planID: String) async throws -> NornOperation { throw NornClientError.invalidResponse }
	func dispatchFleetApply(planID: String, allowDestructive: Bool) async throws -> NornOperation { throw NornClientError.invalidResponse }
	func fleetResources() async throws -> [NornFleetResource] { [] }
	func rescanFleetResource(name: String, idempotencyKey: String) async throws -> NornFleetWatchDecision { throw NornClientError.invalidResponse }
	func approveFleetConverge(planID: String, request: NornFleetConvergeApproveRequest, idempotencyKey: String) async throws -> NornOperation { throw NornClientError.invalidResponse }
	func deployments() async throws -> [NornDeployment] { [] }
	func deploymentSteps(deploymentID: String) async throws -> [NornDeploymentStep] { [] }
	func createApp(_ request: NornCreateAppRequest) async throws -> NornAppMutationReceipt { throw NornClientError.invalidResponse }
	func createLaunchReview(_ request: NornLaunchReviewRequest) async throws -> NornLaunchReview { throw NornClientError.invalidResponse }
	func launchHistory(inbox: Bool) async throws -> [NornLaunchSummary] { [] }
	func launchReview(id: String) async throws -> NornLaunchReview { throw NornClientError.invalidResponse }
	func launchReviewStatus(id: String) async throws -> NornLaunchReviewStatusLookup { throw NornClientError.invalidResponse }
	func launchReviewRehearsal(id: String) async throws -> NornLaunchRehearsal { throw NornClientError.invalidResponse }
	func performLaunchReviewAction(id: String, request: NornLaunchReviewActionRequest, idempotencyKey: String) async throws -> NornLaunchReviewReceipt { throw NornClientError.invalidResponse }
	func localDeployment(reviewID: String) async throws -> NornLocalDeployment { throw NornClientError.invalidResponse }
	func performLocalDeployment(reviewID: String, request: NornLocalDeploymentRequest, idempotencyKey: String) async throws -> NornLocalDeployment { throw NornClientError.invalidResponse }
	func setAppDeployment(app: String, enabled: Bool) async throws -> NornAppMutationReceipt { throw NornClientError.invalidResponse }
	func releaseQualifications(app: String) async throws -> [NornReleaseQualification] { [] }
	func preflightRelease(app: String, request: NornReleaseActionRequest, idempotencyKey: String) async throws -> NornOperation { throw NornClientError.invalidResponse }
	func deployRelease(app: String, request: NornReleaseActionRequest, idempotencyKey: String) async throws -> NornOperation { throw NornClientError.invalidResponse }
	func qualifyRelease(app: String, deploymentID: String, idempotencyKey: String) async throws -> NornReleaseQualification { throw NornClientError.invalidResponse }
	func promoteRelease(app: String, request: NornReleasePromotionRequest, idempotencyKey: String) async throws -> NornOperation { throw NornClientError.invalidResponse }
	func appLogs(app: String) async throws -> String { throw NornClientError.invalidResponse }
	func restartApp(app: String) async throws { throw NornClientError.invalidResponse }
    func scaleApp(app: String, process: String, count: Int) async throws { throw NornClientError.invalidResponse }
	func fetchSecretStatus(appID: String) async throws -> NornSecretStatus { throw NornClientError.invalidResponse }
	func updateSecrets(appID: String, values: [String: String]) async throws { throw NornClientError.invalidResponse }
	func deleteSecret(appID: String, key: String) async throws { throw NornClientError.invalidResponse }
	func appSnapshots(app: String) async throws -> [NornAppSnapshot] { [] }
	func queueAppOperation(_ request: NornAppOperationRequest, idempotencyKey: String) async throws -> NornOperation { throw NornClientError.invalidResponse }
	func eventStreamInfo() async throws -> NornEventStreamInfo { throw NornClientError.invalidResponse }
	func auditMutations(limit: Int) async throws -> [MutationAuditEvent] { [] }
	func beaconEvents(limit: Int) async throws -> [NornBeaconEvent] { [] }
}
