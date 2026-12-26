import Foundation

enum LifecycleRouteCompatibility {
    static func hasIncompatibleRoute(features: [String], endpoints: [String: String]) -> Bool {
        let operation = "/api/v1/fleet/lifecycle/operations/{operationID}"
        let routes: [(String, String, String)] = [
            ("fleet-lifecycle-read-v1", "fleetLifecycleOperation", operation),
            ("fleet-lifecycle-topology-draft-v1", "fleetLifecycleTopologyDraft", operation + "/topology-drafts/{draftID}"),
            ("fleet-lifecycle-topology-draft-directory-v1", "fleetLifecycleTopologyDraftDirectory", operation + "/topology-draft-requests"),
            ("fleet-lifecycle-topology-draft-request-v1", "fleetLifecycleTopologyDraftRequest", operation + "/topology-draft-requests/{draftID}"),
            ("fleet-lifecycle-topology-draft-diagnostic-v1", "fleetLifecycleTopologyDraftDiagnostic", operation + "/topology-draft-requests/{draftID}/diagnostic"),
            ("fleet-lifecycle-request-v1", "fleetLifecycleRequest", "/api/v1/fleet/lifecycle/requests"),
            ("fleet-lifecycle-directory-v1", "fleetLifecycleDirectory", "/api/v1/fleet/lifecycle/operations"),
            ("fleet-target-directory-v1", "fleetTargetDirectory", "/api/v1/fleet/targets"),
            ("fleet-target-fence-v1", "fleetTargets", "/api/v1/fleet/targets"),
            ("fleet-lifecycle-request-actor-v1", "fleetLifecycleRequestActor", "/api/v1/fleet/lifecycle/request-actor"),
            ("fleet-target-registration-actor-v1", "fleetTargetRegistrationActor", "/api/v1/fleet/target-registration-actor"),
            ("fleet-external-removal-stage-requests-v1", "fleetExternalRemovalStageRequests", operation + "/external-removal-stages/{stage}"),
            ("fleet-external-removal-inspection-v1", "fleetExternalRemovalInspection", operation + "/external-removal-inspection"),
            ("fleet-external-removal-interruption-inspection-v1", "fleetExternalRemovalInterruptionInspection", operation + "/external-removal-interruption-inspection"),
            ("fleet-lifecycle-interruption-inspection-v1", "fleetLifecycleInterruptionInspection", operation + "/interruption-inspection"),
            ("fleet-lifecycle-execution-request-v1", "fleetLifecycleExecutionRequest", operation + "/execution-request"),
            ("fleet-lifecycle-execution-withdrawal-v1", "fleetLifecycleExecutionWithdrawal", operation + "/execution-request/withdraw"),
            ("fleet-lifecycle-execution-claim-retirement-v1", "fleetLifecycleExecutionClaimRetirement", operation + "/execution-request/retire-claim"),
            ("fleet-external-removal-execution-requests-v1", "fleetExternalRemovalExecutionRequest", operation + "/external-removal-execution-request"),
            ("fleet-external-removal-execution-withdrawal-v1", "fleetExternalRemovalExecutionWithdrawal", operation + "/external-removal-execution-request/withdraw"),
            ("fleet-lifecycle-approval-challenge-v1", "fleetLifecycleApprovalChallenge", operation + "/approval-challenge"),
            ("fleet-lifecycle-approval-review-v1", "fleetLifecycleApprovalReviewSelection", operation + "/approval-review-selection"),
            ("fleet-lifecycle-plan-selection-v1", "fleetLifecyclePlanSelection", operation + "/plan-selection"),
            ("fleet-lifecycle-plan-launch-v1", "fleetLifecyclePlanLaunch", operation + "/plan-launch"),
            ("fleet-lifecycle-plan-verification-v1", "fleetLifecyclePlanVerification", operation + "/plan-verification"),
            ("fleet-lifecycle-plan-verification-retry-v1", "fleetLifecyclePlanVerificationRetry", operation + "/plan-verification/retry")
        ]
        return routes.contains { feature, endpoint, path in
            features.contains(feature) && endpoints[endpoint] != path
        }
    }

}

