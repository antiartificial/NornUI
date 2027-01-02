import SwiftUI

struct ContentView: View {
    @Bindable var appModel: NornAppModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 270)
        } detail: {
            detail
                .frame(minWidth: 700, minHeight: 560)
                .overlay(alignment: .top) {
                    if let lastError = appModel.lastError {
                        ErrorBanner(message: lastError) {
                            appModel.lastError = nil
                        }
                        .padding(.top, 10)
                        .padding(.horizontal, 16)
                        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                    }
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: appModel.lastError)
        }
        .navigationSplitViewStyle(.balanced)
        .toolbarBackground((appModel.selectedProfile?.connectionHue?.color ?? .accentColor).opacity(0.28), for: .windowToolbar)
        .toolbarBackgroundVisibility(.visible, for: .windowToolbar)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                ProfileMenu(appModel: appModel)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Menu {
                    Button("Add Server…", systemImage: "plus") {
                        appModel.isShowingProfileEditor = true
                    }
                    SettingsLink {
                        Label("Manage Connections…", systemImage: "gear")
                    }
                } label: {
                    Label("Server Actions", systemImage: "ellipsis.circle")
                }
            }
        }
        .sheet(isPresented: $appModel.isShowingProfileEditor) {
            ServerProfileEditor(
                onManualSave: { profile, token in
                    try await appModel.saveProfile(profile, token: token)
                },
                onTestConnection: { profile, token in
                    try await appModel.testConnection(profile: profile, token: token)
                },
                onDiscoverCapabilities: { profile in
                    try await appModel.discoverEnrollmentCapabilities(profile: profile)
                },
                onStartEnrollment: { profile, scopes in
                    try await appModel.startDeviceEnrollment(profile: profile, requestedScopes: scopes)
                },
                onCompleteEnrollment: { profile, enrollment in
                    try await appModel.completeDeviceEnrollment(profile: profile, enrollment: enrollment)
                }
            )
        }
		.sheet(isPresented: $appModel.isShowingCreateApp) {
			CreateAppSheet(
				profileID: appModel.selectedProfileID,
				canCreate: appModel.canManageApps,
				environment: appModel.environmentID,
				initialReviewID: appModel.selectedLaunchReviewID,
				isInboxReview: appModel.isSelectedLaunchReviewInbox,
				canUseLocalExecutor: appModel.canUseLocalExecutor,
				localExecutorRequester: appModel.localExecutorRequester,
				issueMutationContext: { appModel.issueMutationContext() }
			) { request, context in
				await appModel.createApp(request, context: context) != nil
			} onReview: { request, context in
				await appModel.createLaunchReview(request, context: context)
			} onResumeReview: { id, context in
				await appModel.launchReview(id: id, context: context)
			} onReviewStatus: { id, context in
				await appModel.launchReviewStatus(id: id, context: context)
			} onReviewRehearsal: { id, context in
				await appModel.launchReviewRehearsal(id: id, context: context)
			} onReviewAction: { id, digest, action, idempotencyKey, context in
				await appModel.performLaunchReviewAction(
					id: id,
					digest: digest,
					action: action,
					idempotencyKey: idempotencyKey,
					context: context
				)
			} onLocalDeployment: { review, receipt, context in
				await appModel.loadLocalDeployment(review: review, receipt: receipt, context: context)
			} onPerformLocalDeployment: { review, receipt, request, idempotencyKey, context in
				await appModel.performLocalDeployment(
					review: review,
					receipt: receipt,
					request: request,
					idempotencyKey: idempotencyKey,
					context: context
				)
			}
		}
        .task { await appModel.start() }
        .onChange(of: appModel.navigation, initial: true) { _, _ in updateDeploymentActivityVisibility() }
        .onChange(of: appModel.selectedProfileID) { _, _ in updateDeploymentActivityVisibility() }
        .onChange(of: appModel.overviewUpdateMode) { _, _ in updateDeploymentActivityVisibility() }
        .onDisappear { appModel.setDeploymentActivityVisible(false, profileID: appModel.selectedProfileID) }
    }

    private var sidebar: some View {
        List(selection: guardedNavigation) {
            if appModel.isServerAuthenticated {
                Section {
                    AuthorityContextBanner(appModel: appModel)
                }
            }
            Section("Control Room") {
                ForEach(appModel.availableNavigationDestinations) { destination in
                    Label(destination.title, systemImage: destination.symbol)
                        .tag(destination)
                        .accessibilityHint("Shows \(destination.title.lowercased())")
                }
            }

            if !appModel.isFleetAuthorityOnly {
            Section("Activity") {
                VStack(alignment: .leading, spacing: 7) {
                    Label("Inspect Activity", systemImage: NornNavigation.activity.symbol)
                    HStack(spacing: 10) {
                        Label("\(appModel.snapshot.activeOperations.count) active", systemImage: "bolt.horizontal")
                        Label("\(appModel.snapshot.passingServices)/\(appModel.snapshot.services.count)", systemImage: "checkmark.circle")
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
                .padding(.vertical, 3)
                .accessibilityElement(children: .combine)
                .tag(NornNavigation.activity)
                .accessibilityIdentifier("sidebar.activity")
                .accessibilityHint("Shows the operations and services behind these totals")
            }
            }
        }
        .safeAreaInset(edge: .bottom) {
            ConnectionCard(appModel: appModel)
                .padding(10)
        }
        .navigationTitle("Norn")
    }

    private func updateDeploymentActivityVisibility() {
        appModel.setDeploymentActivityVisible(
            appModel.navigation == .apps || appModel.navigation == .delivery || (appModel.navigation == .overview && appModel.overviewUpdateMode == .live),
            profileID: appModel.selectedProfileID
        )
    }

    private var guardedNavigation: Binding<NornNavigation> {
        Binding(
            get: { appModel.navigation },
            set: { appModel.navigate(to: $0) }
        )
    }

    @ViewBuilder
    private var detail: some View {
        switch appModel.navigation {
        case .overview:
            OverviewView(
                snapshot: appModel.selectedProfile == nil && !appModel.isFixtureMode ? nil : appModel.snapshot,
                connectionState: appModel.isFixtureMode ? .idle : appModel.connectionState,
                updateMode: $appModel.overviewUpdateMode,
                isRefreshing: appModel.isRefreshing,
                activeOperations: appModel.isFixtureMode ? appModel.snapshot.activeOperations : appModel.activePlatformOperations,
                deployments: appModel.deployments,
                deploymentSteps: appModel.deploymentSteps,
                deploymentStepErrors: appModel.deploymentStepErrors,
                activityError: appModel.deploymentActivityError,
                onOpenDeployment: { deployment in
                    appModel.selectDeployment(id: deployment.id)
                    appModel.navigate(to: .delivery)
                },
                onRefresh: refresh,
                onShowServices: { appModel.navigate(to: .apps) },
                onShowOperations: { appModel.navigate(to: .operations) },
                onShowReleases: { appModel.navigate(to: .platform) },
                onShowHost: { appModel.navigate(to: .host) },
                onOpenService: appModel.openService,
                onOpenOperation: openOperation
            )
			.onAppear { appModel.setOverviewVisible(true) }
			.onDisappear { appModel.setOverviewVisible(false) }
		case .apps:
            let activityProfileID = appModel.selectedProfileID
			AppsView(
				apps: appModel.snapshot.apps,
				services: appModel.snapshot.services,
                deployments: appModel.deployments,
                operations: appModel.activeDeploymentOperations,
                deploymentSteps: appModel.deploymentSteps,
                loadingDeploymentIDs: appModel.deploymentStepLoadingIDs,
                deploymentStepErrors: appModel.deploymentStepErrors,
                deploymentActivityError: appModel.deploymentActivityError,
                isLoadingDeploymentActivity: appModel.isDeploymentActivityRefreshing,
                onSelectDeployment: { appModel.selectDeployment(id: $0) },
                onOpenDeployment: { deployment in
                    appModel.selectDeployment(id: deployment.id)
                    appModel.navigate(to: .delivery)
                },
                launchHistory: appModel.launchHistory,
                launchInbox: appModel.launchInbox,
                canReadLaunchHistory: appModel.canReadLaunchHistory,
                canReviewLaunchInbox: appModel.canReviewLaunchInbox,
                isLaunchHistoryRefreshing: appModel.isLaunchHistoryRefreshing,
                launchHistoryError: appModel.launchHistoryError,
                onRefreshLaunchHistory: { Task { await appModel.refreshLaunchHistory() } },
                onOpenLaunchReview: { review, isInbox in
                    appModel.openLaunchReview(review.reviewId, isInbox: isInbox)
                },
                onLaunchHistoryVisibilityChanged: {
                    appModel.setLaunchHistoryVisible($0, profileID: activityProfileID)
                },
				selectedAppName: $appModel.selectedAppName,
				selectedService: $appModel.selectedService,
				canCreate: appModel.canManageApps,
				supportsRecovery: appModel.canReadRuntime && appModel.durableAppRecoverySupported,
				canManageRecovery: appModel.canManageAppRecovery,
                canScaleRuntime: appModel.canWriteRuntime,
                isScalingRuntime: appModel.selectedAppName.map { appModel.scalingRuntimeApps.contains($0) } ?? false,
                runtimeFeedback: appModel.selectedAppName.flatMap { appModel.runtimeScaleFeedback[$0] },
                onScaleRuntime: { app, targets, context in
                    await appModel.scaleAppRuntime(app: app, targets: targets, context: context)
                },
                canManageSecrets: appModel.canWriteRuntime,
                onLoadSecretStatus: { appID in
                    try await appModel.fetchSecretStatus(appID: appID)
                },
                onUpdateSecrets: { appID, values, context in
                    try await appModel.updateSecrets(appID: appID, values: values, context: context)
                },
                onDeleteSecret: { appID, key, context in
                    try await appModel.deleteSecret(appID: appID, key: key, context: context)
                },
                canExecShell: appModel.canExecShell,
                serverURL: appModel.selectedProfile?.baseURL,
				profileID: appModel.selectedProfileID,
				isRecoveryConnected: appModel.canReadRuntime,
				onCreate: { appModel.beginCreatingApp() },
				onEnable: { app in
					let context = appModel.issueMutationContext()
					Task { await appModel.setAppDeployment(app: app, enabled: true, context: context) }
				},
				onLoadSnapshots: { await appModel.appSnapshots(app: $0) },
				issueMutationContext: { appModel.issueMutationContext() },
				onQueueOperation: { request, context in await appModel.queueAppOperation(request, context: context) },
				onOpenOperation: openOperation
			)
            .id(activityProfileID)
		case .delivery:
            let activityProfileID = appModel.selectedProfileID
			ReleasePipelineFeatureView(
				apps: appModel.snapshot.apps,
				deployments: appModel.deployments,
				environmentID: appModel.environmentID,
				environmentProfile: appModel.environmentProfile,
				isSupported: appModel.releasePipelineSupported,
				isConnected: appModel.canReadRuntime,
				profileID: appModel.selectedProfileID,
                requestedDeploymentID: appModel.selectedDeploymentID,
                operations: appModel.activeDeploymentOperations,
                deploymentSteps: appModel.deploymentSteps,
                loadingDeploymentIDs: appModel.deploymentStepLoadingIDs,
                deploymentStepErrors: appModel.deploymentStepErrors,
                deploymentActivityError: appModel.deploymentActivityError,
                isLoadingDeploymentActivity: appModel.isDeploymentActivityRefreshing,
                onSelectDeployment: { appModel.selectDeployment(id: $0.id) },
				onLoadQualifications: { await appModel.releaseQualifications(app: $0) }
			)
            .id(activityProfileID)
		case .operations:
            OperationsFeatureView(
                snapshot: appModel.snapshot,
				selectedOperationID: $appModel.selectedOperationID,
                onRefresh: refresh,
                onOpenOperation: openOperation
            )
        case .platform:
            PlatformFeatureView(
                snapshot: appModel.snapshot,
                isConnected: appModel.canRunPlatformMaintenance,
				profileID: appModel.selectedProfileID,
                onQueue: queue
            )
        case .host:
            let hostProfileID = appModel.selectedProfileID
            HostFeatureView(
                snapshot: appModel.snapshot,
                isConnected: appModel.canReadRuntime,
                metrics: appModel.hostMetrics,
				metricHistory: appModel.usesRemoteMetricsHistory ? appModel.remoteHostMetricsHistory : appModel.hostMetricsHistory,
				serviceMetricHistory: appModel.usesRemoteMetricsHistory ? appModel.remoteServiceMetricsHistory : appModel.serviceMetricsHistory,
                historyRevision: appModel.hostHistoryPresentationRevision,
                historyStatus: appModel.historyStatus,
                includeLatestHistorySample: !appModel.usesRemoteMetricsHistory,
				serviceMetricsCollectionEnabled: $appModel.serviceMetricsCollectionEnabled,
				refreshInterval: $appModel.hostMetricsRefreshInterval,
                isMetricsSupported: appModel.hostMetricsSupported,
                canReadRuntime: appModel.canReadRuntime,
                canWriteRuntime: appModel.canWriteRuntime,
                canRunAssurance: appModel.canRunHostAssurance,
				profileID: appModel.selectedProfileID,
                onQueue: queue,
                onOpenOperation: openOperation,
				onOpenService: appModel.openService,
				onLoadServiceLogs: { await appModel.appLogs(for: $0) },
				issueMutationContext: { appModel.issueMutationContext() },
				onRestartApp: { service, context in
					return await appModel.restartAppAllocations(for: service, context: context)
				},
                onRequestMetricsHistory: { window, end in await appModel.requestMetricsHistory(window: window, endingAt: end) },
                onRefresh: refreshHost
            )
			.id(appModel.selectedProfileID)
            .onAppear { appModel.setHostVisible(true, profileID: hostProfileID) }
            .onDisappear { appModel.setHostVisible(false, profileID: hostProfileID) }
        case .fleet:
            FleetFeatureView(
                inventory: appModel.fleetInventory,
                plans: appModel.fleetPlans,
                reconciliations: appModel.fleetReconciliations,
                runnerAttempts: appModel.fleetRunnerAttempts,
                githubStatus: appModel.fleetGitHubStatus,
                snapshot: appModel.snapshot,
                deployments: appModel.deployments,
                deploymentSteps: appModel.deploymentSteps,
                deploymentVisibilitySupported: appModel.deploymentVisibilitySupported,
                environmentID: appModel.environmentID,
                isSupported: appModel.fleetSupported,
                canPlan: appModel.canOperateFleet,
				profileID: appModel.selectedProfileID,
                isStale: appModel.hasStaleCachedConnectionState,
                isRefreshing: appModel.isFleetRefreshing,
                isConnectionVerified: appModel.isFixtureMode || appModel.isServerReadReachable,
                lifecycleReadSupported: appModel.snapshot.capabilities.features.contains("fleet-lifecycle-read-v1") && appModel.snapshot.capabilities.endpoints["fleetLifecycleOperation"] == "/api/v1/fleet/lifecycle/operations/{operationID}",
                lifecycleTopologyDirectorySupported: appModel.fleetTopologyDirectorySupported,
                onReadTopologyDirectory: { operation, cursor in try await appModel.fleetTopologyDirectory(operation: operation, cursor: cursor) },
                lifecycleTopologyRequestSupported: appModel.fleetTopologyRequestSupported,
                canRequestTopologyDraft: appModel.canRequestFleetTopologyDraft,
                onReadTopologyRequest: { operation, id in try await appModel.fleetTopologyRequest(operation: operation, draftID: id) },
                onRequestTopologyDraft: { operation, id, change, actor, authority, context in try await appModel.requestFleetTopologyDraft(operation: operation, draftID: id, change: change, actor: actor, authority: authority, context: context) },
                lifecycleTopologyDiagnosticSupported: appModel.fleetTopologyDiagnosticSupported,
                onReadTopologyDiagnostic: { operation, id in try await appModel.fleetTopologyDiagnostic(operation: operation, draftID: id) },
                lifecycleTopologyDraftSupported: appModel.fleetTopologyDraftSupported,
                onReadTopologyDraft: { operation, id in try await appModel.fleetTopologyDraft(operation: operation, draftID: id) },
                lifecycleDraftRevisionSupported: appModel.fleetDraftRevisionSupported,
                onReadDraftRevision: { operation, draft, successor in try await appModel.fleetDraftRevision(operation: operation, draft: draft, successorID: successor) },
                lifecycleDraftRevisionRequestSupported: appModel.fleetDraftRevisionRequestSupported,
                canRequestDraftRevision: appModel.canRequestFleetDraftRevision,
                onReadDraftRevisionRequest: { operation, draft, successor in try await appModel.fleetDraftRevisionRequest(operation: operation, draft: draft, successorID: successor) },
                onRequestDraftRevision: { operation, draft, successor, commit, actor, authority, context in try await appModel.requestFleetDraftRevision(operation: operation, draft: draft, successorID: successor, expectedCommit: commit, actor: actor, authority: authority, context: context) },
                lifecycleControllerPollSupported: appModel.snapshot.capabilities.features.contains("fleet-lifecycle-controller-poll-v1") && appModel.snapshot.capabilities.endpoints["fleetLifecycleControllerPoll"] == "/api/v1/fleet/lifecycle/execution-controller/poll",
                onReadLifecycleControllerPoll: { try await appModel.fleetLifecycleControllerPoll() },
                draftRevisionPollSupported: appModel.fleetDraftRevisionPollSupported,
                onReadDraftRevisionPoll: { try await appModel.fleetDraftRevisionPoll() },
                markerCandidateSupported: appModel.fleetMarkerSupported,
                markerCandidateCanRequest: appModel.canRequestFleetMarker,
                onRequestMarker: { operation, candidate, authority, context in try await appModel.requestFleetMarker(operation: operation, candidate: candidate, authority: authority, context: context) },
                onReadMarker: { operation, candidate in try await appModel.fleetMarkerRequest(operation: operation, candidate: candidate) },
                onReadMarkerReview: { request in try await appModel.fleetMarkerReview(request: request) },
                markerChallengeSupported: appModel.fleetMarkerChallengeSupported,
                markerReviewSelectionSupported: appModel.fleetMarkerReviewSelectionSupported,
                onReadMarkerChallenge: { review in try await appModel.fleetMarkerChallenge(review: review) },
                onRequestMarkerChallenge: { review, authority, context in try await appModel.requestFleetMarkerChallenge(review: review, authority: authority, context: context) },
                onReadMarkerSelection: { challenge in try await appModel.fleetMarkerSelection(challenge: challenge) },
                onSelectMarkerReview: { challenge, run, prior, authority, context in try await appModel.selectFleetMarkerReview(challenge: challenge, run: run, replaces: prior, authority: authority, context: context) },
                onReadMarkerApproval: { challenge, selection in try await appModel.fleetMarkerApproval(challenge: challenge, selection: selection) },
                lifecycleDirectorySupported: appModel.snapshot.capabilities.features.contains("fleet-lifecycle-directory-v1") && appModel.snapshot.capabilities.endpoints["fleetLifecycleDirectory"] == "/api/v1/fleet/lifecycle/operations",
                lifecycleTargetDirectorySupported: appModel.snapshot.capabilities.features.contains("fleet-target-directory-v1") && appModel.snapshot.capabilities.endpoints["fleetTargetDirectory"] == "/api/v1/fleet/targets",
                onListLifecycleTargets: { cursor in try await appModel.fleetTargetDirectory(cursor: cursor) },
                onReadLifecycleTarget: { id in try await appModel.fleetRegisteredTarget(id: id) },
                onListLifecycle: { cursor in try await appModel.fleetLifecycleDirectory(cursor: cursor) },
                canReadContainedBotRequest: appModel.containedLifecycleBotRequestSupported,
                onReadContainedBotRequest: { try await appModel.containedLifecycleBotRequest(operation: $0) },
                onReadLifecycle: { id in try await appModel.fleetLifecycleOperation(id: id) },
                lifecycleRequestSupported: appModel.canRequestFleetLifecycle,
                lifecycleRequestActorSupported: appModel.canBindFleetLifecycleRequestActor,
                lifecycleTargetRegistrationSupported: appModel.canRegisterLifecycleTarget,
                targetRegistrationActorSupported: appModel.canBindTargetRegistrationActor,
                lifecycleStageRequestSupported: appModel.canRequestExternalRemovalStages,
                lifecycleRefreshInputsSupported: appModel.canRequestExternalRemovalRefreshInputs,
                lifecyclePlanSelectionSupported: appModel.canSelectLifecyclePlan,
                lifecycleExecutionRequestSupported: appModel.canRequestLifecycleExecution,
                lifecycleExecutionWithdrawalSupported: appModel.canWithdrawLifecycleExecution,
                lifecycleClaimRetirementSupported: appModel.canRetireLifecycleClaim,
                externalRemovalExecutionRequestSupported: appModel.canRequestExternalRemovalExecution,
                externalRemovalExecutionWithdrawalSupported: appModel.canWithdrawExternalRemovalExecution,
                lifecyclePlanLaunchSupported: appModel.canRequestLifecyclePlanLaunch,
                lifecyclePlanVerificationSupported: appModel.canRequestLifecyclePlanVerification,
                lifecyclePlanRetrySupported: appModel.canRetryLifecyclePlanVerification,
                lifecycleInterruptionInspectionSupported: appModel.canRequestExternalRemovalInterruptionInspection,
                reviewedLifecycleInterruptionInspectionSupported: appModel.canRequestLifecycleInterruptionInspection,
                lifecycleInspectionSupported: appModel.canRequestExternalRemovalInspection,
                lifecycleApprovalChallengeSupported: appModel.canPrepareLifecycleApprovalChallenge,
                lifecycleApprovalReviewSupported: appModel.canSelectLifecycleApprovalReview,
                lifecycleAuthority: appModel.selectedProfile?.baseURL.standardized.absoluteString ?? "",
                onRequestLifecycle: { request, key, authority, context in try await appModel.requestFleetLifecycle(request, key: key, authority: authority, context: context) },
                onReadLifecycleRequestActor: { authority, context in try await appModel.fleetLifecycleRequestActor(authority: authority, context: context) },
                onRequestLifecycleBound: { request, key, binding, authority, context in try await appModel.requestFleetLifecycle(request, key: key, actorBinding: binding, authority: authority, context: context) },
                onRegisterLifecycleTarget: { request, key, authority, context in try await appModel.registerFleetLifecycleTarget(request, key: key, authority: authority, context: context) },
                onReadTargetRegistrationActor: { authority, context in try await appModel.fleetTargetRegistrationActor(authority: authority, context: context) },
                onRegisterLifecycleTargetBound: { request, key, binding, authority, context in try await appModel.registerFleetLifecycleTarget(request, key: key, actorBinding: binding, authority: authority, context: context) },
                onRequestLifecycleStage: { operation, stage, authority, context in try await appModel.requestExternalRemovalStage(operationID: operation, stage: stage, authority: authority, context: context) },
                onSelectLifecyclePlan: { operation, runID, authority, context in try await appModel.selectLifecyclePlan(operationID: operation, runID: runID, authority: authority, context: context) },
                onRequestLifecycleExecution: { operation, authority, context in try await appModel.requestLifecycleExecution(operation: operation, authority: authority, context: context) },
                onWithdrawLifecycleExecution: { operation, authority, context in try await appModel.withdrawLifecycleExecution(operation: operation, authority: authority, context: context) },
                onRetireLifecycleClaim: { operation, authority, context in try await appModel.retireLifecycleExecutionClaim(operation: operation, authority: authority, context: context) },
                onWithdrawExternalRemovalExecution: { operation, authority, context in try await appModel.withdrawExternalRemovalExecution(operation: operation, authority: authority, context: context) },
                onRequestExternalRemovalExecution: { operation, authority, context in try await appModel.requestExternalRemovalExecution(operation: operation, authority: authority, context: context) },
                onRequestLifecyclePlanLaunch: { operation, authority, context in try await appModel.requestLifecyclePlanLaunch(operationID: operation, authority: authority, context: context) },
                onRequestLifecyclePlanVerification: { operation, runID, authority, context in try await appModel.requestLifecyclePlanVerification(operationID: operation, runID: runID, authority: authority, context: context) },
                onSelectLifecycleApprovalReview: { operation, challenge, run, prior, authority, context in try await appModel.selectLifecycleApprovalReview(operationID:operation,challenge:challenge,runID:run,replacesID:prior,authority:authority,context:context) },
                onPrepareLifecycleApproval: { operation, authority, context in try await appModel.requestLifecycleApprovalChallenge(operationID: operation, authority: authority, context: context) },
                onRequestLifecycleInterruptionInspection: { operation, attempt, prior, authority, context in try await appModel.requestExternalRemovalInterruptionInspection(operationID: operation, attemptID: attempt, replacesID: prior, authority: authority, context: context) },
                onRequestReviewedLifecycleInterruptionInspection: { operation, attempt, prior, authority, context in try await appModel.requestLifecycleInterruptionInspection(operationID: operation, attemptID: attempt, replacesID: prior, authority: authority, context: context) },
                onRequestLifecycleInspection: { operation, attempt, replaces, authority, context in try await appModel.requestExternalRemovalInspection(operationID: operation, attemptID: attempt, replacesID: replaces, authority: authority, context: context) },
                onRetryLifecyclePlanVerification: { operation, runID, attempt, authority, context in try await appModel.retryLifecyclePlanVerification(operationID: operation, runID: runID, attemptID: attempt, authority: authority, context: context) },
                resources: appModel.fleetResources,
                resourcesError: appModel.fleetResourcesError,
                rescanNotice: appModel.fleetRescanNotice,
                canOperateResources: appModel.canOperateFleetResources,
                isResourceBusy: appModel.isFleetResourceBusy,
                onRescanResource: { name, context in await appModel.rescanFleetResource(name: name, context: context) },
                onApproveResource: { approval, context in await appModel.approveFleetConverge(approval, context: context) },
                onRefresh: refreshFleet,
                issueMutationContext: { appModel.issueMutationContext() },
                onPlan: { pool, desired, size, reason, context in
                    await appModel.planFleetCapacity(
                        pool: pool,
                        desired: desired,
                        size: size,
                        reason: reason,
                        context: context
                    ) != nil
                },
				onOpenReview: { planID, context in await appModel.createFleetPullRequest(planID: planID, context: context) },
				onDispatchApply: { planID, allowDestructive, context in await appModel.dispatchFleetApply(planID: planID, allowDestructive: allowDestructive, context: context) },
				onOpenOperation: openOperation
            )
            .id(appModel.selectedProfileID)
            .onAppear { appModel.setFleetVisible(true) }
            .onDisappear { appModel.setFleetVisible(false) }
        case .fleetBuilder:
            FleetBuilderView()
        case .activity:
            ActivityFeatureView(
                snapshot: appModel.snapshot,
                onOpenOperation: openOperation,
                onShowApps: { appModel.navigate(to: .apps) }
            )
        case .audit:
            ActivityLogFeatureView(
                beaconEvents: appModel.beaconEvents,
                auditEvents: appModel.auditMutations,
                canReadActivity: appModel.canReadRuntime,
                canReadAudit: appModel.canReadAudit,
                onRefresh: refreshActivityLog
            )
            .task(id: appModel.selectedProfileID) { await appModel.refreshActivityLog() }
        }
    }

    private func refresh() {
        Task { await appModel.refresh() }
    }

    private func refreshHost() {
        Task { await appModel.refreshHost() }
    }

    private func refreshActivityLog() {
        Task { await appModel.refreshActivityLog() }
    }

    private func refreshFleet() {
        Task {
            if appModel.connectionState == .online {
                await appModel.refreshFleet()
            } else {
                await appModel.connect()
            }
        }
    }

    private func queue(_ request: NornMaintenanceRequest) {
        let context = appModel.issueMutationContext()
        Task { await appModel.queue(request, context: context) }
    }

    private func openOperation(_ operation: NornOperation) {
        appModel.openOperation(operation)
    }
}

private struct AuthorityContextBanner: View {
    let appModel: NornAppModel

    private var environment: String {
        appModel.assertedEnvironmentID?.capitalized ?? "Environment not asserted"
    }

    private var authority: String {
        guard let asserted = appModel.assertedAuthority else { return "Authority mode not asserted" }
        return asserted == "fleet-only" ? "Fleet-only authority" : asserted
    }

    var body: some View {
        Label("Authenticated: \(environment) · \(appModel.assertedEnvironmentProfile ?? "Profile not asserted") · \(authority)", systemImage: "checkmark.shield.fill")
            .font(.caption.weight(.semibold))
            .foregroundStyle(appModel.isFleetAuthorityOnly ? .purple : .green)
            .accessibilityIdentifier("authority.context.banner")
            .help("Environment and authority are asserted by the authenticated server response.")
    }
}

private struct ProfileMenu: View {
    @Bindable var appModel: NornAppModel

    var body: some View {
        Menu {
            if appModel.profiles.isEmpty {
                Text("Exploring fixture data")
            } else {
                ForEach(appModel.profiles) { profile in
                    Button {
                        Task { await appModel.selectProfile(id: profile.id) }
                    } label: {
                        Label {
                            Text(profile.name + (profile.id == appModel.selectedProfileID ? " ✓" : ""))
                        } icon: {
                            Image(nsImage: (profile.connectionHue ?? .blue).swatch)
                                .renderingMode(.original)
                        }
                    }
                }
            }

            Divider()
            Button("Add Server…", systemImage: "plus") {
                appModel.isShowingProfileEditor = true
            }
            SettingsLink {
                Label("Manage Connections…", systemImage: "gear")
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "point.3.connected.trianglepath.dotted")
                    .foregroundStyle(appModel.selectedProfile?.connectionHue?.color ?? .accentColor)
                Text(appModel.selectedProfile?.name ?? "Explore Norn")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background((appModel.selectedProfile?.connectionHue?.color ?? .accentColor).opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
        }
        .help("Choose a Norn server")
    }
}

private struct ConnectionCard: View {
    @Bindable var appModel: NornAppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var presentation: (title: String, detail: String, symbol: String, tint: Color, animated: Bool) {
        if appModel.isFixtureMode {
            return ("Explore Mode", "Sample data", "sparkles", .purple, false)
        }
        switch appModel.connectionState {
        case .idle:
            return ("Not Connected", "Choose a server", "circle.dashed", .secondary, false)
        case .connecting:
            return ("Connecting", "Negotiating capabilities", "antenna.radiowaves.left.and.right", .accentColor, true)
        case .online:
            return ("Online", "Events are live", "checkmark.circle.fill", .green, false)
        case .reconnecting:
            return ("Reconnecting", "Cached state remains visible", "arrow.triangle.2.circlepath", .orange, true)
        case .offline:
            return ("Offline", "Cached state remains visible", "wifi.slash", .orange, false)
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: presentation.symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(presentation.tint)
                .symbolEffect(.pulse, options: .repeating.speed(0.55), isActive: presentation.animated && !reduceMotion)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(presentation.title)
                    .font(.caption.weight(.semibold))
                Text(presentation.detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if !appModel.isFixtureMode, appModel.connectionState != .online {
                Button {
                    Task { await appModel.connect() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("Reconnect")
            }
        }
        .padding(10)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Norn connection: \(presentation.title). \(presentation.detail)")
    }
}

private struct ErrorBanner: View {
    let message: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(message)
                .font(.callout)
                .lineLimit(2)
                .textSelection(.enabled)
            Spacer(minLength: 12)
            Button("Dismiss", systemImage: "xmark", action: onDismiss)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.35))
        }
        .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Norn request failed. \(message)")
    }
}

#Preview {
    ContentView(appModel: NornAppModel(fixture: NornFixtures.snapshot))
        .frame(width: 1_180, height: 760)
}
