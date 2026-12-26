import SwiftUI

struct NornContainedStartHistoryAccess: Sendable {
    var supported = false
    var read: @Sendable (NornFleetLifecycleRecord) async throws -> NornContainedStartHistory = { _ in
        throw NornClientError.invalidResponse
    }
}

private struct NornContainedStartHistoryAccessKey: EnvironmentKey {
    static let defaultValue = NornContainedStartHistoryAccess()
}

extension EnvironmentValues {
    var containedStartHistoryAccess: NornContainedStartHistoryAccess {
        get { self[NornContainedStartHistoryAccessKey.self] }
        set { self[NornContainedStartHistoryAccessKey.self] = newValue }
    }
}

// Presentation only. A launcher report cannot verify or select a plan.
nonisolated struct LifecycleRunDraftKey: Equatable {
    let authority: String
    let context: NornMutationContext?
    let operation: String
    let target: String
    let source: String
    let attempt: String?
    static func runID(_ text: String) -> UInt64? {
        guard let id = UInt64(text), (1...9007199254740991).contains(id), String(id) == text else { return nil }
        return id
    }

    let reported: UInt64?
    let challenge: String?
    let prior: UInt64?

    init(_ record: NornFleetLifecycleRecord, authority: String, context: NornMutationContext?) {
        self.authority = authority
        self.context = context
        operation = record.id
        target = record.targetId
        source = record.sourceCommit
        attempt = record.planLaunch?.claim?.attemptId
        challenge = record.approvalChallenge?.bindingSha256
        prior = record.approvalReviewSelection?.reviewRunId
        if record.phase == "requested", record.planSelection == nil,
           let launch = record.planLaunch, launch.status == "dispatch_reported",
           launch.request.operationId == record.id, launch.request.targetId == record.targetId,
           launch.request.sourceCommit == record.sourceCommit, launch.request.action == record.action,
           let claim = launch.claim, claim.operationId == record.id,
           let report = launch.report, report.operationId == record.id, report.attemptId == claim.attemptId,
           report.reportedBy == claim.claimedBy, !report.independentlyVerified,
           !launch.authorizesApply, !claim.authorizesApply, !report.authorizesApply, !launch.request.authorizesApply,
           (1...9007199254740991).contains(report.runId) {
            reported = report.runId
        } else {
            reported = nil
        }
    }
}