struct LifecycleSetupGate {
    enum Activity { case selection, registration, request }
    private(set) var active: Activity?

    mutating func begin(_ activity: Activity) -> Bool {
        guard active == nil else { return false }
        active = activity
        return true
    }

    mutating func finish(_ activity: Activity) {
        if active == activity { active = nil }
    }
}

enum LifecycleRequestActorBinding {
    static func canRetry(_ binding: String?, supported: Bool) -> Bool {
        guard let binding else { return !supported }
        return supported && NornFleetLifecycleRequestActor.isValidBinding(binding)
    }
}

struct LifecyclePendingRequest: Codable, Equatable {
    let authority: String
    let request: NornFleetLifecycleRequest
    let key: String
    let actorBinding: String?

    var isValid: Bool {
        guard let components = URLComponents(string: authority),
              ["http", "https"].contains(components.scheme ?? ""),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.percentEncodedQuery == nil, components.fragment == nil,
              request.targetId.utf8.count == 68,
              request.targetId.range(of: "^tgt_[0-9a-f]{64}$", options: .regularExpression) != nil,
              request.sourceCommit.utf8.count == 40,
              request.sourceCommit.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil,
              ["install", "change", "refresh", "teardown", "reconcile_external_removal"].contains(request.action),
              let uuid = UUID(uuidString: key), uuid.uuidString.lowercased() == key,
              actorBinding.map(NornFleetLifecycleRequestActor.isValidBinding) ?? true else { return false }
        return true
    }

    static func decodeStored(_ raw: String) -> Self? {
        guard raw.utf8.count <= 4096, let data = raw.data(using: .utf8),
              let value = try? JSONDecoder().decode(Self.self, from: data), value.isValid else { return nil }
        return value
    }
}

struct LifecyclePendingTargetRegistration: Codable, Equatable {
    let authority: String
    let request: NornFleetTargetRegistration
    let key: String
    let actorBinding: String?

    var isValid: Bool {
        guard let components = URLComponents(string: authority),
              ["http", "https"].contains(components.scheme ?? ""), let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil, components.percentEncodedQuery == nil, components.fragment == nil,
              request.aliases.count == 1,
              NornFleetTargetRegistration.make(account: request.providerAccount, backend: request.stateBackend, alias: request.aliases[0]) == request,
              let uuid = UUID(uuidString: key), uuid.uuidString.lowercased() == key,
              actorBinding.map(NornFleetLifecycleRequestActor.isValidBinding) ?? true else { return false }
        return true
    }

    static func decodeStored(_ raw: String) -> Self? {
        guard raw.utf8.count <= 4096, let data = raw.data(using: .utf8),
              let value = try? JSONDecoder().decode(Self.self, from: data), value.isValid else { return nil }
        return value
    }
}

enum LifecyclePendingResponseFence {
    static func permits<Context: Equatable, Pending: Equatable>(issued: Context, current: Context?, original: Pending, retained: Pending?) -> Bool {
        current == issued && retained == original
    }
}

/// A saved profile can be edited to point to a different authority without
/// changing its UUID. A reader must not carry state across that boundary.
struct LifecycleReaderIdentity: Hashable {
    let profileID: UUID
    let authority: String
}

struct LifecyclePendingInspection: Codable, Equatable {
    let authority: String
    let operation: String
    let attempt: String
    let replaces: String

    static func decodeStored(_ raw: String) throws -> Self? {
        guard !raw.isEmpty else { return nil }
        guard raw.utf8.count <= 8192, let data = raw.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              Set(object.keys) == Set(["authority", "operation", "attempt", "replaces"]),
              let pending = try? JSONDecoder().decode(Self.self, from: data),
              !pending.authority.isEmpty,
              UUID(uuidString: pending.operation)?.uuidString.lowercased() == pending.operation,
              UUID(uuidString: pending.attempt)?.uuidString.lowercased() == pending.attempt,
              (pending.replaces.isEmpty || UUID(uuidString: pending.replaces)?.uuidString.lowercased() == pending.replaces),
              pending.attempt != pending.replaces else { throw NornClientError.invalidResponse }
        return pending
    }
}

