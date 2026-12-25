import Foundation

nonisolated struct NornFleetControllerPoll: Decodable, Sendable {
    nonisolated struct Report: Decodable, Sendable {
        let schemaVersion: String
        let status: String
        let reportedBy: String
        let recordedAt: String
        let authorizesApply: Bool
    }
    let report: Report?
    let recency: String
    let readiness: String
    let authorizesApply: Bool

    enum CodingKeys: String, CodingKey { case report, recency, readiness, authorizesApply }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard container.contains(.report) else { throw DecodingError.keyNotFound(CodingKeys.report, .init(codingPath: decoder.codingPath, debugDescription: "Report field required")) }
        report = try container.decodeIfPresent(Report.self, forKey: .report)
        recency = try container.decode(String.self, forKey: .recency)
        readiness = try container.decode(String.self, forKey: .readiness)
        authorizesApply = try container.decode(Bool.self, forKey: .authorizesApply)
    }
}

nonisolated struct NornFleetTargetRegistration: Codable, Equatable, Sendable {
    let provider: String
    let providerAccount: String
    let stateBackend: String
    let aliases: [String]

    static func make(account: String, backend: String, alias: String) -> Self? {
        let account = account.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let alias = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !account.isEmpty, alias.range(of: "^(cluster|environment):\\S+$", options: .regularExpression) != nil,
              var url = URLComponents(string: backend.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "s3", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return nil }
        url.scheme = "s3"; url.host = host.lowercased()
        if url.percentEncodedPath.hasSuffix("/") { url.percentEncodedPath.removeLast() }
        guard let backend = url.string else { return nil }
        return Self(provider: "digitalocean", providerAccount: account, stateBackend: backend, aliases: [alias])
    }
}

nonisolated struct NornFleetTargetRegistrationActor: Decodable, Sendable {
    let schemaVersion: String
    let actorSha256: String
    let authorizesApply: Bool
}

nonisolated struct NornFleetRegisteredTarget: Decodable, Sendable {
    let targetId: String
    let provider: String
    let providerAccount: String
    let stateBackend: String
    let aliases: [String]
}

nonisolated struct NornFleetTargetDirectory: Decodable, Sendable {
    nonisolated struct Entry: Decodable, Identifiable, Sendable {
        let targetId: String
        let provider: String
        let providerAccount: String
        let stateBackend: String
        let aliases: [String]
        let createdAt: String
        var id: String { targetId }
    }
    let schemaVersion: String
    let items: [Entry]
    let nextCursor: String
}

nonisolated struct NornFleetLifecycleRequest: Codable, Equatable, Sendable {
    let targetId: String
    let action: String
    let sourceCommit: String
}