struct FleetLifecycleReader: View {
    private typealias Pending = LifecyclePendingRequest
    private typealias PendingTarget = LifecyclePendingTargetRegistration
    @AppStorage private var pendingInterruptionJSON: String
    @AppStorage private var pendingInspectionJSON: String
    @AppStorage private var unconfirmedRequestsJSON: String
    @AppStorage private var pendingPlanSelectionJSON: String
    @AppStorage private var pendingVerificationJSON: String
    @AppStorage private var pendingReviewJSON: String
    @AppStorage private var pendingTargetJSON: String
    @AppStorage private var selectedID: String
    @AppStorage private var pendingJSON: String
    @State private var directory: NornFleetLifecycleDirectory?
    @State private var directoryDisplayedCursor: String?
    @State private var directoryCursor = ""
    @State private var directoryHistory: [String] = []
    @State private var directoryUnavailable = false
    @State private var directoryLoading = false
    @State private var directoryReads = LifecycleReadGate()
    @State private var targetDirectory: NornFleetTargetDirectory?
    @State private var targetDisplayedCursor: String?
    @State private var targetCursor = ""
    @State private var targetHistory: [String] = []
    @State private var targetDirectoryLoading = false
    @State private var targetDirectoryUnavailable = false
    @State private var targetDirectoryReads = LifecycleReadGate()
    @State private var manualPlanTarget: NornFleetRegisteredTarget?
    @State private var manualPlanTargetChecked = false
    @State private var manualPlanTargetReads = LifecycleReadGate()
    @State private var setupGate = LifecycleSetupGate()
    private var selectingTarget: Bool { setupGate.active == .selection }
    private var targetSubmitting: Bool { setupGate.active == .registration }
    private var submitting: Bool { setupGate.active == .request }
    @State private var targetSelectionError = false
    @State private var draft = ""
    @State private var target = ""
    @State private var targetAccount = ""
    @State private var targetBackend = ""
    @State private var targetAlias = ""
    @State private var targetError = false
    @State private var targetRegistrationExpanded = false
    @State private var registeredTargetID: String?
    @State private var confirmClearTarget = false
    @State private var source = ""
    @State private var action = "refresh"
    @State private var draftHandoff: LifecycleDraftChangeHandoff?
    @State private var requestError = false
    @State private var confirmClear = false
    @State private var confirmClearInterruption = false
    @State private var confirmClearInspection = false
    @State private var confirmClearRequests = false
    @State private var confirmClearPlanSelection = false
    @State private var confirmClearVerification = false
    @State private var confirmClearReview = false
    @State private var record: NornFleetLifecycleRecord?
    @State private var unavailable = false
    @State private var loading = false
    @State private var operationReads = LifecycleReadGate()
    @State private var lastChecked: Date?
    @State private var reviewRun = ""
    @State private var reviewPending = false
    @State private var challengePending = false
    @State private var challengeErrors: Set<String> = []
    @State private var interruptionPending = false
    @State private var interruptionErrorID: String?
    @State private var interruptionSupersededID: String?
    @State private var inspectionPending = false
    @State private var inspectionErrorID: String?
    @State private var inspectionSupersededID: String?
    @State private var stagePending = false
    @State private var stageErrors: Set<LifecyclePendingStage> = []
    @State private var planRun = ""
    @State private var runDraftKey: LifecycleRunDraftKey?
    @State private var botRequest: NornContainedBotRequest?
    @State private var botRequestKey: String?
    @State private var botRequestLoading = false
    @State private var botRequestError = false
    @State private var startHistory: NornContainedStartHistory?
    @State private var startHistoryKey: String?
    @State private var startHistoryLoading = false
    @State private var startHistoryError = false
    @Environment(\.containedStartHistoryAccess) private var startHistoryAccess
    @State private var executionPending = false
    @State private var withdrawalPending = false
    @State private var withdrawalErrorID: String?
    @State private var planLaunchPending = false
    @State private var planSelectionPending = false
    @State private var planVerificationPending = false
    let canReadTopologyDirectory: Bool
    let loadTopologyDirectory: (NornFleetLifecycleRecord, String) async throws -> NornFleetTopologyDirectory
    let canReadTopologyRequest: Bool
    let canRequestTopologyDraft: Bool
    let loadTopologyRequest: (NornFleetLifecycleRecord, String) async throws -> NornFleetTopologyRequest
    let requestTopologyDraft: (NornFleetLifecycleRecord, String, NornFleetTopologyRequestChange, String, String, NornMutationContext) async throws -> NornFleetTopologyRequest
    let canReadTopologyDiagnostic: Bool
    let loadTopologyDiagnostic: (NornFleetLifecycleRecord, String) async throws -> NornFleetTopologyDiagnostic
    let canReadTopologyDraft: Bool
    let loadTopologyDraft: (NornFleetLifecycleRecord, String) async throws -> NornFleetTopologyDraft
    let canReadDraftRevision: Bool
    let loadDraftRevision: (NornFleetLifecycleRecord, NornFleetTopologyDraft, String) async throws -> NornFleetDraftRevision
    let canReadDraftRevisionRequest: Bool
    let canRequestDraftRevision: Bool
    let loadDraftRevisionRequest: (NornFleetLifecycleRecord, NornFleetTopologyDraft, String) async throws -> NornFleetDraftRevisionRequest
    let submitDraftRevisionRequest: (NornFleetLifecycleRecord, NornFleetTopologyDraft, String, String, String, String, NornMutationContext) async throws -> NornFleetDraftRevisionRequest
    let canBrowse: Bool
    let canBrowseTargets: Bool
    let listTargets: (String) async throws -> NornFleetTargetDirectory
    let readTarget: (String) async throws -> NornFleetRegisteredTarget
    let list: (String) async throws -> NornFleetLifecycleDirectory
    let load: (String) async throws -> NornFleetLifecycleRecord
    let profileID: UUID
    let authority: String
    let canRequest: Bool
    let canBindRequestActor: Bool
    let readRequestActor: (String, NornMutationContext) async throws -> NornFleetLifecycleRequestActor
    let requestBound: (NornFleetLifecycleRequest, String, String, String, NornMutationContext) async throws -> NornFleetLifecycleRecord
    let canRegisterTarget: Bool
    let canBindTargetActor: Bool
    let readTargetActor: (String, NornMutationContext) async throws -> NornFleetTargetRegistrationActor
    let registerTargetBound: (NornFleetTargetRegistration, String, String, String, NornMutationContext) async throws -> NornFleetRegisteredTarget
    let canRequestStages: Bool
    let canRequestRefreshInputs: Bool
    let canRequestExecution: Bool
    let canWithdrawExecution: Bool
    let canRetireClaim: Bool
    let canRequestExternalExecution: Bool
    let canWithdrawExternalExecution: Bool
    let canSelectPlan: Bool
    let canLaunchPlan: Bool
    let canVerifyPlan: Bool
    let canRetryPlan: Bool
    let canInspect: Bool
    let canInspectInterruption: Bool
    let canInspectLifecycleInterruption: Bool
    let canChallenge: Bool
    let canSelectReview: Bool
    let issueContext: () -> NornMutationContext?
    let request: (NornFleetLifecycleRequest, String, String, NornMutationContext) async throws -> NornFleetLifecycleRecord
    let registerTarget: (NornFleetTargetRegistration, String, String, NornMutationContext) async throws -> NornFleetRegisteredTarget
    let requestStage: (String, String, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.Stage
    let selectPlan: (String, UInt64, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.PlanSelection
    let requestExecution: (NornFleetLifecycleRecord, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.ExecutionRequest
    let withdrawExecution: (NornFleetLifecycleRecord, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.ExecutionRequest
    let retireClaim: (NornFleetLifecycleRecord, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.ExecutionRequest
    let requestExternalExecution: (NornFleetLifecycleRecord, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.ExternalRemovalExecutionRequest
    let withdrawExternalExecution: (NornFleetLifecycleRecord, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.ExternalRemovalExecutionWithdrawal
    let launchPlan: (String, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.PlanLaunch
    let verifyPlan: (String, UInt64, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.PlanVerification
    let retryPlan: (String, UInt64, String, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.PlanVerification
    let inspectInterruption: (String, String, String, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.Inspection
    let inspectLifecycleInterruption: (String, String, String, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.Inspection
    let inspect: (String, String, String, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.Inspection
    let prepareApproval: (String, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.ApprovalChallenge
    let selectReview: (String, String, UInt64, UInt64, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.ApprovalReviewSelection
    let canReadContainedBotRequest: Bool
    let readContainedBotRequest: (NornFleetLifecycleRecord) async throws -> NornContainedBotRequest

    init(profileID: UUID, authority: String, canBrowse: Bool = false, list: @escaping (String) async throws -> NornFleetLifecycleDirectory = { _ in throw NornClientError.invalidResponse }, canRequest: Bool, canRegisterTarget: Bool = false, canRequestStages: Bool = false, canRequestRefreshInputs: Bool = false, canRequestExecution: Bool = false, canWithdrawExecution: Bool = false, canRetireClaim: Bool = false, canRequestExternalExecution: Bool = false, canWithdrawExternalExecution: Bool = false, canLaunchPlan: Bool = false, canSelectPlan: Bool = false, canVerifyPlan: Bool = false, canRetryPlan: Bool = false, canInspect: Bool = false, canInspectInterruption: Bool = false, canInspectLifecycleInterruption: Bool = false, canChallenge: Bool = false, canSelectReview: Bool = false, canReadContainedBotRequest: Bool = false, readContainedBotRequest: @escaping (NornFleetLifecycleRecord) async throws -> NornContainedBotRequest = { _ in throw NornClientError.invalidResponse }, issueContext: @escaping () -> NornMutationContext?, request: @escaping (NornFleetLifecycleRequest, String, String, NornMutationContext) async throws -> NornFleetLifecycleRecord, registerTarget: @escaping (NornFleetTargetRegistration, String, String, NornMutationContext) async throws -> NornFleetRegisteredTarget = { _, _, _, _ in throw NornClientError.invalidResponse }, requestStage: @escaping (String, String, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.Stage = { _, _, _, _ in throw NornClientError.invalidResponse }, requestExecution: @escaping (NornFleetLifecycleRecord, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.ExecutionRequest = { _, _, _ in throw NornClientError.invalidResponse }, withdrawExecution: @escaping (NornFleetLifecycleRecord, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.ExecutionRequest = { _, _, _ in throw NornClientError.invalidResponse }, retireClaim: @escaping (NornFleetLifecycleRecord, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.ExecutionRequest = { _, _, _ in throw NornClientError.invalidResponse }, requestExternalExecution: @escaping (NornFleetLifecycleRecord, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.ExternalRemovalExecutionRequest = { _, _, _ in throw NornClientError.invalidResponse }, withdrawExternalExecution: @escaping (NornFleetLifecycleRecord, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.ExternalRemovalExecutionWithdrawal = { _, _, _ in throw NornClientError.invalidResponse }, launchPlan: @escaping (String, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.PlanLaunch = { _, _, _ in throw NornClientError.invalidResponse }, selectPlan: @escaping (String, UInt64, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.PlanSelection = { _, _, _, _ in throw NornClientError.invalidResponse }, verifyPlan: @escaping (String, UInt64, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.PlanVerification = { _, _, _, _ in throw NornClientError.invalidResponse }, retryPlan: @escaping (String, UInt64, String, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.PlanVerification = { _, _, _, _, _ in throw NornClientError.invalidResponse }, inspect: @escaping (String, String, String, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.Inspection = { _, _, _, _, _ in throw NornClientError.invalidResponse }, inspectInterruption: @escaping (String, String, String, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.Inspection = { _, _, _, _, _ in throw NornClientError.invalidResponse }, inspectLifecycleInterruption: @escaping (String, String, String, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.Inspection = { _, _, _, _, _ in throw NornClientError.invalidResponse }, prepareApproval: @escaping (String, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.ApprovalChallenge = { _, _, _ in throw NornClientError.invalidResponse }, selectReview: @escaping (String, String, UInt64, UInt64, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.ApprovalReviewSelection = { _, _, _, _, _, _ in throw NornClientError.invalidResponse }, canBrowseTargets: Bool = false, listTargets: @escaping (String) async throws -> NornFleetTargetDirectory = { _ in throw NornClientError.invalidResponse }, readTarget: @escaping (String) async throws -> NornFleetRegisteredTarget = { _ in throw NornClientError.invalidResponse }, load: @escaping (String) async throws -> NornFleetLifecycleRecord, canBindRequestActor: Bool = false, readRequestActor: @escaping (String, NornMutationContext) async throws -> NornFleetLifecycleRequestActor = { _, _ in throw NornClientError.invalidResponse }, requestBound: @escaping (NornFleetLifecycleRequest, String, String, String, NornMutationContext) async throws -> NornFleetLifecycleRecord = { _, _, _, _, _ in throw NornClientError.invalidResponse }, canBindTargetActor: Bool = false, readTargetActor: @escaping (String, NornMutationContext) async throws -> NornFleetTargetRegistrationActor = { _, _ in throw NornClientError.invalidResponse }, registerTargetBound: @escaping (NornFleetTargetRegistration, String, String, String, NornMutationContext) async throws -> NornFleetRegisteredTarget = { _, _, _, _, _ in throw NornClientError.invalidResponse }, canReadTopologyDraft: Bool = false, loadTopologyDraft: @escaping (NornFleetLifecycleRecord, String) async throws -> NornFleetTopologyDraft = { _, _ in throw NornClientError.invalidResponse }, canReadTopologyDiagnostic: Bool = false, loadTopologyDiagnostic: @escaping (NornFleetLifecycleRecord, String) async throws -> NornFleetTopologyDiagnostic = { _, _ in throw NornClientError.invalidResponse }, canReadTopologyRequest: Bool = false, canRequestTopologyDraft: Bool = false, loadTopologyRequest: @escaping (NornFleetLifecycleRecord, String) async throws -> NornFleetTopologyRequest = { _, _ in throw NornClientError.invalidResponse }, requestTopologyDraft: @escaping (NornFleetLifecycleRecord, String, NornFleetTopologyRequestChange, String, String, NornMutationContext) async throws -> NornFleetTopologyRequest = { _, _, _, _, _, _ in throw NornClientError.invalidResponse }, canReadTopologyDirectory: Bool = false, loadTopologyDirectory: @escaping (NornFleetLifecycleRecord, String) async throws -> NornFleetTopologyDirectory = { _, _ in throw NornClientError.invalidResponse }, canReadDraftRevision: Bool = false, loadDraftRevision: @escaping (NornFleetLifecycleRecord, NornFleetTopologyDraft, String) async throws -> NornFleetDraftRevision = { _, _, _ in throw NornClientError.invalidResponse }, canReadDraftRevisionRequest: Bool = false, canRequestDraftRevision: Bool = false, loadDraftRevisionRequest: @escaping (NornFleetLifecycleRecord, NornFleetTopologyDraft, String) async throws -> NornFleetDraftRevisionRequest = { _, _, _ in throw NornClientError.invalidResponse }, submitDraftRevisionRequest: @escaping (NornFleetLifecycleRecord, NornFleetTopologyDraft, String, String, String, String, NornMutationContext) async throws -> NornFleetDraftRevisionRequest = { _, _, _, _, _, _, _ in throw NornClientError.invalidResponse }) {
        _pendingInterruptionJSON = AppStorage(wrappedValue: "", "fleet.lifecycle.interruption.pending.\(profileID.uuidString)")
        _pendingInspectionJSON = AppStorage(wrappedValue: "", "fleet.lifecycle.inspection.pending.\(profileID.uuidString)")
        _unconfirmedRequestsJSON = AppStorage(wrappedValue: "", "fleet.lifecycle.requests.unconfirmed.\(profileID.uuidString)")
        _pendingPlanSelectionJSON = AppStorage(wrappedValue: "", "fleet.lifecycle.plan-selection.pending.\(profileID.uuidString)")
        _pendingVerificationJSON = AppStorage(wrappedValue: "", "fleet.lifecycle.plan-verification.pending.\(profileID.uuidString)")
        _pendingReviewJSON = AppStorage(wrappedValue: "", "fleet.lifecycle.approval-review.pending.\(profileID.uuidString)")
        _pendingTargetJSON = AppStorage(wrappedValue: "", "fleet.lifecycle.target.pending.\(profileID.uuidString)")
        _selectedID = AppStorage(wrappedValue: "", "fleet.lifecycle.operation.\(profileID.uuidString)")
        _pendingJSON = AppStorage(wrappedValue: "", "fleet.lifecycle.pending.\(profileID.uuidString)")
        self.canReadTopologyDirectory = canReadTopologyDirectory
        self.loadTopologyDirectory = loadTopologyDirectory
        self.canReadTopologyRequest = canReadTopologyRequest
        self.canRequestTopologyDraft = canRequestTopologyDraft
        self.loadTopologyRequest = loadTopologyRequest
        self.requestTopologyDraft = requestTopologyDraft
        self.canReadTopologyDiagnostic = canReadTopologyDiagnostic
        self.loadTopologyDiagnostic = loadTopologyDiagnostic
        self.canReadTopologyDraft = canReadTopologyDraft
        self.loadTopologyDraft = loadTopologyDraft
        self.canReadDraftRevision = canReadDraftRevision
        self.loadDraftRevision = loadDraftRevision
        self.canReadDraftRevisionRequest = canReadDraftRevisionRequest
        self.canRequestDraftRevision = canRequestDraftRevision
        self.loadDraftRevisionRequest = loadDraftRevisionRequest
        self.submitDraftRevisionRequest = submitDraftRevisionRequest
        self.canBrowse = canBrowse
        self.canBrowseTargets = canBrowseTargets
        self.listTargets = listTargets
        self.readTarget = readTarget
        self.list = list
        self.profileID = profileID
        self.authority = authority
        self.canRequest = canRequest
        self.canBindRequestActor = canBindRequestActor
        self.readRequestActor = readRequestActor
        self.requestBound = requestBound
        self.canRegisterTarget = canRegisterTarget
        self.canBindTargetActor = canBindTargetActor
        self.readTargetActor = readTargetActor
        self.registerTargetBound = registerTargetBound
        self.canRequestStages = canRequestStages
        self.canRequestRefreshInputs = canRequestRefreshInputs
        self.canRequestExecution = canRequestExecution
        self.canWithdrawExecution = canWithdrawExecution
        self.canRetireClaim = canRetireClaim
        self.canRequestExternalExecution = canRequestExternalExecution
        self.canWithdrawExternalExecution = canWithdrawExternalExecution
        self.canSelectPlan = canSelectPlan
        self.canLaunchPlan = canLaunchPlan
        self.canVerifyPlan = canVerifyPlan
        self.canRetryPlan = canRetryPlan
        self.canInspect = canInspect
        self.canInspectInterruption = canInspectInterruption
        self.canInspectLifecycleInterruption = canInspectLifecycleInterruption
        self.canChallenge = canChallenge
        self.canSelectReview = canSelectReview
        self.canReadContainedBotRequest = canReadContainedBotRequest
        self.readContainedBotRequest = readContainedBotRequest
        self.issueContext = issueContext
        self.request = request
        self.registerTarget = registerTarget
        self.requestStage = requestStage
        self.selectPlan = selectPlan
        self.requestExecution = requestExecution
        self.withdrawExecution = withdrawExecution
        self.retireClaim = retireClaim
        self.requestExternalExecution = requestExternalExecution
        self.withdrawExternalExecution = withdrawExternalExecution
        self.launchPlan = launchPlan
        self.verifyPlan = verifyPlan
        self.retryPlan = retryPlan
        self.inspect = inspect
        self.inspectInterruption = inspectInterruption
        self.inspectLifecycleInterruption = inspectLifecycleInterruption
        self.prepareApproval = prepareApproval
        self.selectReview = selectReview
        self.load = load
    }

    private var pending: Pending? {
        Pending.decodeStored(pendingJSON)
    }

    private var pendingTarget: PendingTarget? {
        PendingTarget.decodeStored(pendingTargetJSON)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Lifecycle operation").font(.headline)
            if canBrowse {
                Text("Retained requests").font(.subheadline)
                Text("Open a request to see its current progress and evidence.").font(.caption)
                Button("Refresh requests") { Task { await refreshDirectory() } }.disabled(directoryLoading)
                if directoryLoading && directoryDisplayedCursor != directoryCursor { ProgressView("Loading requests…") }
                if directoryUnavailable { Text("Requests could not be verified. Retry or enter an operation ID.").foregroundStyle(.orange) }
                if let directory, directoryDisplayedCursor == directoryCursor {
                    if directory.items.isEmpty { Text("No requests on this page.") }
                    ForEach(directory.items) { item in
                        Button("\(item.action) · \(item.createdAt) · \(item.targetId) · \(item.id)") {
                            draft = item.id
                            if selectedID == item.id { Task { await refresh() } }
                            else { record = nil; lastChecked = nil; unavailable = false; selectedID = item.id }
                        }
                    }
                    HStack {
                        Button("Newer requests") { if let prior = directoryHistory.popLast() { directoryCursor = prior } }.disabled(directoryHistory.isEmpty || directoryLoading)
                        Button("Older requests") { directoryHistory.append(directoryCursor); directoryCursor = directory.nextCursor }.disabled(directory.nextCursor.isEmpty || directoryLoading)
                    }
                }
            }
            if canBrowseTargets {
                Text("Registered environments").font(.subheadline)
                Text("Registered identities do not establish that infrastructure is online.").font(.caption)
                Button("Refresh environments") {
                    targetHistory = []
                    if targetCursor.isEmpty { Task { await refreshTargets() } } else { targetCursor = "" }
                }.disabled(targetDirectoryLoading)
                if targetDirectoryLoading && targetDisplayedCursor != targetCursor { ProgressView("Loading environments…") }
                if targetDirectoryUnavailable { Text("Environments could not be read. Refresh to restart the listing.").foregroundStyle(.orange) }
                if let targetDirectory, targetDisplayedCursor == targetCursor {
                    if targetDirectory.items.isEmpty { Text("No registered environments on this page.") }
                    ForEach(targetDirectory.items) { item in
                        HStack {
                            Text("\(item.aliases.isEmpty ? "Unlabeled target" : item.aliases.joined(separator: ", ")) · \(item.provider) · \(item.providerAccount) · \(item.stateBackend)")
                            if canRequest { Button("Use environment") { startChoosingTarget(item) }.disabled(selectingTarget || targetSubmitting || submitting || targetDirectoryUnavailable) }
                        }
                    }
                    HStack {
                        Button("Previous environments") { if let prior = targetHistory.popLast() { targetCursor = prior } }.disabled(targetHistory.isEmpty || targetDirectoryLoading)
                        Button("More environments") { targetHistory.append(targetCursor); targetCursor = targetDirectory.nextCursor }.disabled(targetDirectory.nextCursor.isEmpty || targetDirectoryLoading)
                    }
                }
                if targetSelectionError { Text("The selected target could not be confirmed. Refresh the directory before trying again.").foregroundStyle(.orange) }
            }
            if canRegisterTarget || !pendingTargetJSON.isEmpty { targetControls }
            if canRequest || !pendingJSON.isEmpty {
                requestControls
            }
            HStack {
                TextField("Operation ID", text: $draft)
                Button("Open") {
                    let next = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                    if next == selectedID { Task { await refresh() } }
                    else { record = nil; lastChecked = nil; unavailable = false; selectedID = next }
                }.disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if !unconfirmedRequestsJSON.isEmpty {
                if let pending = try? LifecycleUnconfirmedRequest.decodeStored(unconfirmedRequestsJSON) {
                    Text("Unconfirmed requests retained on this Mac. Open each operation on its original authority and inspect its evidence.").foregroundStyle(.orange)
                    if pending.count >= 128 || unconfirmedRequestsJSON.utf8.count > 60000 {
                        Text("Local request storage is nearly full. Resolve retained requests before starting more.").foregroundStyle(.orange)
                    }
                    ForEach(pending.sorted { ($0.authority, $0.operation, $0.kind.rawValue) < ($1.authority, $1.operation, $1.kind.rawValue) }, id: \.self) { item in
                        HStack {
                            Text("\(item.kind.rawValue) · \(item.operation) · \(item.authority)").textSelection(.enabled)
                            if item.authority == authority {
                                Button("Open") { draft = item.operation; if selectedID == item.operation { Task { await refresh() } } else { record = nil; lastChecked = nil; unavailable = false; selectedID = item.operation } }
                            }
                        }
                    }
                } else {
                    Text("Retained request information could not be read. New launch and execution requests are blocked until it is inspected or cleared.").foregroundStyle(.orange)
                }
                Button("Clear retained request information…") { confirmClearRequests = true }.disabled(executionPending || planLaunchPending)
                    .confirmationDialog("Clear all retained request information?", isPresented: $confirmClearRequests) {
                        Button("Clear local information", role: .destructive) { unconfirmedRequestsJSON = "" }
                    } message: { Text("Inspect each original authority and its journal first. Clearing local information does not cancel a request, release a fence, or establish that retry is safe.") }
            }
            if !pendingPlanSelectionJSON.isEmpty {
                if let pending = try? LifecycleStoredPlanSelection.decodeStored(pendingPlanSelectionJSON) {
                    Text("Unconfirmed plan selection · run \(pending.runID) · \(pending.operation) · \(pending.authority). Reopen the operation on that authority and inspect its selected run.").foregroundStyle(.orange).textSelection(.enabled)
                    if pending.authority == authority {
                        Button("Open plan selection") { draft = pending.operation; if selectedID == pending.operation { Task { await refresh() } } else { record = nil; lastChecked = nil; unavailable = false; selectedID = pending.operation } }
                    }
                } else {
                    Text("Retained plan selection information could not be read. New selections are blocked until it is inspected or cleared.").foregroundStyle(.orange)
                }
                Button("Clear retained plan selection…") { confirmClearPlanSelection = true }.disabled(planSelectionPending)
                    .confirmationDialog("Clear retained plan selection?", isPresented: $confirmClearPlanSelection) {
                        Button("Clear local information", role: .destructive) { pendingPlanSelectionJSON = "" }
                    } message: { Text("Inspect the original authority first. Clearing local information does not undo a selection or establish that another selection is safe.") }
            }
            if !pendingVerificationJSON.isEmpty {
                if let pending = try? LifecycleStoredVerification.decodeStored(pendingVerificationJSON) {
                    Text("Unconfirmed plan verification · run \(pending.runID) · \(pending.operation) · \(pending.authority). Reopen the operation and inspect the verification attempt.").foregroundStyle(.orange).textSelection(.enabled)
                    if pending.authority == authority {
                        Button("Open plan verification") { draft = pending.operation; if selectedID == pending.operation { Task { await refresh() } } else { record = nil; lastChecked = nil; unavailable = false; selectedID = pending.operation } }
                    }
                } else {
                    Text("Retained plan verification information could not be read. New verification requests are blocked until it is inspected or cleared.").foregroundStyle(.orange)
                }
                Button("Clear retained verification…") { confirmClearVerification = true }.disabled(planVerificationPending)
                    .confirmationDialog("Clear retained verification?", isPresented: $confirmClearVerification) {
                        Button("Clear local information", role: .destructive) { pendingVerificationJSON = "" }
                    } message: { Text("Inspect the original authority and current attempt first. Clearing local information does not cancel a request or establish that a retry is safe.") }
            }
            if !pendingReviewJSON.isEmpty {
                if let pending = try? LifecycleStoredReview.decodeStored(pendingReviewJSON) {
                    Text("Unconfirmed review selection · run \(pending.runID) · \(pending.operation) · \(pending.authority). Reopen the operation and inspect its review selection.").foregroundStyle(.orange).textSelection(.enabled)
                    if pending.authority == authority {
                        Button("Open review selection") { draft = pending.operation; if selectedID == pending.operation { Task { await refresh() } } else { record = nil; lastChecked = nil; unavailable = false; selectedID = pending.operation } }
                    }
                } else {
                    Text("Retained review selection information could not be read. New review selections are blocked until it is inspected or cleared.").foregroundStyle(.orange)
                }
                Button("Clear retained review selection…") { confirmClearReview = true }.disabled(reviewPending)
                    .confirmationDialog("Clear retained review selection?", isPresented: $confirmClearReview) {
                        Button("Clear local information", role: .destructive) { pendingReviewJSON = "" }
                    } message: { Text("Inspect the original authority and selected review first. Clearing local information does not undo a selection or establish that another selection is safe.") }
            }
            if !pendingInterruptionJSON.isEmpty {
                Text(inspectionPendingMessage(pendingInterruptionJSON, label: "interruption inspection")).foregroundStyle(.orange)
                Button("Clear unresolved interruption inspection…") { confirmClearInterruption = true }.disabled(interruptionPending)
                    .confirmationDialog("Clear the retained interruption inspection key?", isPresented: $confirmClearInterruption) {
                        Button("Clear local key", role: .destructive) { pendingInterruptionJSON = ""; interruptionErrorID = nil; interruptionSupersededID = nil }
                    } message: { Text("Inspect the original authority and attempt first. Clearing this local key does not cancel a request, release a fence, or establish that retry is safe.") }
            }
            if !pendingInspectionJSON.isEmpty {
                Text(inspectionPendingMessage(pendingInspectionJSON, label: "inspection")).foregroundStyle(.orange)
                Button("Clear unresolved inspection…") { confirmClearInspection = true }.disabled(inspectionPending)
                    .confirmationDialog("Clear the retained inspection key?", isPresented: $confirmClearInspection) {
                        Button("Clear local key", role: .destructive) { pendingInspectionJSON = ""; inspectionErrorID = nil; inspectionSupersededID = nil }
                    } message: { Text("Inspect the original authority and attempt first. Clearing this local key does not cancel a request, release a fence, or establish that retry is safe.") }
            }
            if loading && record == nil { ProgressView("Loading operation…") }
            if loading && record != nil { Text("Refreshing operation evidence; controls remain unavailable until the read is confirmed.").font(.caption) }
            if unavailable {
                Text(record == nil ? "The operation could not be loaded." : "The operation could not be refreshed; the displayed record may be out of date.")
                    .foregroundStyle(.orange)
            }
            if let lastChecked {
                Text("Last read from the authority: \(lastChecked.formatted(date: .abbreviated, time: .standard)). Individual observations may be older.")
                    .font(.caption)
            }
            if let record {
                if let progress = record.progress { Text("At this authority read: \(progress.message)") }
                Text("Request record phase: \(record.phase) · \(record.action) · revision \(record.revision)").font(.subheadline.weight(.semibold))
                if canReadTopologyDraft && record.action == "change" && record.targetId == NornFleetTopologyDraft.stagingTarget {
                    FleetTopologyWorkspace(profileID: profileID, authority: authority, operation: record, disabled: unavailable || loading, canReadDiagnostic: canReadTopologyDiagnostic, canReadRequest: canReadTopologyRequest, canRequest: canRequestTopologyDraft && NornFleetTopologyRequest.canRequest(operation: record), issueContext: issueContext, readActor: readRequestActor, readDraft: loadTopologyDraft, readDiagnostic: loadTopologyDiagnostic, readRequest: loadTopologyRequest, requestDraft: requestTopologyDraft, canReadDirectory: canReadTopologyDirectory, readDirectory: loadTopologyDirectory, canPrepareChange: canRequest && pendingJSON.isEmpty && !submitting && !selectingTarget && !targetSubmitting, prepareChange: { report, context in
                        guard issueContext() == context, context.profileID == profileID, selectedID == record.id,
                              pendingJSON.isEmpty, canRequest, !submitting, !selectingTarget, !targetSubmitting,
                              !authority.isEmpty, report.matches(operation: record, draft: report.draftId) else { return }
                        target = record.targetId
                        action = "change"
                        source = ""
                        registeredTargetID = nil
                        requestError = false
                        draftHandoff = LifecycleDraftChangeHandoff(operationID: record.id, targetID: record.targetId, sourceCommit: record.sourceCommit, authority: authority, context: context)
                    }, revisionAvailable: canReadDraftRevision, loadRevision: loadDraftRevision, revisionRequestAvailable: canReadDraftRevisionRequest, canRequestRevision: canRequestDraftRevision, readOperation: load, readRevisionRequest: loadDraftRevisionRequest, submitRevisionRequest: submitDraftRevisionRequest).id(record.id + record.sourceCommit)
                }
                if canRequestExecution && record.phase == "planned" && record.approvalReview != nil && record.approvalChallenge != nil && record.approvalReviewSelection != nil && record.executionRequest == nil && record.effectStart == nil && record.plan?.sourceManifestSha256 != nil && record.plan?.teardownOverlaySha256 == nil {
                    Button(executionPending ? "Requesting…" : "Request execution") { Task { await submitExecution(operation: record) } }
                        .disabled(executionPending || hasUnconfirmedExecution(record.id) || !canRecordUnconfirmed(record.id, kind: .execution) || unavailable || loading)
                    Text("Fresh state checks, protected admission and fencing are required before any effect.")
                }
                if record.plan?.teardownOverlaySha256 != nil && record.executionRequest == nil && record.effectStart == nil {
                    Text("Execution with this teardown source overlay is not yet qualified.").foregroundStyle(.orange)
                }
                if canRequestExecution && record.approvalReview != nil && record.plan?.sourceManifestSha256 == nil && record.executionRequest == nil && record.effectStart == nil {
                    Text("This review lacks an initialized source manifest. Inspect any held fences before creating a new operation and approval.").foregroundStyle(.orange)
                }
                if hasUnconfirmedExecution(record.id) { Text("The execution request could not be confirmed. Reopen the operation and inspect the authority and journal before taking another action.").foregroundStyle(.orange) }
                if canWithdrawExecution, let execution = record.executionRequest, ["queued", "review_superseded"].contains(execution.status) {
                    Button(withdrawalPending ? "Withdrawing…" : "Withdraw execution request") { Task { await submitWithdrawal(operation: record) } }.disabled(withdrawalPending || unavailable || loading)
                    Text("Withdrawal is accepted only before the controller claims the request. It does not stop an effect or release a fence.").font(.caption)
                }
                if canRetireClaim, let execution = record.executionRequest, execution.status == "dispatch_unconfirmed", execution.claim != nil,
                   record.reservationObservation == nil, record.admissionObservation == nil, record.executionDispatch == nil, record.effectStart == nil {
                    Button(withdrawalPending ? "Retiring claim…" : "Retire unreserved claim") { Task { await submitClaimRetirement(operation: record) } }.disabled(withdrawalPending || unavailable || loading)
                    Text("The authority atomically checks for a reservation, admission, dispatch or start. A concurrent reservation can win. This does not stop an effect or release a fence.").font(.caption)
                }
                if withdrawalErrorID == record.id { Text(record.action == "reconcile_external_removal" ? "Withdrawal could not be confirmed. Dispatch or start may exist; reopen the operation and inspect both fences." : "Withdrawal or claim retirement could not be confirmed. Reopen the operation and inspect its evidence.").foregroundStyle(.orange) }
                if let execution = record.executionRequest {
                    Text(execution.status == "queued" ? "Execution request queued; controller activity is unconfirmed. Any recorded check is historical." : execution.status == "withdrawn" ? (execution.retiredClaim != nil ? "Execution request withdrawn after the unreserved claim was retired. No effect was cancelled and no fence was released; create a new operation for another request." : "Execution request withdrawn before claim. No effect was cancelled and no fence was released; create a new operation for another request.") : execution.status == "review_superseded" ? "The reviewed approval was replaced before this request was claimed. Create a new operation for the current review." : record.effectStart != nil ? "The controller claimed execution; the start evidence is shown below." : record.admissionObservation != nil ? "The controller claimed execution and backend admission was recorded. No effect start is recorded; inspect the admission and fence evidence before the next action." : record.reservationObservation?.status == "held" ? "The controller claimed execution and the target reservation was observed held. Admission is not recorded; inspect the operation and journal before any retry." : "The controller claimed execution; dispatch is unconfirmed. Inspect the operation and journal before any retry.")
                    if !execution.reviewCurrent && execution.claim != nil { Text("The selected review has changed; the claim remains unconfirmed.") }
                    if let claim = execution.claim { LabeledContent("Execution attempt", value: claim.attemptId) }
                }
                if let diagnostic = record.terminalDiagnostic, record.scopedTerminalObservation == nil {
                    Text("Terminal verification could not be confirmed at \(diagnostic.recordedAt). Check the verifier, credentials, state and provider evidence; reopen the operation. Do not repeat the effect based on this diagnostic.")
                }
                if let returned = record.executionReturned, record.scopedTerminalObservation == nil {
                    Text("The controller reported the effect returned at \(returned.recordedAt). Infrastructure scope has not been independently verified, workload readiness has not been checked. This report does not release a fence.")
                }
                if let dispatch = record.executionDispatch, record.effectStart == nil {
                    Text("Dispatch prepared at \(dispatch.recordedAt); delivery and effect are unconfirmed. Inspect the executor and journal before any recovery. Do not resend.")
                }
                if record.executionRequest?.status == "queued", let observation = record.executionPreflight {
                    Text("Last controller check at \(observation.recordedAt): \(LifecyclePreflightPresentation.description(for: observation.detail ?? observation.code)). This is a historical observation; reopen the operation for current progress.")
                }
                if canLaunchPlan && record.action != "reconcile_external_removal" && record.phase == "requested" && record.planSelection == nil && record.planLaunch == nil {
                    if manualPlanTargetChecked && LifecycleManualPlanTarget.isWorkStaging(manualPlanTarget, targetID: record.targetId) {
                        Button(planLaunchPending ? "Requesting…" : "Request plan launch") { Task { await submitPlanLaunch(operationID: record.id) } }
                            .disabled(planLaunchPending || hasUnconfirmed(record.id, kind: .planLaunch) || !canRecordUnconfirmed(record.id, kind: .planLaunch) || unavailable || loading)
                    } else {
                        Text(manualPlanTargetChecked ? "Plan launch is unavailable until the work-staging target is confirmed." : "Checking the registered target for plan launch…")
                    }
                }
                if !isContainedLocalPlanning && (canLaunchPlan || canSelectPlan) && record.action != "reconcile_external_removal" && record.phase == "requested" && record.planSelection == nil && record.planLaunch == nil && manualPlanTargetChecked && !LifecycleManualPlanTarget.isWorkStaging(manualPlanTarget, targetID: record.targetId) && record.targetId.range(of: "^tgt_[0-9a-f]{64}$", options: .regularExpression) != nil {
                    Button("Recheck registered target") { Task { await refreshManualPlanTarget() } }
                }
                if hasUnconfirmed(record.id, kind: .planLaunch) { Text("The plan launch request could not be confirmed. Reopen the operation and inspect the authority and GitHub before taking another action.").foregroundStyle(.orange) }
                if let launch = record.planLaunch {
                    Text(launch.status == "queued" ? "Plan launch queued; waiting for the controller." : launch.status == "dispatch_unconfirmed" ? "Plan launch claimed; dispatch is unconfirmed. Check GitHub and the controller before starting another run." : launch.status == "dispatch_reported" ? "The launcher reported a GitHub run; independent verification is still required." : "A plan run has been selected; selection alone does not establish which dispatch created it.")
                    if let report = launch.report, let url = URL(string: "https://github.com/antiartificial/norn-fleet/actions/runs/\(report.runId)") { Link("Reported run \(report.runId)", destination: url) }
                    if let claim = launch.claim { LabeledContent("Plan launch attempt", value: claim.attemptId) }
                }
                if let selection = record.planSelection {
                    LabeledContent(isContainedLocalPlanning ? "Disposable local plan run" : "Protected plan run", value: "\(selection.planRunId) · selected \(selection.requestedAt)")
                    Text(isContainedLocalPlanning
                         ? (record.lifecyclePlanReview == nil ? "Irreversible local selection recorded. This disposable evidence does not approve, execute, or authorize a protected run." : "The disposable local review is recorded below. The irreversible selection does not approve, execute, or authorize a protected run.")
                         : (record.lifecyclePlanReview == nil ? "Selection recorded. This does not approve or apply the plan." : "The review is recorded below. Selection does not approve or apply the plan."))
                    if let verification = record.planVerification {
                        if let claim = verification.claim, let attempt = claim.attemptId, let generation = claim.generation { LabeledContent("Verification attempt", value: "\(generation) · \(attempt)") }
                        if let diagnostic = verification.diagnostic {
                            Text(diagnostic.code == "plan_state_review_required"
                                ? "At \(diagnostic.recordedAt), the verifier reported a state change requiring separate review, such as drift, an import, a resource move or a deposed instance. Full source and state verification did not complete. No plan review or approval was recorded; inspect the protected plan. This report does not authorize a state change."
                                : diagnostic.code == "plan_inputs_changed"
                                ? "At \(diagnostic.recordedAt), the verifier reported that an input changed during plan verification. No plan review or approval was recorded. Inspect the operation, target, source and current state before preparing another plan."
                                : "At \(diagnostic.recordedAt), the verifier reported that the candidate has failed, unresolved or unsupported checks. Full source and state verification did not complete. Inspect the protected plan and create a new operation with a corrected plan; this is not approval.")
                        }
                        Text(verification.status == "queued" ? "Plan verification queued; waiting for the verifier." : verification.status == "retry_queued" ? "Retry queued; the previous verification attempt is fenced." : verification.status == "review_recorded" ? "Verified plan review recorded." : verification.diagnostic != nil ? "No verified plan review was recorded." : "Verifier claimed the request; dispatch or review is unconfirmed. Reopen this operation and inspect the verifier before retrying.")
                        if canRetryPlan, verification.status == "dispatch_unconfirmed", verification.diagnostic == nil, let attempt = verification.claim?.attemptId {
                            Button("Retry plan verification") { Task { await submitPlanRetry(operationID: record.id, runID: selection.planRunId, attemptID: attempt) } }
                                .disabled(planVerificationPending || !pendingVerificationJSON.isEmpty || unavailable || loading)
                        }
                    } else if canVerifyPlan && record.phase == "requested" {
                        Button(isContainedLocalPlanning ? "Request disposable local plan verification" : "Request plan verification") { Task { await submitPlanVerification(operationID: record.id, runID: selection.planRunId) } }.disabled(planVerificationPending || !pendingVerificationJSON.isEmpty || unavailable || loading)
                    }
                } else if canSelectPlan && record.action != "reconcile_external_removal" && record.phase == "requested" {
                    Text(isContainedLocalPlanning ? "Select disposable local evidence" : "Prepare a plan").font(.headline)
                    if !isContainedLocalPlanning, record.planLaunch == nil, !planLaunchPending, !hasUnconfirmed(record.id, kind: .planLaunch), !unavailable, !loading, manualPlanTargetChecked,
                       LifecycleManualPlanTarget.isWorkStaging(manualPlanTarget, targetID: record.targetId), UUID(uuidString: record.id)?.uuidString.lowercased() == record.id,
                       record.sourceCommit.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil,
                       ["install", "change", "refresh", "teardown"].contains(record.action) {
                        Text("No plan has been selected or dispatched by Norn. For this confirmed work-staging target, once the protected workflow is published and configured, run it only if protected main currently points to source revision \(record.sourceCommit); this client has not verified main. Set fleet_environment to staging/nyc3, lifecycle_operation_id to \(record.id), and lifecycle_action to \(record.action). If main has moved, inspect the operation before creating a request for the intended revision.")
                        Link("Open GitHub plan workflow", destination: URL(string: "https://github.com/antiartificial/norn-fleet/actions/workflows/plan.yml")!)
                    } else if !isContainedLocalPlanning && record.planLaunch == nil && !planLaunchPending && !hasUnconfirmed(record.id, kind: .planLaunch) && !unavailable && !loading && !manualPlanTargetChecked {
                        Text("Checking the registered target for plan guidance…")
                    } else if !isContainedLocalPlanning && record.planLaunch == nil && !planLaunchPending && !hasUnconfirmed(record.id, kind: .planLaunch) && !unavailable && !loading {
                        Text("Plan creation guidance is unavailable for this operation. Confirm its identity and target with the authority.")
                    }
                    Text(isContainedLocalPlanning
                         ? "Enter a positive safe-integer local run ID. Selection is irreversible for this operation. It records disposable local evidence only; it does not identify, launch, approve, or authorize a protected GitHub run."
                         : (runDraftKey?.reported == nil
                            ? "After the run succeeds, enter its run ID. Selection is permanent for this operation. Request verification next."
                            : "Check that the reported run succeeded in GitHub. Its ID is filled in below. Selection is permanent for this operation. Request independent verification next."))
                    HStack {
                        TextField(isContainedLocalPlanning ? "Disposable local run ID" : "Protected plan run ID", text: $planRun)
                        Button(isContainedLocalPlanning ? "Select disposable local plan run" : "Select plan run") { Task { await submitPlanSelection(operationID: record.id) } }
                            .disabled(planSelectionPending || !pendingPlanSelectionJSON.isEmpty || unavailable || loading || LifecycleRunDraftKey.runID(planRun) == nil)
                    }
                    Text("This fixes the run for this operation. It does not dispatch, approve, or apply it.")
                }
                if let stages = record.stageRequests, !stages.isEmpty {
                    Text("Requested stages").font(.headline)
                    ForEach(stages, id: \.request.stage) { stage in
                        LabeledContent(stage.request.stage, value: stage.status == "queued" ? (stage.request.stage == "admit" ? admissionWait(stage.waitObservation) : stage.request.stage == "refresh-inputs" ? (stage.waitObservation == nil ? "Queued; refresh input readiness is unconfirmed." : "The verifier reported that refresh input readiness was unavailable or unconfirmed; current readiness is unknown.") : stage.request.stage == "plan" ? planWait(stage.waitObservation) : "Queued; waiting for the verifier.") : stage.status == "evidence_recorded" ? (stage.request.stage == "refresh-inputs" ? "The verifier reported private refresh inputs prepared. This historical report does not approve a plan or establish current state. Request plan preparation next. The verifier checks that a saved candidate or enabled planner is ready before dispatch." : "Stage evidence recorded.") : stage.status == "dispatch_unconfirmed" && stage.progress != nil && stage.observation == nil ? planProgress(stage) : "\(stageDiagnostic(stage.observation?.code)) Dispatch or evidence is unconfirmed; inspect the operation and journal before retrying.")
                    }
                }
                if canRequestStages && record.action == "reconcile_external_removal" {
                    let requested = Set((record.stageRequests ?? []).map(\.request.stage))
                    let candidates: [(String, String)] = [
                        ("refresh-inputs", "Prepare refresh inputs"), ("plan", "Request plan preparation"), ("reserve", "Request target reservation"),
                        ("approval-request", "Request approval preparation"), ("admit", "Request admission check")
                    ].filter { stage, _ in
                        guard !requested.contains(stage) else { return false }
                        switch stage {
                        case "refresh-inputs": return canRequestRefreshInputs && record.phase == "requested"
                        case "plan": return record.phase == "requested"
                        case "reserve": return record.phase == "planned" && record.planReview != nil && record.reservationObservation == nil
                        case "approval-request": return record.reservationObservation?.status == "held" && record.approvalRequest == nil
                        case "admit": return record.reservationObservation?.status == "held" && record.approvalRequest?.binding.spacesWriterKeySHA256 != nil && record.approvalRequest?.binding.sourceManifestSHA256 != nil && record.admissionObservation == nil
                        default: return false
                        }
                    }
                    if !candidates.isEmpty {
                        Text("Preparation controls").font(.headline)
                        Text("These requests queue a verifier check. They do not approve or apply a plan. Admission requires the independent owner signature and protected GitHub review.")
                        ForEach(candidates, id: \.0) { stage, label in
                            Button(label) { Task { await submitStage(operationID: record.id, stage: stage) } }.disabled(stagePending || unavailable || loading)
                        }
                    }
                    if stageErrors.contains(where: { $0.operationID == record.id }) { Text("The stage request could not be confirmed. Refresh this operation and inspect its stage and evidence before retrying.").foregroundStyle(.orange) }
                }
                if let reservation = record.reservationObservation {
                    if reservation.status == "held" {
                        Text("Target fence observed held at \(reservation.observedAt ?? "") · generation \(reservation.fenceGeneration ?? 0) · authority epoch \(reservation.authorityEpoch ?? 0). This check does not authorize an apply.")
                    } else {
                        Label("The current target reservation could not be verified. Inspect the fence before any action.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                }
                if let start = record.effectStart {
                    if start.status == "outcome_unknown" {
                        Label("Start recorded; effect outcome unknown. Inspect the journal, fence, provider and state evidence before any retry.", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    } else if start.status == "scope_verified" {
                        Label(record.workloadObservation == nil
                            ? "Reviewed state and provider scope verified at the terminal observation; current state may have changed. Workload readiness has not been checked; this receipt does not release either fence."
                            : "Reviewed state and provider scope verified at the terminal observation; current state may have changed. A historical scoped application response is recorded below, but current workload health and readiness are unknown. Neither receipt releases a fence.", systemImage: "checkmark.circle")
                    } else {
                        Label(record.terminalObservation?.contractReport != nil
                            ? "Post-state and provider absence verified at the terminal observation; current state may have changed. The terminal verifier reported the Fleet contract check passed for the reviewed plan and post-state. This does not release the fence or prove protected destroy."
                            : "Post-state and provider absence verified at the terminal observation; current state may have changed. This receipt does not record whether the Fleet contract check was verified. It does not release the fence or prove protected destroy.", systemImage: "checkmark.circle")
                    }
                    LabeledContent("Start recorded", value: "\(start.recordedAt) · fence generation \(start.fenceGeneration) · authority epoch \(start.authorityEpoch)")
                }
                if let terminal = record.terminalObservation {
                    LabeledContent("Post-state", value: "\(terminal.postLineage) · serial \(terminal.postSerial) · version \(terminal.postBackendVersionId)")
                    LabeledContent("Terminal evidence", value: terminal.terminalEvidenceSha256)
                    if let version = terminal.postVersion, let first = terminal.firstProviderZeroSha256, let second = terminal.secondProviderZeroSha256 {
                        LabeledContent("State format version", value: String(version))
                        LabeledContent("Provider absence observation digests", value: "\(first)\n\(second)")
                    } else {
                        Text("State format and provider observation digests are unavailable; the locked recovery read requires a newer authority.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let terminal = record.scopedTerminalObservation {
                    LabeledContent("Verified post-state", value: "\(terminal.postLineage) · serial \(terminal.postSerial) · version \(terminal.postBackendVersionId)")
                    LabeledContent("Terminal evidence", value: terminal.terminalEvidenceSha256)
                }
                if let observation = record.workloadObservation {
                    LabeledContent("Historical application response", value: observation.observedAt)
                    Text("At that time, the application answered the verified scoped request. Contract \(observation.contractSha256); observation \(observation.observationSha256); nonce \(observation.nonceSha256); response \(observation.responseSha256). Current application health and readiness are unknown. This evidence does not authorize apply or release either fence.")
                        .font(.caption)
                }
                if canChallenge, record.phase == "planned", let review = record.lifecyclePlanReview, !review.resources.contains(where: { $0.change == "unknown" }), record.approvalChallenge == nil {
                    Button(isContainedLocalPlanning ? "Request disposable local approval challenge" : "Prepare approval handoff") { Task { await submitApprovalChallenge(operationID:record.id) } }.disabled(challengePending || unavailable || loading)
                    if isContainedLocalPlanning {
                        Text("This challenge is disposable local evidence only. It is not approval and cannot enable execution.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if challengeErrors.contains(record.id) { Text("The approval handoff could not be confirmed. Reopen the operation before retrying.").foregroundStyle(.secondary) }
                if let challenge = record.approvalChallenge {
                    LabeledContent("Approval challenge", value:challenge.bindingSha256)
                    if canReadContainedBotRequest && NornClient.isContainedQualification(record) {
                        Button(botRequestLoading ? "Refreshing bot request…" : "Refresh bot request status") {
                            Task { await refreshContainedBotRequest(record) }
                        }
                        .disabled(botRequestLoading || unavailable || loading)
                        if let request = botRequest,
                           botRequestKey == containedBotRequestKey(record),
                           request.operationId == record.id,
                           request.targetId == record.targetId,
                           request.challengeSha256 == challenge.bindingSha256 {
                            LabeledContent("Bot request run", value: String(request.requestRunId))
                            LabeledContent("Observed", value: Date(timeIntervalSince1970: Double(request.observedUnixMicros) / 1_000_000).formatted(date: .abbreviated, time: .standard))
                            Text("The bot requested review. An independent human decision is still required.")
                                .font(.caption)
                        } else if botRequestError {
                            Text("The bot request could not be confirmed. No request status is being shown.")
                                .font(.caption).foregroundStyle(.orange)
                        } else {
                            Text("Refresh to check whether the bot requested review.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } else if NornClient.isContainedQualification(record) {
                        Text("Bot request status is unavailable: the server did not advertise the exact compatible route or this principal lacks api:read and platform:operate.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if NornClient.isApprovedContainedOperation(record) {
                        if startHistoryAccess.supported {
                            Button(startHistoryLoading ? "Refreshing local start history…" : "Refresh local start history") {
                                Task { await refreshContainedStartHistory(record) }
                            }
                            .disabled(startHistoryLoading || unavailable || loading)
                            if let history = startHistory, startHistoryKey == containedStartHistoryKey(record) {
                                LabeledContent("Historical admission", value: history.admission.recordedAt.formatted(date: .abbreviated, time: .standard))
                                if let start = history.start {
                                    LabeledContent("Historical start", value: start.recordedAt.formatted(date: .abbreviated, time: .standard))
                                }
                                if let observed = history.observed {
                                    LabeledContent("Historical observation", value: observed.recordedAt.formatted(date: .abbreviated, time: .standard))
                                }
                                Text("Operator-only local review history. This contiguous historical prefix does not authorize apply, release a fence, prove completion, or establish current workload readiness.")
                                    .font(.caption)
                            } else if startHistoryError {
                                Text("Local start history could not be confirmed. No historical result is being shown.")
                                    .font(.caption).foregroundStyle(.orange)
                            } else {
                                Text("Refresh to read operator-only historical admission and start evidence.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        } else {
                            Text("Local start history is unavailable: the authority did not advertise the exact compatible route or this principal lacks explicit api:read and platform:operate scopes.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if let denial = record.approvalDenial {
                        Text("Denied at \(denial.evidence.observedAt). Execution is blocked. Start a new operation for a revised plan.")
                    } else if record.effectStart == nil {
                        Text("The challenge itself is not approval. State must be checked again before execution.")
                        if LifecycleManualPlanTarget.isWorkStagingReview(challenge.binding, targetID: record.targetId) {
                            Text("Verify the bot request on protected main and the reviewed revision. As antiartificial, run the same workflow with decision approve or deny, request_run_id set to the bot run ID, and binding_sha256 set to \(challenge.bindingSha256). Submit only the successful approval run ID within 30 minutes.")
                            if let url=URL(string:"https://github.com/antiartificial/norn-fleet/actions/workflows/work-staging-lifecycle-review.yml") { Link("Open protected GitHub review", destination:url) }
                        } else if !NornClient.isContainedQualification(record) {
                            Text("Work-staging review guidance is unavailable for this target or source revision. Confirm the appropriate protected review path.")
                        }
                    } else {
                        Text("This is the historical review binding for the recorded start.")
                    }
                    if let selection=record.approvalReviewSelection {
                        LabeledContent("GitHub review run",value:"\(selection.reviewRunId)")
                        if let url=URL(string:"https://github.com/antiartificial/norn-fleet/actions/runs/\(selection.reviewRunId)") { Link("Open selected review run",destination:url) }
                        if let review=record.approvalReview { Text(record.effectStart == nil ? "Independently verified at \(review.observedAt). This does not authorize execution; fresh state verification is required." : record.effectStart?.status == "scope_verified" ? "Independently verified at \(review.observedAt). The reviewed scope was verified; current workload readiness is not established." : "Independently verified at \(review.observedAt). The start outcome is unconfirmed.") }
                        else if record.approvalDenial == nil { Text("Selected; independent verification is not yet recorded. Check the GitHub review and verifier.") }
                    }
                    if record.reservationObservation != nil && record.effectStart == nil {
                        Text("Review selection is locked while the target reservation exists or cannot be confirmed.")
                    }
                    if canSelectReview && record.approvalDenial == nil && LifecycleManualPlanTarget.isWorkStagingReview(challenge.binding, targetID: record.targetId) && record.effectStart == nil && record.reservationObservation == nil {
                        HStack {
                            TextField("GitHub review run ID",text:$reviewRun)
                            Button(record.approvalReviewSelection == nil ? "Select review run" : "Select replacement review") { Task { await submitApprovalReview(operationID:record.id,challenge:challenge.bindingSha256,prior:record.approvalReviewSelection?.reviewRunId ?? 0) } }.disabled(reviewPending || !pendingReviewJSON.isEmpty || unavailable || loading || LifecycleRunDraftKey.runID(reviewRun) == nil || LifecycleRunDraftKey.runID(reviewRun) == record.approvalReviewSelection?.reviewRunId)
                        }
                        Text("Selection queues read-only verification. A replacement names the current run and fences its late result.").font(.caption)
                    }

                }
                if let inspection = record.lifecycleInterruptionInspection {
                    LabeledContent("Lifecycle interruption inspection", value: "\(inspection.request.attemptId) · \(inspection.status)")
                    if inspection.status == "inspection_unconfirmed" { Text("The inspector claimed this request; its observation is unconfirmed.") }
                    if inspection.status == "inspection_failed" || inspection.status == "publication_unconfirmed" { Text("The inspection could not be confirmed. Reopen the operation before requesting a replacement.") }
                }
                if let observation = record.lifecycleInterruptionObservation {
                    let e = observation.evidence
                    Text("At \(e.observedAt), the inspector observed \(e.authorityStartObserved ? "an authority start" : "no authority start") and \(e.journalStartObserved ? "a journal start" : "no journal start"). State: \(e.stateRelation.replacingOccurrences(of:"_",with:" ")); records \(LifecycleInterruptionPresentation.records(terminal: e.authorityTerminalObserved, journalStart: e.journalStartObserved, consistent: e.observationsConsistent)) at that observation.")
                    Text("Next inspection: \(LifecycleInterruptionPresentation.next(terminal: e.authorityTerminalObserved, journalStart: e.journalStartObserved, recorded: e.nextAction, state: e.stateRelation)). This historical observation does not authorize retry or release either fence. Workload readiness was not checked.")
                }
                if canInspectLifecycleInterruption, record.action != "reconcile_external_removal", record.admissionObservation != nil, record.reservationObservation?.status == "held", record.lifecycleInterruptionInspection?.status != "queued" {
                    Button(record.lifecycleInterruptionInspection == nil ? "Inspect interrupted lifecycle operation" : "Request another interruption inspection") { Task { await submitInterruption(operationID: record.id, replaces: record.lifecycleInterruptionInspection?.request.attemptId ?? "") } }
                        .disabled(interruptionPending || unavailable || loading)
                }
                if let inspection = record.interruptionInspection {
                    LabeledContent("Interruption inspection", value: "\(inspection.request.attemptId) · \(inspection.status)")
                    if inspection.status == "inspection_unconfirmed" { Text("The inspector claimed this request; its observation is unconfirmed.") }
                    if inspection.status == "inspection_failed" || inspection.status == "publication_unconfirmed" { Text("The inspection could not be confirmed. Reopen the operation before requesting a replacement.") }
                }
                if let observation = record.interruptionObservation {
                    let e = observation.evidence
                    Text("At \(e.observedAt), the inspector observed \(e.authorityStartObserved ? "an authority start" : "no authority start") and \(e.journalStartObserved ? "a journal start" : "no journal start"). State: \(e.stateRelation.replacingOccurrences(of:"_",with:" ")); records \(LifecycleInterruptionPresentation.records(terminal: e.authorityTerminalObserved, journalStart: e.journalStartObserved, consistent: e.observationsConsistent)) at that observation.")
                    Text("Next inspection: \(LifecycleInterruptionPresentation.next(terminal: e.authorityTerminalObserved, journalStart: e.journalStartObserved, recorded: e.nextAction, state: e.stateRelation)). This historical observation does not authorize retry or release either fence, and does not establish provider absence.")
                }
                if canInspectInterruption, record.action == "reconcile_external_removal", record.admissionObservation != nil, record.reservationObservation?.status == "held", record.interruptionInspection?.status != "queued" {
                    Button(record.interruptionInspection == nil ? "Inspect interrupted reconciliation" : "Request another interruption inspection") { Task { await submitInterruption(operationID: record.id, replaces: record.interruptionInspection?.request.attemptId ?? "") } }
                        .disabled(interruptionPending || unavailable || loading)
                }
                if interruptionErrorID == record.id && pendingInterruptionJSON.isEmpty { Text(inspectionPendingMessage(pendingInterruptionJSON, label: "interruption inspection")).foregroundStyle(.orange) }
                if interruptionSupersededID == record.id { Text("A different interruption inspection attempt is current. The earlier request was not confirmed; review the current attempt before taking another action.").foregroundStyle(.orange) }
                if let inspection = record.inspection {
                    LabeledContent("Inspection attempt", value: "\(inspection.request.attemptId) · \(inspection.status)")
                    if inspection.status == "inspection_unconfirmed" { Text("The inspector claimed this request, but its outcome is unconfirmed. Reopen the operation or request a replacement inspection.") }
                    if inspection.status == "inspection_failed" { Text("Inspection failed. Check the inspector and request a replacement.") }
                    if inspection.status == "publication_unconfirmed" { Text("Publication could not be confirmed. Inspect the attempt before requesting a replacement.") }
                }
                if canInspect, record.backendObservation != nil, record.reservationObservation?.status == "held", record.inspection?.status != "queued" {
                    Button(record.inspection == nil ? "Request release preflight" : "Request another inspection") { Task { await submitInspection(operationID: record.id, replaces: record.inspection?.request.attemptId ?? "") } }
                        .disabled(inspectionPending || unavailable || loading)
                }
                if inspectionErrorID == record.id && pendingInspectionJSON.isEmpty { Text(inspectionPendingMessage(pendingInspectionJSON, label: "inspection")).foregroundStyle(.secondary) }
                if inspectionSupersededID == record.id { Text("A different inspection attempt is current. The earlier request was not confirmed; review the current attempt before taking another action.").foregroundStyle(.orange) }
                if let backend = record.backendObservation {
                    LabeledContent("Backend journal", value: "Recorded \(backend.journalCompletedAt). Fence held when observed \(backend.recordedAt) · generation \(backend.writerGeneration). This is not a current fence status.")
                }
                if let preflight = record.releasePreflightObservation {
                    LabeledContent("Release preflight", value: "Observed \(preflight.observedAt) · recorded \(preflight.recordedAt) · attempt \(preflight.attemptId). The inspector reported the executor isolated, the selected writer key and native lock absent, and both fences held. \(preflight.visibleWritableKeyCount.map { "The account census found \($0) visible write-capable key(s). " } ?? "")Credential issuance, in-flight writes and current conditions remain unconfirmed; this does not authorize release.")
                }
                if let handoff = record.handoffObservation {
                    LabeledContent("Handoff intent", value: "Observed \(handoff.observedAt) · recorded \(handoff.recordedAt) · attempt \(handoff.handoffAttemptId). The inspector reported the backend fence held during the observation. Current conditions are unconfirmed; this does not release a fence or authorize an effect. Inspect the current fences and journal before recovery.")
                }
                if let review = record.planReview {
                    Text("Reviewed resources").font(.headline)
                    Text("These resources were reported externally absent; the plan removes their state entries.")
                    ForEach(review.resources, id: \.address) { resource in
                        LabeledContent(resource.address, value: "\(resource.type) · \(resource.id)")
                    }
                    Text("Database scope").font(.headline)
                    if review.databaseAddresses.isEmpty { Text("No database resources in this review.") }
                    else { ForEach(review.databaseAddresses, id: \.self) { address in Text(address) } }
                    ForEach(review.outputs, id: \.name) { output in
                        LabeledContent(output.name, value: output.sensitive ? "Sensitive values redacted" : "\(output.beforeJson ?? "") → \(output.afterJson ?? "")")
                    }
                }
                if let review = record.lifecyclePlanReview {
                    Text("Lifecycle plan review").font(.headline)
                    Text(review.outcome == "no_changes" ? "The verified plan reports no changes." : review.outcome == "unknown" ? "The plan contains unknown details; inspect them before approval." : "The plan contains the changes below.")
                    Text("Selected topology fields are shown below; review the protected plan for the complete provider diff.")
                    ForEach(review.resources, id: \.address) { resource in
                        LabeledContent(resource.address, value: "\(resource.type) · \(resource.change)\(resource.beforeId.map { " · before \($0)" } ?? "")\(resource.afterId.map { " · after \($0)" } ?? (["create", "replace"].contains(resource.change) ? " · after identity unknown" : ""))")
                        ForEach(resource.topologyDetails ?? [], id: \.field) { detail in
                            LabeledContent(detail.field, value: "\(detail.beforeJson) → \(detail.afterUnknown == true ? "unknown until execution" : (detail.afterJson ?? ""))")
                        }
                    }
                    Text("Database scope").font(.headline)
                    if review.databaseAddresses.isEmpty { Text("No database resources in this review.") }
                    else { ForEach(review.databaseAddresses, id: \.self) { address in Text(address) } }
                    ForEach(review.outputs, id: \.name) { output in
                        LabeledContent(output.name, value: output.sensitive ? (output.afterUnknown == true ? "Sensitive values redacted · after value unknown" : "Sensitive values redacted") : "\(output.beforeJson ?? "") → \(output.afterUnknown == true ? "unknown until execution" : (output.afterJson ?? ""))")
                    }
                }
                if let approval = record.approvalObservation, let url = URL(string: approval.githubRunUrl) {
                    Text("Independent owner and GitHub review observed \(approval.recordedAt); this observation is valid until \(approval.expiresAt). \(approval.expired ? "This observation has expired." : "Fresh protected checks are required before any new effect.")")
                    Link("Open GitHub review", destination: url)
                }
                if let request = record.approvalRequest {
                    Text("Approval request recorded \(request.recordedAt). \(record.approvalObservation == nil && record.admissionObservation == nil ? "No admission observation is recorded here. Owner signature and GitHub protected review are required before admission; if admission was attempted, inspect the backend journal before retrying." : "Fresh verification is required before any new effect.")")
                    Text("Independent writer and credential-issuer containment is required for admission and throughout execution. This record does not establish current containment readiness.")
                    LabeledContent("Review binding", value: request.approvalBindingSHA256)
                    LabeledContent("Executor", value: "\(request.binding.hostId) · \(request.binding.invocationId)")
                    LabeledContent("Spaces writer key ID digest", value: request.binding.spacesWriterKeySHA256 ?? "Not recorded; create a new reconciliation operation to prepare a new approval.")
                    LabeledContent("Initialized source manifest digest", value: request.binding.sourceManifestSHA256 ?? "Not recorded; inspect any held fences before creating a new reconciliation operation and approval.")
                    if request.binding.spacesWriterKeySHA256 != nil, request.binding.sourceManifestSHA256 != nil, record.admissionObservation == nil && record.approvalObservation == nil {
                        if LifecycleManualPlanTarget.isWorkStagingExternalReview(request.binding, targetID: record.targetId, account: record.plan?.account, source: record.sourceCommit),
                           let url = URL(string: "https://github.com/antiartificial/norn-fleet/actions/workflows/work-staging-external-removal-review.yml") {
                            Text("Verify the bot request on protected main and the reviewed revision. As antiartificial, run the same workflow with decision approve or deny, request_run_id set to the bot run ID, and binding_sha256 set to \(request.approvalBindingSHA256). Submit only the successful approval run ID within 30 minutes.")
                            Link("Open protected review workflow", destination: url)
                        } else {
                            Text("Work-staging reconciliation review guidance is unavailable for this target or source revision. Confirm the appropriate protected review path.")
                        }
                    }
                }
                if let admission = record.admissionObservation {
                    Text("Backend admission recorded \(admission.journalAdmittedAt) · generation \(admission.writerGeneration) · \(admission.expired ? "admission expired" : "expires \(admission.journalExpiresAt)"). Fence \(admission.backendFenceHeldAtObservation ? "was held" : "was not confirmed held") when observed \(admission.observedAt); current fence state is not established by this record.")
                    if canRequestExternalExecution, record.action == "reconcile_external_removal", record.phase == "planned", record.approvalRequest?.binding.sourceManifestSHA256 != nil, !admission.expired, admission.backendFenceHeldAtObservation, record.reservationObservation?.status == "held", record.externalRemovalExecutionRequest == nil, record.effectStart == nil {
                        Button(executionPending ? "Recording…" : "Record reconciliation execution request") { Task { await submitExternalExecution(operation: record) } }
                            .disabled(executionPending || hasUnconfirmedExecution(record.id) || !canRecordUnconfirmed(record.id, kind: .externalExecution) || unavailable || loading)
                        Text("This records a request only. A separately configured verifier and protected checks are required.")
                    }
                }
                if let withdrawal = record.externalRemovalExecutionWithdrawal {
                    Text("Reconciliation execution request withdrawn at \(withdrawal.withdrawnAt) before dispatch and start. Withdrawal does not release fences; inspect their current status and recover separately.")
                }
                if canWithdrawExternalExecution, record.externalRemovalExecutionRequest != nil, record.externalRemovalExecutionWithdrawal == nil, record.externalRemovalExecutionDispatch == nil, record.effectStart == nil {
                    Button(withdrawalPending ? "Withdrawing…" : "Withdraw reconciliation request") { Task { await submitExternalWithdrawal(operation: record) } }.disabled(withdrawalPending || unavailable || loading)
                    Text("Withdrawal does not release fences. A dispatch or start that wins the race cannot be withdrawn.").font(.caption)
                }
                if let request = record.externalRemovalExecutionRequest, record.externalRemovalExecutionWithdrawal == nil, record.externalRemovalExecutionDispatch == nil {
                    Text("Reconciliation execution requested at \(request.requestedAt). No dispatch is recorded; \(record.externalRemovalExecutionPreflight == nil ? "a separately configured verifier is required." : "the latest controller observation is shown below.")")
                }
                if let preflight = record.externalRemovalExecutionPreflight, record.externalRemovalExecutionWithdrawal == nil, record.externalRemovalExecutionDispatch == nil {
                    let descriptions = ["authority_unconfirmed":"the operation or reservation could not be confirmed", "admission_expired":"the backend admission had expired", "containment_unavailable":"the writer and credential-issuer containment implementation was unavailable", "containment_unconfirmed":"writer and credential-issuer containment could not be confirmed", "executor_unavailable":"executor readiness could not be confirmed; check the executor listener and its readiness checks", "executor_not_ready":"the executor reported it was not ready; check its runtime and containment readiness"]
                    Text("At \(preflight.recordedAt), the controller reported \(descriptions[preflight.code] ?? "that readiness could not be confirmed"). This is a historical observation; current readiness remains unconfirmed.")
                }
                if let dispatch = record.externalRemovalExecutionDispatch, record.effectStart == nil {
                    Text("Reconciliation dispatch recorded at \(dispatch.recordedAt); delivery and effect are unconfirmed. Inspect the executor and journal before recovery. Do not resend.")
                }
                if record.phase == "planned" && record.effectStart == nil && record.approvalObservation == nil && record.approvalRequest == nil && record.approvalChallenge == nil {
                    Text("Plan recorded. Approval has not been recorded.")
                }
                LabeledContent("Operation", value: record.id)
                LabeledContent("Target", value: record.targetId)
                LabeledContent("Source revision", value: record.sourceCommit)
                if let plan = record.plan {
                    LabeledContent("Plan digest", value: plan.digest)
                    if let overlay = plan.teardownOverlaySha256 {
                        LabeledContent("Teardown source overlay", value: overlay)
                        Text("Execution is not yet qualified.")
                    }
                    if let manifest = plan.sourceManifestSha256 {
                        LabeledContent("Initialized source manifest", value: manifest)
                        Text("Execution binding requires separate verification.")
                    }
                    LabeledContent("Provider account", value: plan.account)
                    LabeledContent("State", value: plan.state.absent == true ? "No prior state object" : "\(plan.state.lineage) · serial \(plan.state.serial) · version \(plan.state.backendVersion)")
                }
                if let approval = record.approvalSha256, !approval.isEmpty {
                    LabeledContent("Approval", value: "\(approval) · expires \(record.approvalExpiresAt ?? "time unavailable")")
                }
                if let attempt = record.attemptId, !attempt.isEmpty { LabeledContent("Attempt", value: attempt) }
                if let evidence = record.evidenceSha256, !evidence.isEmpty { LabeledContent("Terminal evidence", value: evidence) }
                if record.phase == "requested" { Text("A request is recorded. No plan or provider effect is implied.") }
                if record.phase == "uncertain" { Text("Inspect the attempt, fence, provider and state evidence before any retry.") }
            }
        }
        .textSelection(.enabled)
        .task(id: directoryCursor) { if canBrowse { await refreshDirectory() } }
        .task(id: targetCursor) { if canBrowseTargets { await refreshTargets() } }
        .task(id: "\(selectedID)|\(record?.targetId ?? "")") {
            await refreshManualPlanTarget()
        }
        .task(id: selectedID) {
            draft = selectedID
            guard !selectedID.isEmpty else { return }
            while !Task.isCancelled {
                await refresh()
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
    }

    private func canSubmit(operationID: String) -> Bool {
        LifecycleActionEligibility.canSubmit(operationID: operationID, selectedID: selectedID, loading: loading, unavailable: unavailable)
    }

    private var isContainedLocalPlanning: Bool {
        canSelectPlan && canVerifyPlan && canChallenge && !canRequest && !canLaunchPlan
    }

    private func hasUnconfirmed(_ operationID: String, kind: LifecycleUnconfirmedRequest.Kind) -> Bool {
        guard let pending = try? LifecycleUnconfirmedRequest.decodeStored(unconfirmedRequestsJSON) else { return true }
        return pending.contains(.init(authority: authority, operation: operationID, kind: kind))
    }

    private func hasUnconfirmedExecution(_ operationID: String) -> Bool {
        hasUnconfirmed(operationID, kind: .execution) || hasUnconfirmed(operationID, kind: .externalExecution)
    }

    private func canRecordUnconfirmed(_ operationID: String, kind: LifecycleUnconfirmedRequest.Kind) -> Bool {
        guard var pending = try? LifecycleUnconfirmedRequest.decodeStored(unconfirmedRequestsJSON), pending.count < 128,
              pending.insert(.init(authority: authority, operation: operationID, kind: kind)).inserted else { return false }
        return (try? LifecycleUnconfirmedRequest.encodeStored(pending)) != nil
    }

    private func recordUnconfirmed(_ operationID: String, kind: LifecycleUnconfirmedRequest.Kind) -> Bool {
        guard var pending = try? LifecycleUnconfirmedRequest.decodeStored(unconfirmedRequestsJSON) else { return false }
        guard pending.insert(.init(authority: authority, operation: operationID, kind: kind)).inserted,
              let encoded = try? LifecycleUnconfirmedRequest.encodeStored(pending) else { return false }
        unconfirmedRequestsJSON = encoded
        return true
    }

    private func confirmUnconfirmed(_ operationID: String, kind: LifecycleUnconfirmedRequest.Kind) {
        guard var pending = try? LifecycleUnconfirmedRequest.decodeStored(unconfirmedRequestsJSON),
              pending.remove(.init(authority: authority, operation: operationID, kind: kind)) != nil,
              let encoded = try? LifecycleUnconfirmedRequest.encodeStored(pending) else { return }
        unconfirmedRequestsJSON = encoded
    }

    private func submitApprovalReview(operationID:String,challenge:String,prior:UInt64) async {
        guard !reviewPending, pendingReviewJSON.isEmpty, canSubmit(operationID: operationID), let current=record, current.id == operationID,
              let binding=current.approvalChallenge?.binding, current.approvalChallenge?.bindingSha256 == challenge,
              LifecycleManualPlanTarget.isWorkStagingReview(binding, targetID: current.targetId),
              runDraftKey == LifecycleRunDraftKey(current, authority: authority, context: issueContext()),
              let run=LifecycleRunDraftKey.runID(reviewRun),run != prior,let context=issueContext(),
              let encoded = try? LifecycleStoredReview(authority: authority, operation: operationID, challenge: challenge, runID: run, replacesRunID: prior).encoded() else {return}
        pendingReviewJSON = encoded
        reviewPending=true;defer {reviewPending=false}
        do { _ = try await selectReview(operationID,challenge,run,prior,authority,context); if issueContext() == context && selectedID == operationID { reviewRun="" } } catch { }
        guard issueContext() == context, selectedID == operationID else { return }
        await refresh()
    }

    private func submitApprovalChallenge(operationID: String) async {
        guard !challengePending, canSubmit(operationID: operationID), let context=issueContext() else { return }
        challengePending = true
        defer { challengePending = false }
        do { _ = try await prepareApproval(operationID,authority,context); guard issueContext() == context else { return }; challengeErrors.remove(operationID) }
        catch { guard issueContext() == context else { return }; challengeErrors.insert(operationID) }
        guard issueContext() == context, selectedID == operationID else { return }
        await refresh()
    }

    private func inspectionPendingMessage(_ raw: String, label: String) -> String {
        guard let pending = try? LifecyclePendingInspection.decodeStored(raw) else {
            return "The local \(label) request could not be read or confirmed. Inspect authority records before attempting another request."
        }
        if pending.authority != authority {
            return "An unconfirmed \(label) request belongs to another authority. Reconnect to that authority and inspect the operation before retrying."
        }
        if pending.operation != selectedID {
            return "An unconfirmed \(label) request belongs to operation \(pending.operation). Reopen that operation before requesting another inspection."
        }
        return "The \(label) request is unconfirmed. Reopen the operation and inspect its current attempt before retrying."
    }

    private func submitInterruption(operationID: String, replaces: String) async {
        guard !interruptionPending, canSubmit(operationID: operationID), let context = issueContext() else { return }
        let pending: LifecyclePendingInspection?
        do { pending = try LifecyclePendingInspection.decodeStored(pendingInterruptionJSON) }
        catch { interruptionErrorID = operationID; return }
        if let pending, (pending.authority != authority || pending.operation != operationID || pending.replaces != replaces) { interruptionErrorID = operationID; return }
        let item = pending ?? LifecyclePendingInspection(authority: authority, operation: operationID, attempt: UUID().uuidString.lowercased(), replaces: replaces)
        guard let data = try? JSONEncoder().encode(item), let encoded = String(data:data,encoding:.utf8) else { interruptionErrorID = operationID; return }
        pendingInterruptionJSON = encoded
        interruptionSupersededID = nil
        interruptionPending = true
        defer { interruptionPending = false }
        do {
            guard let record, record.id == operationID else { throw NornClientError.invalidResponse }
            if record.action == "reconcile_external_removal" { _ = try await inspectInterruption(operationID,item.attempt,replaces,authority,context) }
            else { _ = try await inspectLifecycleInterruption(operationID,item.attempt,replaces,authority,context) }
            guard LifecyclePendingResponseFence.permits(issued: context, current: issueContext(), original: item,
                    retained: try? LifecyclePendingInspection.decodeStored(pendingInterruptionJSON)) else { return }
            pendingInterruptionJSON = ""; guard selectedID == operationID else { return }; interruptionErrorID = nil; interruptionSupersededID = nil
        }
        catch { guard issueContext() == context, selectedID == operationID else { return }; interruptionErrorID = operationID }
        await refresh()
    }

    private func submitInspection(operationID: String, replaces: String) async {
        guard !inspectionPending, canSubmit(operationID: operationID), let context = issueContext() else { return }
        let pending: LifecyclePendingInspection?
        do { pending = try LifecyclePendingInspection.decodeStored(pendingInspectionJSON) }
        catch { inspectionErrorID = operationID; return }
        if let pending, (pending.authority != authority || pending.operation != operationID || pending.replaces != replaces) { inspectionErrorID = operationID; return }
        let item = pending ?? LifecyclePendingInspection(authority: authority, operation: operationID, attempt: UUID().uuidString.lowercased(), replaces: replaces)
        guard let data = try? JSONEncoder().encode(item), let encoded = String(data:data,encoding:.utf8) else { inspectionErrorID = operationID; return }
        pendingInspectionJSON = encoded
        inspectionSupersededID = nil
        inspectionPending = true
        defer { inspectionPending = false }
        do {
            _ = try await inspect(operationID,item.attempt,replaces,authority,context)
            guard LifecyclePendingResponseFence.permits(issued: context, current: issueContext(), original: item,
                    retained: try? LifecyclePendingInspection.decodeStored(pendingInspectionJSON)) else { return }
            pendingInspectionJSON = ""; guard selectedID == operationID else { return }; inspectionErrorID = nil; inspectionSupersededID = nil
        }
        catch { guard issueContext() == context, selectedID == operationID else { return }; inspectionErrorID = operationID }
        await refresh()
    }

    private func submitStage(operationID: String, stage: String) async {
        guard !stagePending, canSubmit(operationID: operationID), let context = issueContext() else { return }
        stagePending = true
        defer { stagePending = false }
        let pending = LifecyclePendingStage(operationID: operationID, stage: stage)
        do {
            _ = try await requestStage(operationID, stage, authority, context)
            guard issueContext() == context else { return }
            stageErrors.remove(pending)
        } catch { guard issueContext() == context else { return }; stageErrors.insert(pending) }
        guard issueContext() == context, selectedID == operationID else { return }
        await refresh()
    }

    private func submitPlanSelection(operationID: String) async {
        guard let current = record, current.id == operationID, current.planSelection == nil,
              runDraftKey == LifecycleRunDraftKey(current, authority: authority, context: issueContext()),
              !planSelectionPending, pendingPlanSelectionJSON.isEmpty, canSubmit(operationID: operationID), let runID = LifecycleRunDraftKey.runID(planRun), let context = issueContext(),
              let encoded = try? LifecycleStoredPlanSelection(authority: authority, operation: operationID, runID: runID).encoded() else { return }
        pendingPlanSelectionJSON = encoded
        planSelectionPending = true
        defer { planSelectionPending = false }
        do { _ = try await selectPlan(operationID, runID, authority, context) } catch { }
        guard issueContext() == context, selectedID == operationID else { return }
        await refresh()
    }

    private func submitWithdrawal(operation: NornFleetLifecycleRecord) async {
        guard !withdrawalPending, canSubmit(operationID: operation.id), let context = issueContext() else { return }
        withdrawalPending = true
        defer { withdrawalPending = false }
        do { _ = try await withdrawExecution(operation, authority, context); guard issueContext() == context, selectedID == operation.id else { return }; withdrawalErrorID = nil }
        catch { guard issueContext() == context, selectedID == operation.id else { return }; withdrawalErrorID = operation.id }
        await refresh()
    }

    private func submitClaimRetirement(operation: NornFleetLifecycleRecord) async {
        guard !withdrawalPending, canSubmit(operationID: operation.id), let context = issueContext() else { return }
        withdrawalPending = true
        defer { withdrawalPending = false }
        do { _ = try await retireClaim(operation, authority, context); guard issueContext() == context, selectedID == operation.id else { return }; withdrawalErrorID = nil }
        catch { guard issueContext() == context, selectedID == operation.id else { return }; withdrawalErrorID = operation.id }
        await refresh()
    }

    private func submitExecution(operation: NornFleetLifecycleRecord) async {
        guard !executionPending, !hasUnconfirmedExecution(operation.id), canRecordUnconfirmed(operation.id, kind: .execution), canSubmit(operationID: operation.id), let context = issueContext() else { return }
        guard recordUnconfirmed(operation.id, kind: .execution) else { return }
        executionPending = true
        defer { executionPending = false }
        do { _ = try await requestExecution(operation, authority, context) } catch { }
        guard issueContext() == context, selectedID == operation.id else { return }
        await refresh()
    }

    private func submitExternalWithdrawal(operation: NornFleetLifecycleRecord) async {
        guard !withdrawalPending, canSubmit(operationID: operation.id), let context = issueContext() else { return }
        withdrawalPending = true
        defer { withdrawalPending = false }
        do { _ = try await withdrawExternalExecution(operation, authority, context); guard issueContext() == context, selectedID == operation.id else { return }; withdrawalErrorID = nil }
        catch { guard issueContext() == context, selectedID == operation.id else { return }; withdrawalErrorID = operation.id }
        await refresh()
    }

    private func submitExternalExecution(operation: NornFleetLifecycleRecord) async {
        guard !executionPending, !hasUnconfirmedExecution(operation.id), canRecordUnconfirmed(operation.id, kind: .externalExecution), canSubmit(operationID: operation.id), let context = issueContext() else { return }
        guard recordUnconfirmed(operation.id, kind: .externalExecution) else { return }
        executionPending = true
        defer { executionPending = false }
        do { _ = try await requestExternalExecution(operation, authority, context) } catch { }
        guard issueContext() == context, selectedID == operation.id else { return }
        await refresh()
    }

    private func submitPlanLaunch(operationID: String) async {
        guard !planLaunchPending, canRecordUnconfirmed(operationID, kind: .planLaunch), canSubmit(operationID: operationID),
              let current = record, current.id == operationID, manualPlanTargetChecked,
              LifecycleManualPlanTarget.isWorkStaging(manualPlanTarget, targetID: current.targetId), let context = issueContext() else { return }
        guard recordUnconfirmed(operationID, kind: .planLaunch) else { return }
        planLaunchPending = true
        defer { planLaunchPending = false }
        do { _ = try await launchPlan(operationID, authority, context) } catch { }
        guard issueContext() == context, selectedID == operationID else { return }
        await refresh()
    }

    private func submitPlanVerification(operationID: String, runID: UInt64) async {
        guard !planVerificationPending, pendingVerificationJSON.isEmpty, canSubmit(operationID: operationID), let context = issueContext(),
              let encoded = try? LifecycleStoredVerification(authority: authority, operation: operationID, runID: runID, previousAttemptID: "").encoded() else { return }
        pendingVerificationJSON = encoded
        planVerificationPending = true
        defer { planVerificationPending = false }
        do { _ = try await verifyPlan(operationID, runID, authority, context) } catch { }
        guard issueContext() == context, selectedID == operationID else { return }
        await refresh()
    }

    private func submitPlanRetry(operationID: String, runID: UInt64, attemptID: String) async {
        guard !planVerificationPending, pendingVerificationJSON.isEmpty, canSubmit(operationID: operationID), let context = issueContext(),
              let encoded = try? LifecycleStoredVerification(authority: authority, operation: operationID, runID: runID, previousAttemptID: attemptID).encoded() else { return }
        pendingVerificationJSON = encoded
        planVerificationPending = true
        defer { planVerificationPending = false }
        do { _ = try await retryPlan(operationID, runID, attemptID, authority, context) } catch { }
        guard issueContext() == context, selectedID == operationID else { return }
        await refresh()
    }

    private func planProgress(_ stage: NornFleetLifecycleRecord.Stage) -> String {
        guard let progress = stage.progress else { return "Dispatch is unconfirmed." }
        let freshness = stage.progressRecent == true ? "The heartbeat was recent when this record was read." : "Current controller activity is unconfirmed."
        return "At \(progress.recordedAt), the controller reported monitoring the broker request. \(freshness) Broker acceptance and plan completion remain unconfirmed."
    }

    private func planWait(_ wait: NornFleetLifecycleRecord.Stage.WaitObservation?) -> String {
        guard let wait else { return "Queued; waiting for the verifier and confirmed plan readiness." }
        let reason: String
        switch wait.code {
        case "broker_auth_rejected": reason = "the verifier broker rejected its credential"
        case "broker_credential_unavailable": reason = "the verifier broker credential could not be read"
        case "implementation_unavailable": reason = "plan inputs, a candidate, or an enabled planner were unavailable"
        default: reason = "plan readiness could not be confirmed"
        }
        return "At \(wait.recordedAt), \(reason). This is historical; current readiness is unknown."
    }

    private func admissionWait(_ wait: NornFleetLifecycleRecord.Stage.WaitObservation?) -> String {
        guard let wait else { return "Queued; verifier and containment implementation availability are not confirmed by this record." }
        let reason = wait.code == "implementation_unavailable" ? "reported the containment implementation unavailable" : "could not confirm containment implementation availability"
        return "At \(wait.recordedAt), the verifier \(reason). This is historical; current readiness is unconfirmed."
    }

    private func stageDiagnostic(_ code: String?) -> String {
        switch code {
        case "broker_auth_rejected": "The local broker returned an authentication rejection."
        case "broker_credential_unavailable": "The broker credential could not be read."
        case "broker_transport_unconfirmed": "The local verifier connection was not confirmed."
        case "broker_response_unconfirmed": "The local verifier response could not be confirmed."
        default: ""
        }
    }

    @ViewBuilder private var targetControls: some View {
        if !pendingTargetJSON.isEmpty {
            Text("An unconfirmed target registration is retained on this device. Inspect the authority or retry with the same credential.")
                .foregroundStyle(.orange)
        }
        DisclosureGroup("Register an environment target", isExpanded: $targetRegistrationExpanded) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Register a DigitalOcean account, state location and alias. The identity and alias are retained; this does not create infrastructure.")
                if let pendingTarget {
                    Text("Unconfirmed target registration · \(pendingTarget.request.providerAccount)")
                    Text("Retry with the same credential used for the original request.")
                    LabeledContent("State backend", value: pendingTarget.request.stateBackend)
                    LabeledContent("Alias", value: pendingTarget.request.aliases.joined(separator: ", "))
                    LabeledContent("Retry key", value: pendingTarget.key)
                    if pendingTarget.authority != authority { Text("The server address changed. Inspect the original authority before clearing this registration.").foregroundStyle(.orange) }
                    if !LifecycleRequestActorBinding.canRetry(pendingTarget.actorBinding, supported: canBindTargetActor) {
                        Text("The original registration identity cannot be confirmed on this connection. Inspect the authority before clearing it.").foregroundStyle(.orange)
                    }
                    Button("Retry exact registration") { startTargetSubmission(pendingTarget) }
                        .disabled(!canRegisterTarget || targetSubmitting || selectingTarget || submitting || pendingTarget.authority != authority || !LifecycleRequestActorBinding.canRetry(pendingTarget.actorBinding, supported: canBindTargetActor))
                    Button("Clear unresolved registration…") { confirmClearTarget = true }.disabled(targetSubmitting)
                        .confirmationDialog("Clear the retained registration key?", isPresented: $confirmClearTarget) {
                            Button("Clear registration", role: .destructive) { pendingTargetJSON = ""; targetError = false }
                        } message: { Text("Inspect the original authority first. The target may have been registered even if its response was lost.") }
                } else if !pendingTargetJSON.isEmpty {
                    Text("The retained registration cannot be read. Inspect the authority before clearing local application data.").foregroundStyle(.orange)
                } else {
                    TextField("Provider account", text: $targetAccount)
                    TextField("State backend URI (s3://bucket/path)", text: $targetBackend)
                    TextField("Target alias (environment:staging/nyc3)", text: $targetAlias)
                    Button(targetSubmitting ? "Registering…" : "Register target") { prepareTarget() }
                        .disabled(!canRegisterTarget || targetSubmitting || selectingTarget || submitting || authority.isEmpty || NornFleetTargetRegistration.make(account: targetAccount, backend: targetBackend, alias: targetAlias) == nil)
                }
                if targetError { Text("Registration or its readback could not be confirmed. Retry the exact registration with the same credential, or inspect the authority before changing credentials.").foregroundStyle(.orange) }
                if let registeredTargetID { Text("Target registered and identity confirmed: \(registeredTargetID). Review the target ID in the request below.") }
            }
        }
        .onAppear { if !pendingTargetJSON.isEmpty { targetRegistrationExpanded = true } }
        .onChange(of: pendingTargetJSON) { _, value in
            if !value.isEmpty { targetRegistrationExpanded = true }
        }
    }

    @MainActor private func prepareTarget() {
        guard pendingTargetJSON.isEmpty, canRegisterTarget, !targetSubmitting, !selectingTarget, !submitting,
              let request = NornFleetTargetRegistration.make(account: targetAccount, backend: targetBackend, alias: targetAlias),
              let context = issueContext(), context.profileID == profileID, setupGate.begin(.registration) else { return }
        let expectedAuthority = authority
        Task {
            do {
                let binding = canBindTargetActor ? try await readTargetActor(expectedAuthority, context).actorSha256 : nil
                guard !Task.isCancelled, issueContext() == context, pendingTargetJSON.isEmpty, expectedAuthority == authority,
                      LifecycleRequestActorBinding.canRetry(binding, supported: canBindTargetActor) else { setupGate.finish(.registration); return }
                let value = PendingTarget(authority: expectedAuthority, request: request, key: UUID().uuidString.lowercased(), actorBinding: binding)
                guard value.isValid else { throw NornClientError.invalidResponse }
                let bytes = try JSONEncoder().encode(value)
                guard let encoded = String(data: bytes, encoding: .utf8) else { throw NornClientError.invalidResponse }
                pendingTargetJSON = encoded
                setupGate.finish(.registration)
                startTargetSubmission(value)
            } catch {
                setupGate.finish(.registration)
                targetError = true
            }
        }
    }

    @MainActor private func startTargetSubmission(_ value: PendingTarget) {
        guard canRegisterTarget, !targetSubmitting, !selectingTarget, !submitting, value.authority == authority,
              LifecycleRequestActorBinding.canRetry(value.actorBinding, supported: canBindTargetActor) else { return }
        guard setupGate.begin(.registration) else { return }
        Task { await submitTarget(value) }
    }

    @MainActor private func submitTarget(_ value: PendingTarget) async {
        defer { setupGate.finish(.registration) }
        guard canRegisterTarget, value.authority == authority, let context = issueContext(), context.profileID == profileID else { return }
        do {
            let observed: NornFleetRegisteredTarget
            if let binding = value.actorBinding {
                observed = try await registerTargetBound(value.request, value.key, binding, value.authority, context)
            } else {
                observed = try await registerTarget(value.request, value.key, value.authority, context)
            }
            guard !Task.isCancelled, LifecyclePendingResponseFence.permits(issued: context, current: issueContext(),
                    original: value, retained: PendingTarget.decodeStored(pendingTargetJSON)) else { return }
            target = observed.targetId
            draftHandoff = nil
            registeredTargetID = observed.targetId
            pendingTargetJSON = ""
            targetError = false
            if canBrowseTargets {
                targetHistory = []
                targetCursor = ""
                await refreshTargets()
            }
        } catch { if issueContext() == context { targetError = true } }
    }

    @ViewBuilder private var requestControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Record a lifecycle request").font(.subheadline.weight(.semibold))
            Text("This records an intent only. It does not create a plan or change infrastructure.")
            if let pending {
                Text("Unconfirmed request: \(pending.request.action) · \(pending.request.targetId)")
                Text("Retry with the same credential used for the original request.")
                LabeledContent("Source revision", value: pending.request.sourceCommit)
                LabeledContent("Retry key", value: pending.key)
                if pending.authority != authority {
                    Text("The server address changed. Inspect the original authority before clearing this request.").foregroundStyle(.orange)
                }
                if !LifecycleRequestActorBinding.canRetry(pending.actorBinding, supported: canBindRequestActor) {
                    Text("The original request identity cannot be confirmed on this connection. Inspect the authority before clearing the retained request.").foregroundStyle(.orange)
                }
                Button("Retry exact request") { startSubmission(pending) }
                    .disabled(!canRequest || submitting || selectingTarget || targetSubmitting || pending.authority != authority || !LifecycleRequestActorBinding.canRetry(pending.actorBinding, supported: canBindRequestActor))
                Button("Clear unresolved request…") { confirmClear = true }.disabled(submitting)
                    .confirmationDialog("Clear the retained retry key?", isPresented: $confirmClear) {
                        Button("Clear request", role: .destructive) { pendingJSON = ""; requestError = false }
                    } message: {
                        Text("Inspect the original authority first. A request may have been recorded even if its response was lost.")
                    }
            } else if !pendingJSON.isEmpty {
                Text("The retained request cannot be read. Inspect the authority before clearing local application data.").foregroundStyle(.orange)
            } else {
                TextField("Registered target ID", text: Binding(get: { target }, set: { target = $0; registeredTargetID = nil; draftHandoff = nil }))
                    .disabled(selectingTarget || targetSubmitting || submitting)
                Picker("Action", selection: Binding(get: { action }, set: { action = $0; draftHandoff = nil })) {
                    Text("Install").tag("install")
                    Text("Change").tag("change")
                    Text("Refresh").tag("refresh")
                    Text("Teardown").tag("teardown")
                    Text("Reconcile external removal").tag("reconcile_external_removal")
                }
                TextField("Source commit (40 lowercase hex characters)", text: $source)
                if let handoff = draftHandoff {
                    Text("Preparing a new change from operation \(handoff.operationID). Review and merge the proposed document, then enter the new commit. The original operation remains bound to its original commit. Preparing this form sends no request. Norn does not automatically verify that the new commit contains the draft.")
                        .font(.caption)
                    if !draftHandoffPermitsRequest {
                        Text("Enter a different commit on the same authority and connection to continue.").foregroundStyle(.orange)
                    }
                }
                if action == "change" {
                    Text("Prepare the topology or configuration change in the Fleet repository, then enter its reviewed commit. This form records the request; it does not edit configuration. Work-staging planning requires that revision on protected main when the plan is dispatched.")
                        .font(.caption)
                }
                Button(submitting ? "Recording…" : "Record request") { prepareRequest() }
                    .disabled(!canRequest || submitting || selectingTarget || targetSubmitting || authority.isEmpty || !draftHandoffPermitsRequest ||
                              target.range(of: "^tgt_[0-9a-f]{64}$", options: .regularExpression) == nil ||
                              source.range(of: "^[0-9a-f]{40}$", options: .regularExpression) == nil)
            }
            if requestError {
                Text("The request could not be confirmed. Retry the exact request with the same credential, or inspect the authority before changing credentials.").foregroundStyle(.orange)
            }
        }
    }

    private var draftHandoffPermitsRequest: Bool {
        guard let handoff = draftHandoff else { return true }
        return handoff.permits(target: target, action: action, source: source, authority: authority, context: issueContext())
    }

    @MainActor private func prepareRequest() {
        guard pendingJSON.isEmpty, canRequest, !submitting, !selectingTarget, !targetSubmitting,
              draftHandoffPermitsRequest, let context = issueContext(), context.profileID == profileID, setupGate.begin(.request) else { return }
        let body = NornFleetLifecycleRequest(targetId: target, action: action, sourceCommit: source)
        let expectedAuthority = authority
        Task {
            do {
                let binding = canBindRequestActor ? try await readRequestActor(expectedAuthority, context).actorSha256 : nil
                guard !Task.isCancelled, issueContext() == context, pendingJSON.isEmpty, expectedAuthority == authority,
                      body.targetId == target, body.action == action, body.sourceCommit == source, draftHandoffPermitsRequest,
                      LifecycleRequestActorBinding.canRetry(binding, supported: canBindRequestActor) else { setupGate.finish(.request); return }
                let value = Pending(authority: expectedAuthority, request: body, key: UUID().uuidString.lowercased(), actorBinding: binding)
                guard value.isValid else { throw NornClientError.invalidResponse }
                let bytes = try JSONEncoder().encode(value)
                guard let encoded = String(data: bytes, encoding: .utf8) else { throw NornClientError.invalidResponse }
                pendingJSON = encoded
                setupGate.finish(.request)
                startSubmission(value)
            } catch {
                setupGate.finish(.request)
                requestError = true
            }
        }
    }

    @MainActor private func startSubmission(_ value: Pending) {
        guard canRequest, !submitting, !selectingTarget, !targetSubmitting, value.authority == authority,
              LifecycleRequestActorBinding.canRetry(value.actorBinding, supported: canBindRequestActor) else { return }
        guard setupGate.begin(.request) else { return }
        Task { await submit(value) }
    }

    @MainActor private func submit(_ value: Pending) async {
        defer { setupGate.finish(.request) }
        guard canRequest, value.authority == authority, let context = issueContext(),
              context.profileID == profileID else { return }
        do {
            let result: NornFleetLifecycleRecord
            if let binding = value.actorBinding {
                result = try await requestBound(value.request, value.key, binding, value.authority, context)
            } else {
                result = try await request(value.request, value.key, value.authority, context)
            }
            guard !Task.isCancelled, LifecyclePendingResponseFence.permits(issued: context, current: issueContext(),
                    original: value, retained: Pending.decodeStored(pendingJSON)) else { return }
            operationReads.invalidate()
            loading = false
            selectedID = result.id
            draft = result.id
            runDraftKey = nil
            planRun = ""
            reviewRun = ""
            record = result
            lastChecked = nil
            unavailable = false
            pendingJSON = ""
            draftHandoff = nil
            requestError = false
            await refresh()
            if canBrowse { directoryHistory = []; directoryCursor = ""; await refreshDirectory() }
        } catch { if issueContext() == context { requestError = true } }
    }

    @MainActor private func refreshDirectory() async {
        let cursor = directoryCursor
        directoryLoading = true
        await directoryReads.perform({ try await list(cursor) }) { result in
            guard directoryCursor == cursor else { return }
            directoryLoading = false
            if case .success(let page) = result {
                directory = page
                directoryDisplayedCursor = cursor
                directoryUnavailable = false
            } else {
                directory = nil
                directoryDisplayedCursor = nil
                directoryUnavailable = true
            }
        }
    }

    @MainActor private func refreshTargets() async {
        let cursor = targetCursor
        targetDirectoryLoading = true
        await targetDirectoryReads.perform({ try await listTargets(cursor) }) { result in
            guard targetCursor == cursor else { return }
            targetDirectoryLoading = false
            if case .success(let page) = result {
                targetDirectory = page
                targetDisplayedCursor = cursor
                targetDirectoryUnavailable = false
            } else {
                targetDirectory = nil
                targetDisplayedCursor = nil
                targetDirectoryUnavailable = true
            }
        }
    }

    @MainActor private func refreshManualPlanTarget() async {
        manualPlanTargetReads.invalidate()
        manualPlanTarget = nil
        manualPlanTargetChecked = false
        guard !isContainedLocalPlanning, (canSelectPlan || canLaunchPlan), let current = record, current.id == selectedID,
              current.phase == "requested", current.action != "reconcile_external_removal",
              current.targetId.range(of: "^tgt_[0-9a-f]{64}$", options: .regularExpression) != nil else {
            manualPlanTargetChecked = true
            return
        }
        let id = current.id, targetID = current.targetId
        await manualPlanTargetReads.perform({ try await readTarget(targetID) }) { result in
            guard selectedID == id, record?.targetId == targetID else { return }
            manualPlanTarget = try? result.get()
            manualPlanTargetChecked = true
        }
    }

    @MainActor private func startChoosingTarget(_ item: NornFleetTargetDirectory.Entry) {
        guard canRequest, !selectingTarget, !targetSubmitting, !submitting, !targetDirectoryUnavailable else { return }
        guard setupGate.begin(.selection) else { return }
        Task { await chooseTarget(item) }
    }

    @MainActor private func chooseTarget(_ item: NornFleetTargetDirectory.Entry) async {
        defer { setupGate.finish(.selection) }
        do {
            let current = try await readTarget(item.targetId)
            guard !Task.isCancelled, current.targetId == item.targetId, current.provider == item.provider,
                  current.providerAccount == item.providerAccount, current.stateBackend == item.stateBackend,
                  Set(item.aliases).isSubset(of: Set(current.aliases)) else { throw NornClientError.invalidResponse }
            target = current.targetId
            draftHandoff = nil
            registeredTargetID = nil
            targetSelectionError = false
        } catch {
            guard !Task.isCancelled else { return }
            targetSelectionError = true
        }
    }

    @MainActor private func refresh() async {
        let id = selectedID
        let context = issueContext()
        guard !id.isEmpty else { return }
        loading = true
        await operationReads.perform({ try await load(id) }) { result in
            guard selectedID == id, issueContext() == context else { return }
            loading = false
            guard case .success(let value) = result else {
                unavailable = true
                return
            }
            let key = LifecycleRunDraftKey(value, authority: authority, context: context)
            let nextBotKey = containedBotRequestKey(value)
            if nextBotKey != botRequestKey {
                botRequest = nil
                botRequestKey = nil
                botRequestError = false
            }
            let nextStartHistoryKey = containedStartHistoryKey(value)
            if nextStartHistoryKey != startHistoryKey {
                startHistory = nil
                startHistoryKey = nil
                startHistoryError = false
            }
            if key != runDraftKey {
                planRun = key.reported.map { String($0) } ?? ""
                reviewRun = ""
                runDraftKey = key
            }
            record = value
            lastChecked = Date()
            if value.planLaunch != nil { confirmUnconfirmed(id, kind: .planLaunch) }
            if value.executionRequest != nil { confirmUnconfirmed(id, kind: .execution) }
            if value.externalRemovalExecutionRequest != nil { confirmUnconfirmed(id, kind: .externalExecution) }
            if let pending = try? LifecycleStoredPlanSelection.decodeStored(pendingPlanSelectionJSON),
               pending.isConfirmed(authority: authority, operation: id, runID: value.planSelection?.planRunId) {
                pendingPlanSelectionJSON = ""
            }
            let confirmedRetry = value.planVerification?.status == "retry_queued" ? value.planVerification?.retry?.previousAttemptId : value.planVerification?.claimedRetry?.previousAttemptId
            let claimedRetry = value.planVerification?.claimedRetry?.previousAttemptId
            if let pending = try? LifecycleStoredVerification.decodeStored(pendingVerificationJSON),
               pending.isConfirmed(authority: authority, operation: id, runID: value.planVerification?.request.planRunId, previousAttemptID: confirmedRetry) ||
               pending.isConfirmed(authority: authority, operation: id, runID: value.planVerification?.request.planRunId, previousAttemptID: claimedRetry) {
                pendingVerificationJSON = ""
            }
            if value.approvalChallenge != nil { challengeErrors.remove(id) }
            if let pending = try? LifecycleStoredReview.decodeStored(pendingReviewJSON),
               pending.isConfirmed(authority: authority, operation: id, challenge: value.approvalReviewSelection?.challengeSha256, runID: value.approvalReviewSelection?.reviewRunId, replacesRunID: value.approvalReviewSelection?.replacesReviewRunId) {
                pendingReviewJSON = ""
            }
            if (value.executionRequest?.status == "withdrawn" || value.externalRemovalExecutionWithdrawal != nil), withdrawalErrorID == id { withdrawalErrorID = nil }
            stageErrors = stageErrors.filter { !$0.isConfirmed(operationID: id, stages: value.stageRequests?.map(\.request.stage) ?? []) }
            if let pending = try? LifecyclePendingInspection.decodeStored(pendingInterruptionJSON), pending.authority == authority, pending.operation == id {
                let current = (value.interruptionInspection ?? value.lifecycleInterruptionInspection)?.request.attemptId
                switch LifecycleAttemptReadback.assess(attempt: pending.attempt, replaces: pending.replaces, current: current) {
                case .confirmed:
                    pendingInterruptionJSON = ""; interruptionErrorID = nil; interruptionSupersededID = nil
                case .superseded:
                    pendingInterruptionJSON = ""; interruptionErrorID = nil; interruptionSupersededID = id
                case .unconfirmed: break
                }
            }
            if let pending = try? LifecyclePendingInspection.decodeStored(pendingInspectionJSON), pending.authority == authority, pending.operation == id {
                switch LifecycleAttemptReadback.assess(attempt: pending.attempt, replaces: pending.replaces, current: value.inspection?.request.attemptId) {
                case .confirmed:
                    pendingInspectionJSON = ""; inspectionErrorID = nil; inspectionSupersededID = nil
                case .superseded:
                    pendingInspectionJSON = ""; inspectionErrorID = nil; inspectionSupersededID = id
                case .unconfirmed: break
                }
            }
            unavailable = false
        }
    }

    private func containedBotRequestKey(_ value: NornFleetLifecycleRecord) -> String? {
        guard NornClient.isContainedQualification(value), let challenge = value.approvalChallenge else { return nil }
        return "\(value.id):\(value.targetId):\(challenge.bindingSha256)"
    }

    private func containedStartHistoryKey(_ value: NornFleetLifecycleRecord) -> String? {
        guard NornClient.isApprovedContainedOperation(value), let review = value.approvalReview else { return nil }
        return "\(value.id):\(value.targetId):\(review.challengeSha256):\(review.reviewRunId)"
    }

    @MainActor private func refreshContainedStartHistory(_ value: NornFleetLifecycleRecord) async {
        guard startHistoryAccess.supported, !startHistoryLoading,
              record?.id == value.id, let expectedKey = containedStartHistoryKey(value) else { return }
        startHistoryLoading = true
        startHistory = nil
        startHistoryKey = nil
        startHistoryError = false
        defer { startHistoryLoading = false }
        do {
            let result = try await startHistoryAccess.read(value)
            guard let current = record, containedStartHistoryKey(current) == expectedKey,
                  result.matches(operation: current) else { return }
            startHistory = result
            startHistoryKey = expectedKey
        } catch {
            guard let current = record, containedStartHistoryKey(current) == expectedKey else { return }
            startHistory = nil
            startHistoryKey = nil
            startHistoryError = true
        }
    }

    @MainActor private func refreshContainedBotRequest(_ value: NornFleetLifecycleRecord) async {
        guard canReadContainedBotRequest, !botRequestLoading,
              record?.id == value.id, let expectedKey = containedBotRequestKey(value) else { return }
        botRequestLoading = true
        botRequest = nil
        botRequestKey = nil
        botRequestError = false
        defer { botRequestLoading = false }
        do {
            let result = try await readContainedBotRequest(value)
            guard let current = record, current.id == value.id, containedBotRequestKey(current) == expectedKey,
                  result.operationId == value.id, result.targetId == value.targetId,
                  result.challengeSha256 == value.approvalChallenge?.bindingSha256 else { return }
            botRequest = result
            botRequestKey = expectedKey
        } catch {
            guard let current = record, current.id == value.id, containedBotRequestKey(current) == expectedKey else { return }
            botRequest = nil
            botRequestKey = nil
            botRequestError = true
        }
    }
}