struct LifecycleUnconfirmedRequest: Codable, Hashable {
    enum Kind: String, Codable { case planLaunch, execution, externalExecution }
    let authority: String
    let operation: String
    let kind: Kind

    static func decodeStored(_ raw: String) throws -> Set<Self> {
        guard !raw.isEmpty else { return [] }
        guard raw.utf8.count <= 65536, let data = raw.data(using: .utf8),
              let objects = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]],
              objects.count <= 128,
              objects.allSatisfy({ Set($0.keys) == Set(["authority", "operation", "kind"]) }),
              let values = try? JSONDecoder().decode([Self].self, from: data),
              values.allSatisfy({ !$0.authority.isEmpty && $0.authority.utf8.count <= 2048 &&
                  UUID(uuidString: $0.operation)?.uuidString.lowercased() == $0.operation }),
              Set(values).count == values.count else { throw NornClientError.invalidResponse }
        return Set(values)
    }

    static func encodeStored(_ values: Set<Self>) throws -> String {
        guard values.count <= 128 else { throw NornClientError.invalidResponse }
        if values.isEmpty { return "" }
        let ordered = values.sorted { ($0.authority, $0.operation, $0.kind.rawValue) < ($1.authority, $1.operation, $1.kind.rawValue) }
        let data = try JSONEncoder().encode(ordered)
        guard let raw = String(data: data, encoding: .utf8), try decodeStored(raw) == values else { throw NornClientError.invalidResponse }
        return raw
    }
}

struct LifecyclePendingStage: Hashable {
    let operationID: String
    let stage: String

    func isConfirmed(operationID: String, stages: [String]) -> Bool {
        self.operationID == operationID && stages.contains(stage)
    }
}

struct LifecyclePendingRun: Hashable {
    let operationID: String
    let runID: UInt64

    func isConfirmed(operationID: String, runID: UInt64?) -> Bool {
        self.operationID == operationID && self.runID == runID
    }
}

struct LifecycleStoredPlanSelection: Codable, Equatable {
    let authority: String
    let operation: String
    let runID: UInt64

    static func decodeStored(_ raw: String) throws -> Self? {
        guard !raw.isEmpty else { return nil }
        guard raw.utf8.count <= 8192, let data = raw.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              Set(object.keys) == Set(["authority", "operation", "runID"]),
              let pending = try? JSONDecoder().decode(Self.self, from: data),
              !pending.authority.isEmpty, pending.authority.utf8.count <= 2048,
              UUID(uuidString: pending.operation)?.uuidString.lowercased() == pending.operation,
              pending.runID > 0, pending.runID <= 9007199254740991 else { throw NornClientError.invalidResponse }
        return pending
    }

    func encoded() throws -> String {
        let data = try JSONEncoder().encode(self)
        guard let raw = String(data: data, encoding: .utf8), try Self.decodeStored(raw) == self else {
            throw NornClientError.invalidResponse
        }
        return raw
    }

    func isConfirmed(authority: String, operation: String, runID: UInt64?) -> Bool {
        self.authority == authority && self.operation == operation && self.runID == runID
    }
}

struct LifecyclePendingVerification: Hashable {
    let operationID: String
    let runID: UInt64
    let previousAttemptID: String?

    func isConfirmed(operationID: String, runID: UInt64?, previousAttemptID: String?) -> Bool {
        guard self.operationID == operationID, self.runID == runID else { return false }
        guard let expected = self.previousAttemptID else { return true }
        return expected == previousAttemptID
    }
}

struct LifecycleStoredVerification: Codable, Equatable {
    let authority: String
    let operation: String
    let runID: UInt64
    let previousAttemptID: String

    static func decodeStored(_ raw: String) throws -> Self? {
        guard !raw.isEmpty else { return nil }
        guard raw.utf8.count <= 8192, let data = raw.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              Set(object.keys) == Set(["authority", "operation", "runID", "previousAttemptID"]),
              let value = try? JSONDecoder().decode(Self.self, from: data),
              !value.authority.isEmpty, value.authority.utf8.count <= 2048,
              UUID(uuidString: value.operation)?.uuidString.lowercased() == value.operation,
              value.runID > 0, value.runID <= 9007199254740991,
              (value.previousAttemptID.isEmpty || UUID(uuidString: value.previousAttemptID)?.uuidString.lowercased() == value.previousAttemptID)
        else { throw NornClientError.invalidResponse }
        return value
    }