nonisolated struct NornFleetLifecycleRequestActor: Decodable, Sendable {
    let schemaVersion: String
    let actorSha256: String
    let authorizesApply: Bool

    static func isValidBinding(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

nonisolated struct NornFleetLifecycleRecord: Decodable, Sendable {
    nonisolated struct Progress: Decodable, Sendable {
        let schemaVersion: String; let code: String; let message: String; let authorizesApply: Bool; let releasesFence: Bool
    }
    nonisolated struct Stage: Decodable, Sendable {
        nonisolated struct Request: Decodable, Sendable {
            let operationId: String
            let targetId: String
            let stage: String
            let requestedAt: String
            let authorizesApply: Bool
        }
        nonisolated struct Claim: Decodable, Sendable {
            let operationId: String
            let stage: String
            let claimedAt: String
            let authorizesApply: Bool
        }
        nonisolated struct Observation: Decodable, Sendable {
            let operationId: String
            let stage: String
            let code: String
            let recordedAt: String
            let authorizesApply: Bool
        }
        nonisolated struct WaitObservation: Decodable, Sendable {
            let schemaVersion: String
            let operationId: String
            let stage: String
            let code: String
            let reportedBy: String
            let recordedAt: String
            let authorizesApply: Bool
        }
        nonisolated struct Progress: Decodable, Sendable {
            let schemaVersion: String
            let operationId: String
            let stage: String
            let reportedBy: String
            let recordedAt: String
            let authorizesApply: Bool
        }
        let request: Request
        let claim: Claim?
        let observation: Observation?
        let waitObservation: WaitObservation?
        let progress: Progress?
        let progressRecent: Bool?
        let status: String
        let authorizesApply: Bool
    }
    nonisolated struct EffectStart: Decodable, Sendable {
        let status: String
        let recordedAt: String
        let fenceGeneration: Int64
        let authorityEpoch: Int64
        let preflightSha256: String
    }
    nonisolated struct TerminalObservation: Decodable, Sendable {
        nonisolated struct ContractReport: Decodable, Sendable {
            let status: String
            let planJsonSha256: String
            let postStateSha256: String
            let instanceCount: Int
        }
        let recordedAt: String
        let postLineage: String
        let postSerial: UInt64
        let postVersion: Int?
        let postBackendVersionId: String
        let postStateSha256: String
        let firstProviderZeroSha256: String?
        let secondProviderZeroSha256: String?
        let terminalEvidenceSha256: String
        let receiptReleasesFence: Bool
        let protectedDestroyPerformed: Bool
        let contractReport: ContractReport?
    }
    nonisolated struct ScopedTerminalObservation: Decodable, Sendable {
        let recordedAt: String
        let postLineage: String
        let postSerial: UInt64
        let postBackendVersionId: String
        let postStateSha256: String
        let terminalEvidenceSha256: String
        let workloadReadiness: String
        let releasesFence: Bool
    }
    nonisolated struct ReservationObservation: Decodable, Sendable {
        let status: String
        let observedAt: String?
        let fenceGeneration: Int64?
        let authorityEpoch: Int64?
        let authorizesApply: Bool
    }
    nonisolated struct ApprovalObservation: Decodable, Sendable {
        let recordedAt: String
        let expiresAt: String
        let githubRunUrl: String
        let ownerApprovalSha256: String
        let githubReviewSha256: String
        let expired: Bool
        let authorizesApply: Bool
    }
    nonisolated struct ApprovalRequest: Decodable, Sendable {
        nonisolated struct Binding: Decodable, Sendable {
            let operationId: String
            let targetId: String
            let accountId: String?
            let backend: String?
            let stateBackendURI: String?
            let sourceCommit: String?
            let planBinarySHA256: String
            let planJSONSHA256: String?
            let hostId: String
            let invocationId: String
            let spacesWriterKeySHA256: String?
            let sourceManifestSHA256: String?
        }
        let schemaVersion: String
        let operationId: String
        let binding: Binding
        let approvalBindingSHA256: String
        let recordedAt: String
        let authorizesApply: Bool
        let requiresFreshVerification: Bool
    }
    nonisolated struct AdmissionObservation: Decodable, Sendable {
        let recordedAt: String
        let journalAdmittedAt: String
        let journalExpiresAt: String
        let observedAt: String
        let writerGeneration: Int64
        let backendFenceHeldAtObservation: Bool
        let expired: Bool
        let authorizesApply: Bool
    }
    nonisolated struct InterruptionObservation: Decodable, Sendable {
        nonisolated struct Evidence: Decodable, Sendable {
            let attemptId: String; let bindingSha256: String; let writerGeneration: Int64; let writerHolder: String
            let authorityStartObserved: Bool; let journalStartObserved: Bool; let authorityTerminalObserved: Bool; let journalCompletionObserved: Bool
            let observationsConsistent: Bool; let stateRelation: String; let observedStateSha256: String; let observedBackendVersionId: String
            let nextAction: String; let targetFenceHeld: Bool; let backendFenceHeld: Bool; let observedAt: String
        }
        let schemaVersion: String; let operationId: String; let targetId: String; let fenceGeneration: Int64; let authorityEpoch: Int64
        let planDigest: String; let inspectedBy: String; let evidence: Evidence; let recordedAt: String
        let authorizesApply: Bool; let authorizesRetry: Bool; let releasesFence: Bool; let providerAbsenceEstablished: Bool; let protectedDestroyPerformed: Bool
    }
    nonisolated struct LifecycleInterruptionObservation: Decodable, Sendable {
        let schemaVersion: String; let operationId: String; let targetId: String; let fenceGeneration: Int64; let authorityEpoch: Int64
        let planDigest: String; let inspectedBy: String; let evidence: InterruptionObservation.Evidence; let recordedAt: String
        let authorizesApply: Bool; let authorizesRetry: Bool; let releasesFence: Bool; let workloadReadiness: String
    }
    nonisolated struct Inspection: Decodable, Sendable {
        nonisolated struct Request: Decodable, Sendable {
            let schemaVersion: String; let operationId: String; let targetId: String; let attemptId: String
            let replacesAttemptId: String; let writerGeneration: Int64; let requestedBy: String; let requestedAt: String; let authorizesRelease: Bool
        }
        nonisolated struct Claim: Decodable, Sendable {
            let schemaVersion: String; let operationId: String; let attemptId: String; let claimedBy: String; let claimedAt: String; let authorizesRelease: Bool
        }
        nonisolated struct Failure: Decodable, Sendable {
            let operationId: String; let attemptId: String; let code: String; let reportedBy: String; let recordedAt: String; let authorizesRelease: Bool
        }
        let request: Request; let claim: Claim?; let failure: Failure?; let status: String; let authorizesRelease: Bool
    }
    nonisolated struct ReleasePreflightObservation: Decodable, Sendable {
        let visibleWritableKeyCount: Int?
        let attemptId: String
        let observedAt: String
        let recordedAt: String
        let writerGeneration: Int64
        let executorIsolatedAtObservation: Bool
        let writerKeyAbsentAtObservation: Bool
        let nativeLockAbsentAtObservation: Bool
        let backendFenceHeldAtObservation: Bool
        let targetFenceHeldAtObservation: Bool
        let credentialsRevoked: Bool
        let authorizesRelease: Bool
    }
    nonisolated struct HandoffObservation: Decodable, Sendable {
        let inspectionAttemptId: String
        let handoffAttemptId: String
        let handoffIntentSha256: String
        let observedAt: String
        let recordedAt: String
        let writerGeneration: Int64
        let backendFenceHeldAtObservation: Bool
        let authorizesRelease: Bool
        let authorizesApply: Bool
    }
    nonisolated struct BackendObservation: Decodable, Sendable {
        let recordedAt: String
        let journalCompletedAt: String
        let writerGeneration: Int64
        let backendFenceHeldAtObservation: Bool
        let receiptReleasesFence: Bool
    }
    nonisolated struct PlanReview: Decodable, Sendable {
        nonisolated struct Resource: Decodable, Sendable {
            let address: String
            let type: String
            let id: String
            let change: String
        }
        nonisolated struct Output: Decodable, Sendable {
            let name: String
            let sensitive: Bool
            let beforeJson: String?
            let afterJson: String?
            let afterUnknown: Bool?
        }
        let schemaVersion: String
        let reviewSha256: String
        let resources: [Resource]
        let outputs: [Output]
        let databaseAddresses: [String]
    }
    nonisolated struct LifecyclePlanReview: Decodable, Sendable {
        nonisolated struct Resource: Decodable, Sendable {
            nonisolated struct TopologyDetail: Decodable, Sendable {
                let field: String
                let beforeJson: String
                let afterJson: String?
                let afterUnknown: Bool?
            }
            let address: String
            let type: String
            let change: String
            let beforeId: String?
            let afterId: String?
            let topologyDetails: [TopologyDetail]?
        }
        let schemaVersion: String
        let reviewSha256: String
        let action: String
        let planRunId: UInt64
        let verificationAttemptId: String?
        let outcome: String
        let resources: [Resource]
        let outputs: [PlanReview.Output]
        let databaseAddresses: [String]
    }
    nonisolated struct PlanSelection: Decodable, Sendable {
        let schemaVersion: String
        let operationId: String
        let targetId: String
        let action: String
        let sourceCommit: String
        let planRunId: UInt64
        let requestedBy: String
        let requestedAt: String
        let authorizesApply: Bool
    }
    nonisolated struct PlanLaunch: Decodable, Sendable {
        nonisolated struct Request: Decodable, Sendable {
            let schemaVersion: String; let operationId: String; let targetId: String; let action: String; let sourceCommit: String
            let requestedBy: String; let requestedAt: String; let authorizesApply: Bool
        }
        nonisolated struct Claim: Decodable, Sendable {
            let schemaVersion: String; let operationId: String; let attemptId: String
            let claimedBy: String; let claimedAt: String; let authorizesApply: Bool
        }
        nonisolated struct Report: Decodable, Sendable {
            let schemaVersion: String; let operationId: String; let attemptId: String; let runId: UInt64
            let reportedBy: String; let reportedAt: String; let independentlyVerified: Bool; let authorizesApply: Bool
        }
        let request: Request; let claim: Claim?; let report: Report?; let status: String; let authorizesApply: Bool
    }
    nonisolated struct PlanVerification: Decodable, Sendable {
        nonisolated struct Request: Decodable, Sendable {
            let schemaVersion: String; let operationId: String; let targetId: String; let planRunId: UInt64
            let requestedBy: String; let requestedAt: String; let authorizesApply: Bool
        }
        nonisolated struct Claim: Decodable, Sendable {
            let schemaVersion: String; let operationId: String; let planRunId: UInt64
            let attemptId: String?; let generation: UInt64?
            let claimedBy: String; let claimedAt: String; let authorizesApply: Bool
        }
        nonisolated struct Retry: Decodable, Sendable {
            let schemaVersion: String; let operationId: String; let planRunId: UInt64; let generation: UInt64
            let previousAttemptId: String; let requestedBy: String; let requestedAt: String; let authorizesApply: Bool
        }
        nonisolated struct Diagnostic: Decodable, Sendable {
            let schemaVersion: String; let operationId: String; let planRunId: UInt64
            let attemptId: String; let generation: UInt64; let code: String; let reportedBy: String
            let recordedAt: String; let authorizesApply: Bool
        }
        let retry: Retry?
        let claimedRetry: Retry?
        let diagnostic: Diagnostic?
        let request: Request
        let claim: Claim?
        let status: String
        let authorizesApply: Bool
    }
    nonisolated struct TerminalDiagnostic: Decodable, Sendable {
        let schemaVersion: String; let operationId: String; let targetId: String; let attemptId: String
        let bindingSha256: String; let writerGeneration: UInt64; let code: String; let reportedBy: String
        let recordedAt: String; let releasesFence: Bool; let authorizesApply: Bool
    }
    nonisolated struct ExecutionReturned: Decodable, Sendable {
        let schemaVersion: String; let operationId: String; let targetId: String; let attemptId: String
        let planDigest: String; let bindingSha256: String; let writerGeneration: UInt64
        let reportedBy: String; let recordedAt: String; let scopeVerified: Bool; let workloadReadiness: String
        let releasesFence: Bool; let authorizesApply: Bool
    }
    nonisolated struct ExecutionDispatch: Decodable, Sendable {
        let schemaVersion: String; let operationId: String; let targetId: String; let attemptId: String
        let planDigest: String; let bindingSha256: String; let writerGeneration: UInt64
        let recordedBy: String; let recordedAt: String; let deliveryConfirmed: Bool; let authorizesApply: Bool
    }
    nonisolated struct ExecutionPreflight: Decodable, Sendable {
        let schemaVersion: String; let operationId: String; let targetId: String; let challengeSha256: String
        let reviewRunId: UInt64; let code: String; let detail: String?; let reportedBy: String; let recordedAt: String; let authorizesApply: Bool
    }
    nonisolated struct ExecutionRequest: Decodable, Sendable {
        nonisolated struct Request: Decodable, Sendable {
            let schemaVersion: String; let operationId: String; let targetId: String; let action: String
            let planDigest: String; let challengeSha256: String; let reviewRunId: UInt64
            let requestedBy: String; let requestedAt: String; let authorizesApply: Bool
        }
        nonisolated struct Claim: Decodable, Sendable {
            let schemaVersion: String; let operationId: String; let attemptId: String
            let claimedBy: String; let claimedAt: String; let authorizesApply: Bool
        }
        nonisolated struct Withdrawal: Decodable, Sendable {
            let schemaVersion: String; let operationId: String; let targetId: String; let challengeSha256: String
            let reviewRunId: UInt64; let withdrawnBy: String; let withdrawnAt: String; let retiredClaimSha256: String?; let authorizesApply: Bool
        }
        let request: Request; let claim: Claim?; let retiredClaim: Claim?; let withdrawal: Withdrawal?; let status: String; let reviewCurrent: Bool; let authorizesApply: Bool
    }
    nonisolated struct ExternalRemovalExecutionRequest: Decodable, Sendable {
        let schemaVersion: String; let operationId: String; let targetId: String; let planDigest: String
        let bindingSha256: String; let writerGeneration: Int64; let writerHolder: String
        let requestedBy: String; let requestedAt: String; let authorizesApply: Bool
    }
    nonisolated struct ExternalRemovalExecutionDispatch: Decodable, Sendable {
        let schemaVersion: String; let operationId: String; let targetId: String; let planDigest: String
        let bindingSha256: String; let writerGeneration: Int64; let writerHolder: String; let dispatchId: String
        let recordedBy: String; let recordedAt: String; let deliveryConfirmed: Bool; let authorizesApply: Bool
    }
    nonisolated struct ExternalRemovalExecutionWithdrawal: Decodable, Sendable {
        let schemaVersion: String; let operationId: String; let targetId: String; let planDigest: String
        let bindingSha256: String; let writerGeneration: Int64; let writerHolder: String
        let withdrawnBy: String; let withdrawnAt: String; let authorizesApply: Bool; let releasesFence: Bool
    }
    nonisolated struct ExternalRemovalExecutionPreflight: Decodable, Sendable {
        let schemaVersion: String; let operationId: String; let targetId: String; let bindingSha256: String
        let writerGeneration: Int64; let code: String; let reportedBy: String; let recordedAt: String; let authorizesApply: Bool
    }
    nonisolated struct Plan: Decodable, Sendable, Equatable {
        nonisolated struct State: Decodable, Sendable, Equatable {
            let absent: Bool?
            let lineage: String
            let serial: UInt64
            let backendVersion: String
            let snapshotSha256: String?
        }
        let digest: String
        let account: String
        let sourceCommit: String?
        let databaseScopeSha256: String?
        let resourceReviewSha256: String?
        let sourceManifestSha256: String?
        let teardownOverlaySha256: String?
        let state: State
    }
    nonisolated struct ApprovalReviewSelection: Decodable, Sendable {
        let schemaVersion:String; let operationId:String; let targetId:String; let challengeSha256:String
        let reviewRunId:UInt64; let replacesReviewRunId:UInt64; let requestedBy:String; let requestedAt:String; let authorizesApply:Bool
    }
    nonisolated struct ApprovalReview: Decodable, Sendable {
        let challengeSha256:String; let reviewRunId:UInt64; let githubRunUrl:String; let observedAt:String; let recordedAt:String
        let requiresFreshStateVerification:Bool; let authorizesApply:Bool
    }
    nonisolated struct ApprovalChallenge: Decodable, Sendable {
        nonisolated struct Binding: Decodable, Sendable, Equatable {
            nonisolated struct Target: Decodable, Sendable, Equatable { let provider: String; let providerAccount: String; let stateBackend: String }
            let schemaVersion: String; let operationId: String; let targetId: String; let target: Target
            let action: String; let sourceCommit: String; let planRunId: UInt64; let verificationAttemptId: String; let plan: Plan
        }
        let schemaVersion: String; let binding: Binding; let bindingJson: String; let bindingSha256: String
        let requestedBy: String; let requestedAt: String; let requiresFreshStateVerification: Bool; let approved: Bool; let authorizesApply: Bool
    }
    let schemaVersion: String
    let id: String
    let targetId: String
    let action: String
    let phase: String
    let revision: UInt64
    let sourceCommit: String
    let requestActorSha256: String?
    let progress: Progress?
    let plan: Plan?
    let planReview: PlanReview?
    let lifecyclePlanReview: LifecyclePlanReview?
    let planSelection: PlanSelection?
    let planLaunch: PlanLaunch?
    let planVerification: PlanVerification?
    let executionRequest: ExecutionRequest?
    let externalRemovalExecutionRequest: ExternalRemovalExecutionRequest?
    let externalRemovalExecutionDispatch: ExternalRemovalExecutionDispatch?
    let externalRemovalExecutionWithdrawal: ExternalRemovalExecutionWithdrawal?
    let externalRemovalExecutionPreflight: ExternalRemovalExecutionPreflight?
    let terminalDiagnostic: TerminalDiagnostic?
    let executionReturned: ExecutionReturned?
    let executionDispatch: ExecutionDispatch?
    let executionPreflight: ExecutionPreflight?
    let approvalChallenge: ApprovalChallenge?
    let approvalReviewSelection: ApprovalReviewSelection?
    let approvalReview: ApprovalReview?
    let approvalObservation: ApprovalObservation?
    let approvalRequest: ApprovalRequest?
    let admissionObservation: AdmissionObservation?
    let stageRequests: [Stage]?
    let reservationObservation: ReservationObservation?
    let approvalSha256: String?
    let approvalExpiresAt: String?
    let attemptId: String?
    let evidenceSha256: String?
    let effectStart: EffectStart?
    let terminalObservation: TerminalObservation?
    let scopedTerminalObservation: ScopedTerminalObservation?
    let backendObservation: BackendObservation?
    let releasePreflightObservation: ReleasePreflightObservation?
    let handoffObservation: HandoffObservation?
    let inspection: Inspection?
    let interruptionInspection: Inspection?
    let lifecycleInterruptionInspection: Inspection?
    let lifecycleInterruptionObservation: LifecycleInterruptionObservation?
    let interruptionObservation: InterruptionObservation?
}

nonisolated struct NornFleetLifecycleDirectory: Decodable, Sendable {
    nonisolated struct Entry: Decodable, Sendable, Identifiable {
        let id: String
        let targetId: String
        let action: String
        let createdAt: String
    }
    let schemaVersion: String
    let items: [Entry]
    let nextCursor: String
}
