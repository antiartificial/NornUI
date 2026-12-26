import Foundation
import SwiftUI

struct FleetFeatureView: View {
    let inventory: NornFleetInventory
    let plans: [NornOperation]
    let reconciliations: [String: [NornOperation]]
    let runnerAttempts: [String: [NornFleetRunnerAttempt]]
    let githubStatus: NornFleetGitHubStatus
    let snapshot: NornDashboardSnapshot
    let deployments: [NornDeployment]
    let deploymentSteps: [String: [NornDeploymentStep]]
    let deploymentVisibilitySupported: Bool
    let environmentID: String
    let isSupported: Bool
    let canPlan: Bool
	let profileID: UUID?
    let isStale: Bool
    let isRefreshing: Bool
    var isConnectionVerified: Bool = true
    var lifecycleReadSupported: Bool = false
    var lifecycleTopologyDirectorySupported: Bool = false
    var onReadTopologyDirectory: (NornFleetLifecycleRecord, String) async throws -> NornFleetTopologyDirectory = { _, _ in throw NornClientError.invalidResponse }
    var lifecycleTopologyRequestSupported: Bool = false
    var canRequestTopologyDraft: Bool = false
    var onReadTopologyRequest: (NornFleetLifecycleRecord, String) async throws -> NornFleetTopologyRequest = { _, _ in throw NornClientError.invalidResponse }
    var onRequestTopologyDraft: (NornFleetLifecycleRecord, String, NornFleetTopologyRequestChange, String, String, NornMutationContext) async throws -> NornFleetTopologyRequest = { _, _, _, _, _, _ in throw NornClientError.invalidResponse }
    var lifecycleTopologyDiagnosticSupported: Bool = false
    var onReadTopologyDiagnostic: (NornFleetLifecycleRecord, String) async throws -> NornFleetTopologyDiagnostic = { _, _ in throw NornClientError.invalidResponse }
    var lifecycleTopologyDraftSupported: Bool = false
    var onReadTopologyDraft: (NornFleetLifecycleRecord, String) async throws -> NornFleetTopologyDraft = { _, _ in throw NornClientError.invalidResponse }
    var lifecycleDraftRevisionSupported: Bool = false
    var onReadDraftRevision: (NornFleetLifecycleRecord, NornFleetTopologyDraft, String) async throws -> NornFleetDraftRevision = { _, _, _ in throw NornClientError.invalidResponse }
    var lifecycleDraftRevisionRequestSupported: Bool = false
    var canRequestDraftRevision: Bool = false
    var onReadDraftRevisionRequest: (NornFleetLifecycleRecord, NornFleetTopologyDraft, String) async throws -> NornFleetDraftRevisionRequest = { _, _, _ in throw NornClientError.invalidResponse }
    var onRequestDraftRevision: (NornFleetLifecycleRecord, NornFleetTopologyDraft, String, String, String, String, NornMutationContext) async throws -> NornFleetDraftRevisionRequest = { _, _, _, _, _, _, _ in throw NornClientError.invalidResponse }
    var lifecycleControllerPollSupported: Bool = false
    var onReadLifecycleControllerPoll: () async throws -> NornFleetControllerPoll = { throw NornClientError.invalidResponse }
    var draftRevisionPollSupported: Bool = false
    var onReadDraftRevisionPoll: () async throws -> NornFleetDraftRevisionPoll = { throw NornClientError.invalidResponse }
    var markerCandidateSupported: Bool = false
    var markerCandidateCanRequest: Bool = false
    var onRequestMarker: (String, String, String, NornMutationContext) async throws -> NornFleetMarkerRequest = { _, _, _, _ in throw NornClientError.invalidResponse }
    var onReadMarker: (String, String) async throws -> NornFleetMarkerRequest = { _, _ in throw NornClientError.invalidResponse }
    var onReadMarkerReview: (NornFleetMarkerRequest) async throws -> NornFleetMarkerReview = { _ in throw NornClientError.invalidResponse }
    var markerChallengeSupported: Bool = false
    var markerReviewSelectionSupported: Bool = false
    var onReadMarkerChallenge: (NornFleetMarkerReview) async throws -> NornFleetMarkerChallenge = { _ in throw NornClientError.invalidResponse }
    var onRequestMarkerChallenge: (NornFleetMarkerReview, String, NornMutationContext) async throws -> NornFleetMarkerChallenge = { _, _, _ in throw NornClientError.invalidResponse }
    var onReadMarkerSelection: (NornFleetMarkerChallenge) async throws -> NornFleetMarkerReviewSelection = { _ in throw NornClientError.invalidResponse }
    var onSelectMarkerReview: (NornFleetMarkerChallenge, UInt64, UInt64, String, NornMutationContext) async throws -> NornFleetMarkerReviewSelection = { _, _, _, _, _ in throw NornClientError.invalidResponse }
    var onReadMarkerApproval: (NornFleetMarkerChallenge, NornFleetMarkerReviewSelection) async throws -> NornFleetMarkerApprovalObservation = { _, _ in throw NornClientError.invalidResponse }
    var lifecycleDirectorySupported: Bool = false
    var lifecycleTargetDirectorySupported: Bool = false
    var onListLifecycleTargets: (String) async throws -> NornFleetTargetDirectory = { _ in throw NornClientError.invalidResponse }
    var onReadLifecycleTarget: (String) async throws -> NornFleetRegisteredTarget = { _ in throw NornClientError.invalidResponse }
    var onListLifecycle: (String) async throws -> NornFleetLifecycleDirectory = { _ in throw NornClientError.invalidResponse }
    var canReadContainedBotRequest = false
    var onReadContainedBotRequest: (NornFleetLifecycleRecord) async throws -> NornContainedBotRequest = { _ in throw NornClientError.invalidResponse }
    var onReadLifecycle: (String) async throws -> NornFleetLifecycleRecord = { _ in throw NornClientError.invalidResponse }
    var lifecycleRequestSupported: Bool = false
    var lifecycleRequestActorSupported: Bool = false
    var lifecycleTargetRegistrationSupported: Bool = false
    var targetRegistrationActorSupported: Bool = false
    var lifecycleStageRequestSupported: Bool = false
    var lifecycleRefreshInputsSupported: Bool = false
    var lifecyclePlanSelectionSupported: Bool = false
    var lifecycleExecutionRequestSupported: Bool = false
    var lifecycleExecutionWithdrawalSupported: Bool = false
    var lifecycleClaimRetirementSupported: Bool = false
    var externalRemovalExecutionRequestSupported: Bool = false
    var externalRemovalExecutionWithdrawalSupported: Bool = false
    var lifecyclePlanLaunchSupported: Bool = false
    var lifecyclePlanVerificationSupported: Bool = false
    var lifecyclePlanRetrySupported: Bool = false
    var lifecycleInterruptionInspectionSupported: Bool = false
    var reviewedLifecycleInterruptionInspectionSupported: Bool = false
    var lifecycleInspectionSupported: Bool = false
    var lifecycleApprovalChallengeSupported: Bool = false
    var lifecycleApprovalReviewSupported: Bool = false
    var lifecycleAuthority: String = ""
    var onRequestLifecycle: (NornFleetLifecycleRequest, String, String, NornMutationContext) async throws -> NornFleetLifecycleRecord = { _, _, _, _ in throw NornClientError.invalidResponse }
    var onReadLifecycleRequestActor: (String, NornMutationContext) async throws -> NornFleetLifecycleRequestActor = { _, _ in throw NornClientError.invalidResponse }
    var onRequestLifecycleBound: (NornFleetLifecycleRequest, String, String, String, NornMutationContext) async throws -> NornFleetLifecycleRecord = { _, _, _, _, _ in throw NornClientError.invalidResponse }
    var onRegisterLifecycleTarget: (NornFleetTargetRegistration, String, String, NornMutationContext) async throws -> NornFleetRegisteredTarget = { _, _, _, _ in throw NornClientError.invalidResponse }
    var onReadTargetRegistrationActor: (String, NornMutationContext) async throws -> NornFleetTargetRegistrationActor = { _, _ in throw NornClientError.invalidResponse }
    var onRegisterLifecycleTargetBound: (NornFleetTargetRegistration, String, String, String, NornMutationContext) async throws -> NornFleetRegisteredTarget = { _, _, _, _, _ in throw NornClientError.invalidResponse }
    var onRequestLifecycleStage: (String, String, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.Stage = { _, _, _, _ in throw NornClientError.invalidResponse }
    var onSelectLifecyclePlan: (String, UInt64, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.PlanSelection = { _, _, _, _ in throw NornClientError.invalidResponse }
    var onRequestLifecycleExecution: (NornFleetLifecycleRecord, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.ExecutionRequest = { _, _, _ in throw NornClientError.invalidResponse }
    var onWithdrawLifecycleExecution: (NornFleetLifecycleRecord, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.ExecutionRequest = { _, _, _ in throw NornClientError.invalidResponse }
    var onRetireLifecycleClaim: (NornFleetLifecycleRecord, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.ExecutionRequest = { _, _, _ in throw NornClientError.invalidResponse }
    var onWithdrawExternalRemovalExecution: (NornFleetLifecycleRecord, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.ExternalRemovalExecutionWithdrawal = { _, _, _ in throw NornClientError.invalidResponse }
    var onRequestExternalRemovalExecution: (NornFleetLifecycleRecord, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.ExternalRemovalExecutionRequest = { _, _, _ in throw NornClientError.invalidResponse }
    var onRequestLifecyclePlanLaunch: (String, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.PlanLaunch = { _, _, _ in throw NornClientError.invalidResponse }
    var onRequestLifecyclePlanVerification: (String, UInt64, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.PlanVerification = { _, _, _, _ in throw NornClientError.invalidResponse }
    var onSelectLifecycleApprovalReview: (String, String, UInt64, UInt64, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.ApprovalReviewSelection = { _, _, _, _, _, _ in throw NornClientError.invalidResponse }
    var onPrepareLifecycleApproval: (String, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.ApprovalChallenge = { _, _, _ in throw NornClientError.invalidResponse }
    var onRequestLifecycleInterruptionInspection: (String, String, String, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.Inspection = { _, _, _, _, _ in throw NornClientError.invalidResponse }
    var onRequestReviewedLifecycleInterruptionInspection: (String, String, String, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.Inspection = { _, _, _, _, _ in throw NornClientError.invalidResponse }
    var onRequestLifecycleInspection: (String, String, String, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.Inspection = { _, _, _, _, _ in throw NornClientError.invalidResponse }
    var onRetryLifecyclePlanVerification: (String, UInt64, String, String, NornMutationContext) async throws -> NornFleetLifecycleRecord.PlanVerification = { _, _, _, _, _ in throw NornClientError.invalidResponse }
    var resources: [NornFleetResource] = []
    var resourcesError: String? = nil
    var rescanNotice: String? = nil
    var canOperateResources: Bool = false
    var isResourceBusy: Bool = false
    var onRescanResource: (String, NornMutationContext) async -> Void = { _, _ in }
    var onApproveResource: (FleetResourcePresentation.Approval, NornMutationContext) async -> Void = { _, _ in }
    let onRefresh: () -> Void
	let issueMutationContext: () -> NornMutationContext?
    let onPlan: (String, Int, String, String, NornMutationContext) async -> Bool
    let onOpenReview: (String, NornMutationContext) async -> URL?
    let onDispatchApply: (String, Bool, NornMutationContext) async -> URL?
	let onOpenOperation: (NornOperation) -> Void

    @State private var planningGate = NornProfileBoundMutationGate<PoolSelection>()
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var pools: [PoolSelection] {
        inventory.nodePools
            .map { PoolSelection(name: $0.key, pool: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        Group {
            if !isConnectionVerified {
                ContentUnavailableView {
                    Label("Connect to view Fleet", systemImage: "network")
                } description: {
                    Text("Connect to your saved cluster to discover its Fleet capabilities. Check the server address and access token in connection settings.")
                } actions: {
                    Button("Retry Connection", action: onRefresh)
                    SettingsLink { Text("Manage Connections…") }
                }
            } else if !isSupported && (lifecycleReadSupported || LifecycleRouteCompatibility.hasIncompatibleRoute(features: snapshot.capabilities.features, endpoints: snapshot.capabilities.endpoints)) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        ContentUnavailableView("Fleet inventory unavailable", systemImage: "server.rack", description: Text(lifecycleReadSupported ? "The authority can still read lifecycle operations." : "The Fleet inventory is unavailable."))
                        lifecycleReader
                    }.padding(20)
                }
            } else if !isSupported && !ReleasePipelineFeaturePolicy.requiresManagedFleet(in: environmentID) {
                ContentUnavailableView(
                    "Fleet not needed for local development",
                    systemImage: "macmini",
                    description: Text("This development control plane can run without Fleet. Configure separate managed staging and production fleets when workloads enter the release pipeline.")
                )
            } else if !isSupported {
                ContentUnavailableView(
                    "Fleet Unavailable",
                    systemImage: "server.rack",
                    description: Text("Upgrade this Norn server to a release that advertises the complete fleet contract.")
                )
            } else if !inventory.configured {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        ContentUnavailableView {
                            Label("Connect norn-fleet", systemImage: "point.3.connected.trianglepath.dotted")
                        } description: {
                            Text("Point Norn at a read-only norn.dev/fleet/v1 document. Cloud credentials remain in the protected runner.")
                        }
                        lifecycleReader
                    }.padding(20)
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        if isStale { staleBanner }
                        fleetHeader
                        findings
                        resourceCards
                        InfrastructureTopologyView(
                            inventory: inventory,
                            services: snapshot.services,
                            deployments: deployments,
                            health: snapshot.health
                        )
                        ProvisioningExecutionView(
                            snapshot: snapshot,
                            deployments: deployments,
                            steps: deploymentSteps,
                            isSupported: deploymentVisibilitySupported,
                            isStale: isStale
                        )
                        poolGrid
                        lifecycleReader
                        planHistory
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .refreshable { onRefresh() }
            }
        }
        .navigationTitle("Fleet")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Refresh Fleet", systemImage: "arrow.clockwise", action: onRefresh)
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(isRefreshing)
            }
        }
        .onChange(of: profileID) { _, _ in planningGate.invalidate() }
        .onChange(of: canPlan) { _, _ in planningGate.invalidate() }
        .onChange(of: isSupported) { _, _ in planningGate.invalidate() }
        .onChange(of: pools) { _, _ in planningGate.invalidate() }
        .sheet(item: Binding(get: { planningGate.pending }, set: { if $0 == nil { planningGate.dismiss() } })) { pending in
            let selection = pending.intent
            FleetCapacitySheet(name: selection.name, pool: selection.pool, issueMutationContext: issueMutationContext) { desired, size, reason, context in
                guard let currentSelection = planningGate.confirmedIntent(
                    profileID: profileID,
                    isAuthorized: canPlan && isSupported && inventory.validation?.valid != false,
                    isStillCurrent: { candidate in
                        pools.contains { $0.name == candidate.name && $0.pool == candidate.pool }
                    }
                ) else { return false }
                let succeeded = await onPlan(currentSelection.name, desired, size, reason, context)
                return succeeded
            }
        }
    }

    @ViewBuilder private var lifecycleReader: some View {
        if LifecycleRouteCompatibility.hasIncompatibleRoute(features: snapshot.capabilities.features, endpoints: snapshot.capabilities.endpoints) {
            Label("Some lifecycle controls are unavailable because the authority advertised an incompatible route. Check the authority and client versions.", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
        }
        if lifecycleReadSupported, let profileID {
            if lifecycleControllerPollSupported {
                FleetControllerPollView(authority: lifecycleAuthority + ":" + profileID.uuidString, load: onReadLifecycleControllerPoll)
            }
            if draftRevisionPollSupported {
                FleetDraftRevisionPollView(authority: lifecycleAuthority + ":" + profileID.uuidString, load: onReadDraftRevisionPoll)
            }
            if markerCandidateSupported {
                FleetMarkerCandidateView(profileID: profileID, authority: lifecycleAuthority, canRequest: markerCandidateCanRequest,
                                         issueContext: issueMutationContext, record: onRequestMarker, readRequest: onReadMarker, readReview: onReadMarkerReview,
                                         challengeSupported: markerChallengeSupported, selectionSupported: markerReviewSelectionSupported,
                                         readChallenge: onReadMarkerChallenge, requestChallenge: onRequestMarkerChallenge,
                                         readSelection: onReadMarkerSelection, selectReview: onSelectMarkerReview, readApproval: onReadMarkerApproval)
                    .id(LifecycleReaderIdentity(profileID: profileID, authority: lifecycleAuthority))
            }
            FleetLifecycleReader(profileID: profileID, authority: lifecycleAuthority, canBrowse: lifecycleDirectorySupported, list: onListLifecycle,
                                 canRequest: lifecycleRequestSupported, canRegisterTarget: lifecycleTargetRegistrationSupported, canRequestStages: lifecycleStageRequestSupported, canRequestRefreshInputs: lifecycleRefreshInputsSupported, canRequestExecution: lifecycleExecutionRequestSupported, canWithdrawExecution: lifecycleExecutionWithdrawalSupported, canRetireClaim: lifecycleClaimRetirementSupported, canRequestExternalExecution: externalRemovalExecutionRequestSupported, canWithdrawExternalExecution: externalRemovalExecutionWithdrawalSupported, canLaunchPlan: lifecyclePlanLaunchSupported, canSelectPlan: lifecyclePlanSelectionSupported, canVerifyPlan: lifecyclePlanVerificationSupported, canRetryPlan: lifecyclePlanRetrySupported, canInspect: lifecycleInspectionSupported, canInspectInterruption: lifecycleInterruptionInspectionSupported, canInspectLifecycleInterruption: reviewedLifecycleInterruptionInspectionSupported, canChallenge: lifecycleApprovalChallengeSupported, canSelectReview: lifecycleApprovalReviewSupported, canReadContainedBotRequest: canReadContainedBotRequest, readContainedBotRequest: onReadContainedBotRequest, issueContext: issueMutationContext,
                                 request: onRequestLifecycle, registerTarget: onRegisterLifecycleTarget, requestStage: onRequestLifecycleStage, requestExecution: onRequestLifecycleExecution, withdrawExecution: onWithdrawLifecycleExecution, retireClaim: onRetireLifecycleClaim, requestExternalExecution: onRequestExternalRemovalExecution, withdrawExternalExecution: onWithdrawExternalRemovalExecution, launchPlan: onRequestLifecyclePlanLaunch, selectPlan: onSelectLifecyclePlan, verifyPlan: onRequestLifecyclePlanVerification, retryPlan: onRetryLifecyclePlanVerification, inspect: onRequestLifecycleInspection, inspectInterruption: onRequestLifecycleInterruptionInspection, inspectLifecycleInterruption: onRequestReviewedLifecycleInterruptionInspection, prepareApproval: onPrepareLifecycleApproval, selectReview: onSelectLifecycleApprovalReview, canBrowseTargets: lifecycleTargetDirectorySupported, listTargets: onListLifecycleTargets, readTarget: onReadLifecycleTarget, load: onReadLifecycle, canBindRequestActor: lifecycleRequestActorSupported, readRequestActor: onReadLifecycleRequestActor, requestBound: onRequestLifecycleBound, canBindTargetActor: targetRegistrationActorSupported, readTargetActor: onReadTargetRegistrationActor, registerTargetBound: onRegisterLifecycleTargetBound, canReadTopologyDraft: lifecycleTopologyDraftSupported, loadTopologyDraft: onReadTopologyDraft, canReadTopologyDiagnostic: lifecycleTopologyDiagnosticSupported, loadTopologyDiagnostic: onReadTopologyDiagnostic, canReadTopologyRequest: lifecycleTopologyRequestSupported, canRequestTopologyDraft: canRequestTopologyDraft, loadTopologyRequest: onReadTopologyRequest, requestTopologyDraft: onRequestTopologyDraft, canReadTopologyDirectory: lifecycleTopologyDirectorySupported, loadTopologyDirectory: onReadTopologyDirectory, canReadDraftRevision: lifecycleDraftRevisionSupported, loadDraftRevision: onReadDraftRevision, canReadDraftRevisionRequest: lifecycleDraftRevisionRequestSupported, canRequestDraftRevision: canRequestDraftRevision, loadDraftRevisionRequest: onReadDraftRevisionRequest, submitDraftRevisionRequest: onRequestDraftRevision)
                .id(LifecycleReaderIdentity(profileID: profileID, authority: lifecycleAuthority))
        }
    }

    private var staleBanner: some View {
        Label(
            "Showing the last observation from \(snapshot.observedAt.formatted(date: .abbreviated, time: .standard)). Mutating actions are unavailable until Norn reconnects.",
            systemImage: "wifi.slash"
        )
        .font(.callout)
        .foregroundStyle(.orange)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityLabel("Offline. Showing cached fleet data observed \(snapshot.observedAt.formatted(date: .abbreviated, time: .standard)). Actions unavailable.")
    }

    private var fleetHeader: some View {
        HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("DESIRED INFRASTRUCTURE")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(inventory.document?.cluster.name ?? inventory.validation?.name ?? "Fleet")
                    .font(.largeTitle.weight(.semibold))
                Text([
                    inventory.document?.cluster.provider,
                    inventory.document?.cluster.region,
                    inventory.document?.metadata?.environment
                ].compactMap { $0 }.joined(separator: " · "))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 16)
            VStack(alignment: .trailing, spacing: 7) {
                Label(
                    inventory.validation?.valid == false ? "Needs attention" : "Schema valid",
                    systemImage: inventory.validation?.valid == false ? "exclamationmark.triangle.fill" : "checkmark.seal.fill"
                )
                .foregroundStyle(inventory.validation?.valid == false ? .orange : .green)
                .accessibilityLabel(inventory.validation?.valid == false ? "Fleet document needs attention" : "Fleet document is valid")
                Label(githubStatus.connected ? "GitHub connected" : githubStatus.configured ? "GitHub needs attention" : "GitHub not configured", systemImage: githubStatus.connected ? "link.circle.fill" : "link.badge.plus")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(githubStatus.connected ? .green : .secondary)
                if let environment = githubStatus.environment {
                    Text("Fleet dispatch: \(environment)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Fleet GitHub dispatch environment \(environment)")
                }
                if let repository = inventory.document?.metadata?.repository {
                    Text("GitHub owner: \(repository.split(separator: "/", maxSplits: 1).first.map(String.init) ?? repository)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .help("The owner may be a personal GitHub account or an organization. Norn authorizes its exact numeric identity.")
                }
            }
        }
        .padding(18)
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(reduceTransparency
                      ? AnyShapeStyle(Color(nsColor: .windowBackgroundColor))
                      : AnyShapeStyle(.regularMaterial))
        }
    }

    @ViewBuilder
    private var findings: some View {
        if let findings = inventory.validation?.findings, !findings.isEmpty {
            GroupBox("Sanity Findings") {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(findings) { finding in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Image(systemName: finding.severity == "error" ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(finding.severity == "error" ? .red : .orange)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(finding.message)
                                Text(finding.code)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 6)
            }
        }
    }

    @ViewBuilder
    private var resourceCards: some View {
        if !resources.isEmpty || resourcesError != nil {
            VStack(alignment: .leading, spacing: 10) {
                Text("Fleet Resources").font(.title2.weight(.semibold))
                if let resourcesError {
                    Label("Fleet resources could not be loaded: \(resourcesError)", systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
                if let rescanNotice {
                    Text(rescanNotice).font(.callout).foregroundStyle(.secondary)
                }
                ForEach(resources) { resource in
                    FleetResourceCard(
                        resource: resource,
                        canOperate: canOperateResources && !isStale,
                        isBusy: isResourceBusy,
                        onRescan: {
                            guard let context = issueMutationContext() else { return }
                            Task { await onRescanResource(resource.name, context) }
                        },
                        onApprove: { approval in
                            guard let context = issueMutationContext() else { return }
                            Task { await onApproveResource(approval, context) }
                        }
                    )
                }
            }
        }
    }

    private var poolGrid: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Node Pools")
                .font(.title2.weight(.semibold))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 270), spacing: 12)], spacing: 12) {
                ForEach(pools) { selection in
                    FleetPoolCard(name: selection.name, pool: selection.pool, canPlan: canPlan && inventory.validation?.valid != false) {
                        planningGate.present(selection, profileID: profileID, isAuthorized: canPlan && isSupported && inventory.validation?.valid != false)
                    }
                }
            }
        }
    }

    private var planHistory: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Durable Changes")
                    .font(.title2.weight(.semibold))
                Spacer()
                if isRefreshing { ProgressView().controlSize(.small).accessibilityLabel("Refreshing fleet changes") }
            }
            Text("Every view is reconstructed from Norn. Closing the app does not lose the plan or its recovery position.")
                .font(.callout)
                .foregroundStyle(.secondary)
            if plans.isEmpty {
                ContentUnavailableView(
                    "No Capacity Changes",
                    systemImage: "arrow.left.arrow.right",
                    description: Text("Choose a node pool to prepare an expansion or contraction.")
                )
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
            } else {
                VStack(spacing: 10) {
                    ForEach(plans) { plan in
                        FleetPlanJourney(
                            plan: plan,
                            checkpoints: reconciliations[plan.id] ?? [],
                            runnerAttempt: runnerAttempts[plan.id]?.sorted { $0.attempt > $1.attempt }.first,
                            operations: snapshot.operations,
                            fallbackWorkflowURL: inventory.document?.metadata?.workflowURL,
                            canUseGitHub: canPlan && githubStatus.connected,
							issueMutationContext: issueMutationContext,
                            onOpenReview: onOpenReview,
                            onDispatchApply: onDispatchApply,
							onOpenOperation: onOpenOperation
                        )
                    }
                }
            }
        }
    }
}

private struct FleetPoolCard: View {
    let name: String
    let pool: NornFleetNodePool
    let canPlan: Bool
    let onPlan: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(pool.labels?["workload"]?.uppercased() ?? "NODE POOL")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(name).font(.title3.weight(.semibold))
                }
                Spacer()
                Text("\(pool.desired) desired")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.green.opacity(0.12), in: Capsule())
            }
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 7) {
                GridRow { metric("Size", pool.size); metric("Range", "\(pool.min)–\(pool.max)") }
                GridRow { metric("Replacement", pool.replacement?.strategy ?? "blueGreen"); metric("Drain", pool.replacement?.drainTimeout ?? "Not set") }
            }
            Button("Change Capacity…", systemImage: "arrow.up.arrow.down", action: onPlan)
                .disabled(!canPlan)
                .help(canPlan ? "Prepare a durable capacity change" : "Connect with write access and fix fleet validation findings first")
        }
        .padding(16)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(.separator) }
        .contextMenu {
            Button("Change Capacity…", systemImage: "arrow.up.arrow.down", action: onPlan).disabled(!canPlan)
        }
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.caption.monospaced().weight(.medium)).lineLimit(1)
        }
    }
}