    func encoded() throws -> String {
        let data = try JSONEncoder().encode(self)
        guard let raw = String(data: data, encoding: .utf8), try Self.decodeStored(raw) == self else { throw NornClientError.invalidResponse }
        return raw
    }

    func isConfirmed(authority: String, operation: String, runID: UInt64?, previousAttemptID: String?) -> Bool {
        self.authority == authority && self.operation == operation && self.runID == runID &&
            (self.previousAttemptID.isEmpty || self.previousAttemptID == previousAttemptID)
    }
}

struct LifecyclePendingReview: Hashable {
    let operationID: String
    let challenge: String
    let runID: UInt64
    let replacesRunID: UInt64

    func isConfirmed(operationID: String, challenge: String?, runID: UInt64?, replacesRunID: UInt64?) -> Bool {
        self.operationID == operationID && self.challenge == challenge && self.runID == runID && self.replacesRunID == replacesRunID
    }
}

struct LifecycleStoredReview: Codable, Equatable {
    let authority: String
    let operation: String
    let challenge: String
    let runID: UInt64
    let replacesRunID: UInt64

    static func decodeStored(_ raw: String) throws -> Self? {
        guard !raw.isEmpty else { return nil }
        guard raw.utf8.count <= 8192, let data = raw.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              Set(object.keys) == Set(["authority", "operation", "challenge", "runID", "replacesRunID"]),
              let value = try? JSONDecoder().decode(Self.self, from: data),
              !value.authority.isEmpty, value.authority.utf8.count <= 2048,
              UUID(uuidString: value.operation)?.uuidString.lowercased() == value.operation,
              value.challenge.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
              value.runID > 0, value.runID <= 9007199254740991,
              value.replacesRunID <= 9007199254740991, value.replacesRunID != value.runID
        else { throw NornClientError.invalidResponse }
        return value
    }

    func encoded() throws -> String {
        let data = try JSONEncoder().encode(self)
        guard let raw = String(data: data, encoding: .utf8), try Self.decodeStored(raw) == self else { throw NornClientError.invalidResponse }
        return raw
    }

    func isConfirmed(authority: String, operation: String, challenge: String?, runID: UInt64?, replacesRunID: UInt64?) -> Bool {
        self.authority == authority && self.operation == operation && self.challenge == challenge &&
            self.runID == runID && self.replacesRunID == replacesRunID
    }
}

enum LifecycleAttemptReadback: Equatable {
    case unconfirmed, confirmed, superseded

    static func assess(attempt: String, replaces: String, current: String?) -> Self {
        func canonical(_ value: String) -> Bool { UUID(uuidString: value)?.uuidString.lowercased() == value }
        guard canonical(attempt), (replaces.isEmpty || canonical(replaces)), attempt != replaces,
              let current, canonical(current) else { return .unconfirmed }
        if current == attempt { return .confirmed }
        return current == replaces ? .unconfirmed : .superseded
    }
}

enum LifecycleActionEligibility {
    static func canSubmit(operationID: String, selectedID: String, loading: Bool, unavailable: Bool) -> Bool {
        !operationID.isEmpty && operationID == selectedID && !loading && !unavailable
    }
}

enum LifecyclePreflightPresentation {
    static func description(for code: String) -> String {
        let descriptions = ["review_unconfirmed":"the reviewed approval could not be verified", "broker_unavailable":"the admission listener could not be reached", "containment_unavailable":"the verifier reported that continuous writer and credential-issuer containment is unavailable", "containment_unconfirmed":"the controller could not confirm whether the containment implementation is available", "isolation_unconfirmed":"executor identity and writer isolation could not be confirmed", "load_balancer_vpc_unknown":"the verifier reported a load balancer VPC association was unknown or missing; inspect the reviewed plan and its source", "load_balancer_vpc_protected":"the verifier reported a load balancer association with a protected VPC; inspect the reviewed plan and management scope", "protected_scope_unconfirmed":"protected management resources could not be verified against the plan; inspect management-scope evidence and the plan's VPC and tag associations; the cause was not reported", "executor_unavailable":"executor readiness could not be confirmed; check the executor listener and its readiness checks", "executor_not_ready":"the executor reported it was not ready; check its runtime and containment readiness", "source_unconfirmed":"the protected source could not be verified", "state_unconfirmed":"the reviewed state could not be verified", "authority_changed":"the authority or registered target could not be confirmed against the controller configuration, or changed during the check"]
        return descriptions[code] ?? "the check could not be verified"
    }
}