private struct FleetCapacitySheet: View {
    let name: String
    let pool: NornFleetNodePool
	let issueMutationContext: () -> NornMutationContext?
    let onSubmit: (Int, String, String, NornMutationContext) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var desired: Int
    @State private var size: String
    @State private var reason = ""
    @State private var isSubmitting = false

    init(name: String, pool: NornFleetNodePool, issueMutationContext: @escaping () -> NornMutationContext?, onSubmit: @escaping (Int, String, String, NornMutationContext) async -> Bool) {
        self.name = name
        self.pool = pool
		self.issueMutationContext = issueMutationContext
        self.onSubmit = onSubmit
        _desired = State(initialValue: pool.desired)
        _size = State(initialValue: pool.size)
    }

    private var isContraction: Bool { desired < pool.desired }
    private var isReplacement: Bool { size.trimmingCharacters(in: .whitespacesAndNewlines) != pool.size }
    private var actionTitle: String {
        if isContraction { return "Prepare Contraction" }
        if isReplacement { return "Prepare Replacement" }
        return desired > pool.desired ? "Record Expansion" : "Record Reconciliation"
    }
    private var reasonIsValid: Bool { reason.trimmingCharacters(in: .whitespacesAndNewlines).count >= 4 }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Change \(name)").font(.title2.weight(.semibold))
                    Text("The durable plan survives app, API, and runner restarts.").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Close", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly).buttonStyle(.borderless)
            }

            HStack(spacing: 14) {
                capacityValue("Current", pool.desired)
                Image(systemName: isContraction ? "arrow.down.forward" : "arrow.up.forward")
                    .font(.title2.weight(.semibold)).foregroundStyle(isContraction ? .orange : .accentColor)
                    .accessibilityHidden(true)
                capacityValue("Proposed", desired)
            }
            .frame(maxWidth: .infinity)

            Form {
                Stepper(value: $desired, in: pool.min...pool.max) {
                    LabeledContent("Desired nodes") { Text("\(desired)").monospacedDigit() }
                }
                TextField("VM size", text: $size, prompt: Text(pool.size))
                TextField("Reason", text: $reason, prompt: Text("Why is this change needed?"))
                    .accessibilityHint("At least four characters; recorded in the durable plan")
            }
            .formStyle(.grouped)

            if isContraction {
                Label(
                    "Contraction is prepared, not immediately applied. Norn must prove allocation headroom, readiness, and old-node drain before deletion.",
                    systemImage: "exclamationmark.shield.fill"
                )
                .foregroundStyle(.orange)
                .padding(12)
                .background(.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
            } else {
                Label("Expansion can resume from the last matching provider and Norn checkpoint if its runner is interrupted.", systemImage: "arrow.trianglehead.2.clockwise.rotate.90.circle.fill")
                    .foregroundStyle(.secondary)
            }

            HStack {
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if !reasonIsValid { Text("Add a short reason to continue.").font(.caption).foregroundStyle(.secondary) }
                Button(actionTitle) {
					guard let context = issueMutationContext() else { return }
                    isSubmitting = true
                    Task {
                        _ = await onSubmit(desired, size, reason, context)
                        isSubmitting = false
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(isSubmitting || !reasonIsValid || size.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 560)
        .accessibilityElement(children: .contain)
    }

    private func capacityValue(_ label: String, _ value: Int) -> some View {
        VStack(spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text("\(value)").font(.system(.largeTitle, design: .rounded).weight(.bold)).monospacedDigit()
        }
        .frame(minWidth: 110)
        .padding(14)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct FleetPlanJourney: View {
    let plan: NornOperation
    let checkpoints: [NornOperation]
    let runnerAttempt: NornFleetRunnerAttempt?
    let operations: [NornOperation]
    let fallbackWorkflowURL: String?
    let canUseGitHub: Bool
	let issueMutationContext: () -> NornMutationContext?
    let onOpenReview: (String, NornMutationContext) async -> URL?
    let onDispatchApply: (String, Bool, NornMutationContext) async -> URL?
	let onOpenOperation: (NornOperation) -> Void

    @State private var expanded = false
    @State private var isWorking = false
    @State private var reviewURL: URL?
    @State private var applyURL: URL?
    @State private var confirmingDestructiveApply = false

    private var payload: [String: JSONValue] { plan.payload ?? [:] }
    private var pool: String { payload["pool"]?.stringValue ?? "pool" }
    private var action: String { payload["action"]?.stringValue ?? "reconcile" }
    private var currentDesired: Int? { payload["current"]?.objectValue?["desired"]?.intValue }
    private var proposedDesired: Int? { payload["proposed"]?.objectValue?["desired"]?.intValue }
    private var workflowURL: URL? { safeFleetRunnerURL(payload["workflowUrl"]?.stringValue ?? fallbackWorkflowURL) }
    private var progress: NornFleetPlanProgress { .init(plan: plan, reconciliations: checkpoints, runnerAttempt: runnerAttempt) }
    private var isComplete: Bool { progress.state == .completed }
    private var isDestructive: Bool { action == "replace" || (action == "scale" && (proposedDesired ?? 0) < (currentDesired ?? 0)) }
    private var linkedOperations: [NornOperation] {
        operations.filter { $0.payload?["planId"]?.stringValue == plan.id }
    }
    private var reviewOperation: NornOperation? { linkedOperations.first { $0.kind == "fleet.github.pull-request" } }
    private var applyOperation: NornOperation? { linkedOperations.first { $0.kind == "fleet.github.apply-dispatch" } }
    private var recordedReviewURL: URL? { safeFleetRunnerURL(reviewOperation?.payload?["url"]?.stringValue) }
    private var recordedApplyURL: URL? { safeFleetRunnerURL(applyOperation?.payload?["url"]?.stringValue) }
    private var mayCreateReview: Bool {
        canUseGitHub && runnerAttempt == nil && reviewOperation == nil && applyOperation == nil && checkpoints.isEmpty && !isComplete
    }
    private var mayDispatchApply: Bool {
        canUseGitHub && runnerAttempt == nil && reviewOperation != nil && applyOperation == nil && checkpoints.isEmpty && !isComplete
    }
    private var safeRunnerURL: URL? {
        safeFleetRunnerURL(runnerAttempt?.workflowURL?.absoluteString)
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(progress.checkpoints) { checkpoint in
                    HStack(spacing: 10) {
                        ExecutionStateIcon(state: checkpoint.state)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(checkpoint.phase.replacingOccurrences(of: "_", with: " ").capitalized)
                            if let message = checkpoint.operation?.lastError ?? checkpoint.operation?.message,
                               !message.isEmpty {
                                Text(message).font(.caption).foregroundStyle(checkpoint.state == .failed ? .red : .secondary)
                            } else if let attempt = checkpoint.runnerAttempt {
                                Text(runnerMessage(attempt, operation: checkpoint.operation))
                                    .font(.caption)
                                    .foregroundStyle(checkpoint.state == .failed ? .red : .secondary)
                            }
                        }
                        Spacer()
                        ExecutionStateBadge(state: checkpoint.state)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(checkpoint.phase.replacingOccurrences(of: "_", with: " ")), \(checkpoint.state.title)")
                }
                Divider()
                HStack {
                    Text(plan.id).font(.caption.monospaced()).textSelection(.enabled).lineLimit(1)
                    Spacer()
					Button("View Receipt", systemImage: "doc.text.magnifyingglass") { onOpenOperation(plan) }
					if mayCreateReview {
                        Button("Create or Recover Review", systemImage: "arrow.triangle.branch") { runOpenReview() }
                            .buttonStyle(.borderedProminent)
                            .disabled(isWorking)
                    } else if mayDispatchApply {
                        Button("Dispatch Reviewed Apply", systemImage: "play.circle.fill") {
                            if isDestructive { confirmingDestructiveApply = true } else { runApply() }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isWorking)
                    } else if let workflowURL {
                        Link(destination: workflowURL) { Label("View Protected Runner", systemImage: "arrow.up.right.square") }
                    }
					if let safeRunnerURL, (runnerAttempt?.status == .failed || runnerAttempt?.status == .abandoned || runnerAttempt?.status == .canceled) {
						Link(destination: safeRunnerURL) { Label("Review Runner Failure", systemImage: "exclamationmark.circle") }
					} else if let safeRunnerURL, runnerAttempt?.status.isActive == true {
						Link(destination: safeRunnerURL) { Label("View Active Runner", systemImage: "arrow.up.right.square") }
					}
                }
                if let url = reviewURL ?? recordedReviewURL { Link("View Pull Request", destination: url) }
                if let url = applyURL ?? recordedApplyURL { Link("View Apply Run", destination: url) }
                if applyOperation != nil && runnerAttempt == nil && !isComplete {
                    Text("Dispatch is durable handoff proof, not proof that the runner is active. The next phase remains pending until a protected runner registers and heartbeats.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if progress.state == .blocked {
                    Text("Review the attempt, target fence, and provider state before retrying. Later phases remain blocked until recovery is admitted.")
                        .font(.caption).foregroundStyle(.orange)
                } else if runnerAttempt?.status.isActive == true {
                    Text("Runner phases advance only from protected workflow evidence.")
						.font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.top, 10)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isComplete ? "checkmark.seal.fill" : action == "scale" && (proposedDesired ?? 0) < (currentDesired ?? 0) ? "arrow.down.circle.fill" : "arrow.up.circle.fill")
                    .foregroundStyle(isComplete ? .green : .accentColor)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(pool).font(.headline)
                    if let currentDesired, let proposedDesired {
                        Text("\(currentDesired) → \(proposedDesired) nodes · \(action)").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text(action.capitalized).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                ExecutionStateBadge(state: progress.state)
            }
        }
        .padding(14)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contextMenu {
            Button("View Receipt", systemImage: "doc.text.magnifyingglass") { onOpenOperation(plan) }
            Button("Copy Plan ID") { copyPlanID() }
            Divider()
            Button("Create or Recover Review", systemImage: "arrow.triangle.branch") { runOpenReview() }.disabled(!mayCreateReview || isWorking)
            Button("Dispatch Reviewed Apply", systemImage: "play.circle.fill") {
                if isDestructive { confirmingDestructiveApply = true } else { runApply() }
            }.disabled(!mayDispatchApply || isWorking)
        }
        .confirmationDialog(
            "Apply reviewed destructive fleet change?",
            isPresented: $confirmingDestructiveApply,
            titleVisibility: .visible
        ) {
            Button("Apply Reviewed Change", role: .destructive) { runApply() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The protected runner still requires the exact reviewed deletion, readiness, and drain proof before removing nodes.")
        }
    }

    private func runOpenReview() {
        guard !isWorking, let context = issueMutationContext() else { return }
        isWorking = true
        Task {
            reviewURL = await onOpenReview(plan.id, context)
            isWorking = false
        }
    }

    private func runApply() {
        guard !isWorking, let context = issueMutationContext() else { return }
        isWorking = true
        Task {
            applyURL = await onDispatchApply(plan.id, isDestructive, context)
            isWorking = false
        }
    }

    private func runnerMessage(_ attempt: NornFleetRunnerAttempt, operation: NornOperation?) -> String {
        switch attempt.status {
        case .abandoned: return "Attempt \(attempt.attempt) stopped heartbeating and was durably marked abandoned."
        case .failed: return attempt.lastError ?? "Attempt \(attempt.attempt) failed in this phase."
        case .canceled: return attempt.lastError ?? "Attempt \(attempt.attempt) was canceled."
        case .queued where operation?.status == .succeeded,
             .running where operation?.status == .succeeded:
            return "Attempt \(attempt.attempt) recorded proof and is ready for an evidence-gated advance."
        case .queued, .running:
            return "Attempt \(attempt.attempt) heartbeat \(attempt.heartbeatAt.formatted(date: .omitted, time: .standard))."
        case .succeeded: return "Attempt \(attempt.attempt) completed."
        }
    }

    private func copyPlanID() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(plan.id, forType: .string)
    }
}

private struct PoolSelection: Identifiable, Hashable {
    let name: String
    let pool: NornFleetNodePool
    var id: String { name }
}

private func safeFleetRunnerURL(_ rawValue: String?) -> URL? {
    guard let rawValue,
          let url = URL(string: rawValue),
          let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
          components.scheme == "https", components.host != nil,
          components.user == nil, components.password == nil,
          components.query == nil, components.fragment == nil else { return nil }
    return url
}

#Preview {
    NavigationStack {
        FleetFeatureView(
            inventory: NornFixtures.fleetInventory,
            plans: [],
            reconciliations: [:],
            runnerAttempts: [:],
            githubStatus: .init(schemaVersion: "norn.fleet-github-status/v1", configured: true, connected: true, repository: "antiartificial/norn-fleet"),
            snapshot: NornFixtures.snapshot,
            deployments: NornFixtures.deployments,
            deploymentSteps: NornFixtures.deploymentSteps,
            deploymentVisibilitySupported: true,
            environmentID: "production",
            isSupported: true,
            canPlan: true,
			profileID: nil,
            isStale: false,
            isRefreshing: false,
            onRefresh: {},
			issueMutationContext: { nil },
            onPlan: { _, _, _, _, _ in true },
            onOpenReview: { _, _ in nil },
            onDispatchApply: { _, _, _ in nil },
			onOpenOperation: { _ in }
        )
    }
    .frame(width: 980, height: 720)
}