enum LifecycleInterruptionPresentation {
    static func conflict(terminal: Bool, journalStart: Bool) -> Bool { terminal && !journalStart }

    static func records(terminal: Bool, journalStart: Bool, consistent: Bool) -> String {
        if conflict(terminal: terminal, journalStart: journalStart) { return "conflict: terminal recorded without a journal start" }
        return consistent ? "were consistent" : "conflicted"
    }

    static func next(terminal: Bool, journalStart: Bool, recorded: String, state: String) -> String {
        let action = conflict(terminal: terminal, journalStart: journalStart) ? "investigate_conflicting_records" :
            (recorded == "inspect_unconfirmed_start" && state != "matches_reviewed_state" ? "investigate_current_state" : recorded)
        switch action {
        case "inspect_unconfirmed_start": return "inspect the authority and execution journal for a possible start"
        case "inspect_interrupted_effect": return "inspect the execution journal, executor and current state before recovery"
        case "inspect_terminal_and_journal": return "compare terminal evidence with the execution journal"
        case "review_held_fence_recovery": return "review terminal evidence and held fences using the recovery procedure"
        case "investigate_current_state": return "investigate current state and version against the reviewed plan and terminal evidence"
        case "investigate_conflicting_records": return "investigate conflicting records by comparing authority and journal evidence"
        default: return "inspect the operation and journal; recorded guidance is unrecognized"
        }
    }
}

enum LifecycleManualPlanTarget {
    static func isWorkStaging(_ target: NornFleetRegisteredTarget?, targetID: String) -> Bool {
        guard let target else { return false }
        return target.targetId == targetID && target.provider == "digitalocean" &&
            target.providerAccount == "17f40050233d1cd4962b44050e82a0dd01f8dff7" &&
            target.stateBackend == "s3://norn-work-fleet-state/staging/nyc3/terraform.tfstate"
    }

    static func isWorkStagingReview(_ binding: NornFleetLifecycleRecord.ApprovalChallenge.Binding, targetID: String) -> Bool {
        binding.targetId == targetID && binding.target.provider == "digitalocean" &&
            binding.target.providerAccount == "17f40050233d1cd4962b44050e82a0dd01f8dff7" &&
            binding.target.stateBackend == "s3://norn-work-fleet-state/staging/nyc3/terraform.tfstate" &&
            binding.sourceCommit.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil
    }

    static func isWorkStagingExternalReview(_ binding: NornFleetLifecycleRecord.ApprovalRequest.Binding, targetID: String, account: String?, source: String) -> Bool {
        binding.targetId == targetID && binding.accountId == "17f40050233d1cd4962b44050e82a0dd01f8dff7" && account == binding.accountId &&
            binding.backend == "norn-work-fleet-state/staging/nyc3/terraform.tfstate" &&
            binding.stateBackendURI == "s3://norn-work-fleet-state/staging/nyc3/terraform.tfstate" &&
            binding.sourceCommit == source && source.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil
    }
}

/// Only the most recently started read may update the displayed operation.
@MainActor
final class LifecycleReadGate {
    private var latest: UUID?

    func invalidate() {
        latest = nil
    }

    func perform<Value>(
        _ read: () async throws -> Value,
        deliver: (Result<Value, Error>) -> Void
    ) async {
        let request = UUID()
        latest = request
        let result: Result<Value, Error>
        do { result = .success(try await read()) }
        catch { result = .failure(error) }
        guard !Task.isCancelled, latest == request else { return }
        deliver(result)
    }
}
