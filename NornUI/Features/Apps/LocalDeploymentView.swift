import SwiftUI

nonisolated enum NornLocalDeploymentLookup: Sendable {
    case missing
    case found(NornLocalDeployment)
}

struct LocalDeploymentView: View {
    @Environment(\.scenePhase) private var scenePhase

    let profileID: UUID?
    let review: NornLaunchReview
    let receipt: NornLaunchReviewReceipt
    let requester: String
    let canUseLocalExecutor: Bool
    let issueMutationContext: () -> NornMutationContext?
    let onLoad: (NornLaunchReview, NornLaunchReviewReceipt, NornMutationContext) async -> NornLocalDeploymentLookup?
    let onPerform: (NornLaunchReview, NornLaunchReviewReceipt, NornLocalDeploymentRequest, String, NornMutationContext) async -> NornLocalDeployment?

    @State private var deployment: NornLocalDeployment?
    @State private var grantIsMissing = false
    @State private var isWorking = false
    @State private var outcomeIsUncertain = false
    @State private var errorMessage: String?
    @State private var confirmationAction: String?
    @State private var lookupID: UUID?
    @State private var mutationAttemptID: UUID?
    @State private var changeAnnouncement: String?
    @State private var announcedChangeKey: String?
    @State private var mutationGate = NornProfileBoundMutationGate<NornLocalDeploymentRequest>()

    var body: some View {
        Section("Local execution") {
            Label("This step runs on the local guest. It requires a grant for this review.", systemImage: "desktopcomputer.and.arrow.down")
                .foregroundStyle(.secondary)

            if let deployment {
                deploymentDetails(deployment)

                if let changeAnnouncement {
                    Label(changeAnnouncement, systemImage: "arrow.triangle.2.circlepath")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Status update: \(changeAnnouncement)")
                }

                if outcomeIsUncertain {
                    Label("The last reply was lost or invalid. Reconcile the saved state before starting another attempt.", systemImage: "exclamationmark.arrow.trianglehead.2.clockwise.rotate.90")
                        .foregroundStyle(.orange)
                }

                nextAction(deployment)
            } else if grantIsMissing {
                Label("No local execution grant exists for this review.", systemImage: "lock")
                    .foregroundStyle(.secondary)
                Button("Check Again") { loadGrant() }.disabled(isWorking)
            } else {
                Button("Check Local Execution Grant") { loadGrant() }.disabled(isWorking)
            }

            if isWorking { ProgressView().controlSize(.small) }
            if let errorMessage { Text(errorMessage).font(.caption).foregroundStyle(.red) }
        }
        .confirmationDialog(confirmationTitle, isPresented: confirmationPresented) {
            if let action = confirmationAction {
                Button(action == "deploy" ? "Deploy to Local Guest" : "Recover Local Guest", role: action == "recover" ? .destructive : nil) {
                    confirmMutation()
                }
            }
            Button("Keep Reviewing", role: .cancel) { cancelConfirmation() }
        } message: {
            Text("This starts one explicit local-lab attempt using the exact granted revision and artifact. It does not run an external build or deploy to a real environment.")
        }
        .task(id: review.id) { await refreshGrant() }
        .onChange(of: profileID) { _, _ in reset() }
        .onChange(of: review.id) { _, _ in reset() }
        .onChange(of: review.digest) { _, _ in reset() }
        .onChange(of: receipt.updatedAt) { _, _ in
            reset()
            loadGrant()
        }
        .onChange(of: canUseLocalExecutor) { _, allowed in if !allowed { reset() } }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                loadGrant()
            } else if phase != .active, mutationAttemptID != nil {
                mutationAttemptID = nil
                isWorking = false
                outcomeIsUncertain = true
                errorMessage = "The app was interrupted during the attempt. Reconcile status to resume safely."
            }
        }
    }

    @ViewBuilder
    private func deploymentDetails(_ value: NornLocalDeployment) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Label(Self.statusLabel(value.status), systemImage: Self.statusIcon(value.status))
                    .font(.headline)
                Spacer()
                Text(Self.actionIsAllowed("deploy", by: value) || Self.actionIsAllowed("recover", by: value) ? "Grant available" : "Grant held")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            LabeledContent("Candidate revision", value: value.revision)
                .textSelection(.enabled)
            LabeledContent("Active revision", value: value.activeRevision.isEmpty ? "Not observed" : value.activeRevision)
                .textSelection(.enabled)

            activeHealth(value)

            if let guidance = Self.reasonGuidance(value.reason) {
                Label(guidance, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !value.reason.isEmpty {
                LabeledContent("Current cause", value: Self.readableIdentifier(value.reason))
            }
        }
        .padding(.vertical, 4)

        DisclosureGroup("Deployment identifiers") {
            LabeledContent("Target", value: value.target)
            LabeledContent("Review digest", value: value.digest).textSelection(.enabled)
            LabeledContent("Artifact", value: value.artifact).textSelection(.enabled)
            LabeledContent("Operation", value: value.operationId.isEmpty ? "Not started" : value.operationId).textSelection(.enabled)
            LabeledContent("Deployment observed", value: value.observedAt.isEmpty ? "Not reported" : value.observedAt)
        }

        let history = Self.historyEvents(from: value)
        if !history.isEmpty {
            DisclosureGroup("Historical checkpoints (\(history.count))") {
                ForEach(Array(history.enumerated()), id: \.offset) { _, event in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Label(Self.stageLabel(event.stage), systemImage: Self.stageIcon(event.stage))
                            Spacer()
                            Text(event.observedAt).foregroundStyle(.secondary)
                        }
                        Text(event.operationId)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        if !event.reason.isEmpty {
                            Text(event.reason).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 3)
                }
                Text("Historical checkpoints are separate from the active revision health shown above. Newest first.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func activeHealth(_ value: NornLocalDeployment) -> some View {
        let health = value.diagnostics?.health
        HStack(alignment: .firstTextBaseline) {
            Label("Active health", systemImage: Self.healthIcon(health))
            Spacer()
            if Self.healthNeedsAttention(health) {
                Text(Self.healthLabel(health)).foregroundStyle(.orange)
            } else {
                Text(Self.healthLabel(health)).foregroundStyle(.secondary)
            }
        }
        if let diagnostics = value.diagnostics {
            LabeledContent("Health checked", value: diagnostics.checkedAt.isEmpty ? "Not reported" : diagnostics.checkedAt)
            LabeledContent("Repair", value: Self.repairLabel(diagnostics.repair))
            if let guidance = Self.diagnosticsGuidance(value) {
                Label(guidance, systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else if let alert = Self.alertGuidance(diagnostics.alert) {
                Label(alert, systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        } else {
            Text("Active health diagnostics have not been reported.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func nextAction(_ value: NornLocalDeployment) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Next action")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(Self.safeNextStep(for: value, outcomeIsUncertain: outcomeIsUncertain))
                .fixedSize(horizontal: false, vertical: true)

            switch Self.recommendedAction(for: value, outcomeIsUncertain: outcomeIsUncertain) {
            case "recover":
                Button("Review and Recover Local Guest") { presentConfirmation(action: "recover", deployment: value) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isWorking)
            case "deploy":
                Button(value.status == "rolled-back" ? "Review and Retry" : "Review and Deploy to Local Guest") { presentConfirmation(action: "deploy", deployment: value) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isWorking)
            case "refresh":
                Button(outcomeIsUncertain ? "Reconcile Status" : "Refresh Status") { loadGrant() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isWorking)
            default:
                EmptyView()
            }

            if Self.recommendedAction(for: value, outcomeIsUncertain: outcomeIsUncertain) == "deploy"
                || Self.recommendedAction(for: value, outcomeIsUncertain: outcomeIsUncertain) == "recover" {
                Button("Refresh status") { loadGrant() }
                    .buttonStyle(.link)
                    .controlSize(.small)
                    .disabled(isWorking)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 86, alignment: .leading)
        .padding(12)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var confirmationPresented: Binding<Bool> {
        Binding(get: { confirmationAction != nil }, set: { if !$0 { cancelConfirmation() } })
    }

    private var confirmationTitle: String {
        confirmationAction == "recover" ? "Recover the local guest?" : "Deploy to the local guest?"
    }

    private func loadGrant() {
        Task { await refreshGrant() }
    }

    private func refreshGrant() async {
        guard !isWorking,
              Self.receiptMatches(review: review, receipt: receipt, requester: requester),
              canUseLocalExecutor,
              let context = issueMutationContext() else { return }
        isWorking = true
        errorMessage = nil
        cancelConfirmation()
        let requestID = UUID()
        lookupID = requestID
        let lookup = await onLoad(review, receipt, context)
        guard lookupID == requestID else { return }
        lookupID = nil
        guard Self.receiptMatches(review: review, receipt: receipt, requester: requester) else {
            isWorking = false
            return
        }
        switch lookup {
        case .found(let value):
            guard Self.grantMatches(value, review: review) else {
                deployment = nil
                grantIsMissing = false
                errorMessage = "The returned grant does not match this exact review."
                isWorking = false
                return
            }
            recordChange(from: deployment, to: value)
            deployment = value
            grantIsMissing = false
            outcomeIsUncertain = false
        case .missing:
            deployment = nil
            grantIsMissing = true
            outcomeIsUncertain = false
        case nil:
            outcomeIsUncertain = true
            errorMessage = "Could not confirm the local execution grant."
        }
        isWorking = false
    }

    private func presentConfirmation(action: String, deployment: NornLocalDeployment) {
        guard !isWorking,
              !outcomeIsUncertain,
              Self.actionIsAllowed(action, by: deployment),
              let request = Self.request(action: action, deployment: deployment) else { return }
        mutationGate.present(request, profileID: profileID, isAuthorized: canUseLocalExecutor)
        confirmationAction = action
    }

    private func confirmMutation() {
        guard !isWorking, let current = deployment,
              let request = mutationGate.confirmedIntent(
                profileID: profileID,
                isAuthorized: canUseLocalExecutor && !outcomeIsUncertain,
                isStillCurrent: { Self.requestMatchesGrant($0, grant: current) && Self.actionIsAllowed($0.action, by: current) }
              ),
              let context = issueMutationContext() else {
            confirmationAction = nil
            return
        }
        confirmationAction = nil
        isWorking = true
        errorMessage = nil
        let idempotencyKey = "local-executor-\(UUID().uuidString.lowercased())"
        let attemptID = UUID()
        mutationAttemptID = attemptID
        Task {
            let result = await onPerform(review, receipt, request, idempotencyKey, context)
            guard mutationAttemptID == attemptID else { return }
            mutationAttemptID = nil
            if let result, Self.grantMatches(result, review: review) {
                recordChange(from: deployment, to: result)
                deployment = result
                outcomeIsUncertain = false
            } else {
                outcomeIsUncertain = true
                errorMessage = "The execution outcome is uncertain. Reconcile status before another explicit attempt."
            }
            isWorking = false
        }
    }

    private func cancelConfirmation() {
        confirmationAction = nil
        mutationGate.dismiss()
    }

    private func reset() {
        lookupID = nil
        mutationGate.invalidate()
        confirmationAction = nil
        mutationAttemptID = nil
        deployment = nil
        grantIsMissing = false
        isWorking = false
        outcomeIsUncertain = false
        errorMessage = nil
        changeAnnouncement = nil
        announcedChangeKey = nil
    }

    private func recordChange(from previous: NornLocalDeployment?, to current: NornLocalDeployment) {
        guard let previous else { return }
        guard let announcement = Self.changeAnnouncement(from: previous, to: current) else {
            changeAnnouncement = nil
            return
        }
        let key = Self.materialStateKey(current)
        guard announcedChangeKey != key else { return }
        announcedChangeKey = key
        changeAnnouncement = announcement
    }

    static func receiptMatches(review: NornLaunchReview, receipt: NornLaunchReviewReceipt, requester: String) -> Bool {
        !requester.isEmpty && review.isLocal && receipt.status == .rehearsed
            && receipt.reviewId == review.id && receipt.digest == review.digest
            && receipt.requester == requester && receipt.operationId?.isEmpty == false
    }

    static func grantMatches(_ grant: NornLocalDeployment, review: NornLaunchReview) -> Bool {
        grant.reviewId == review.id && grant.digest == review.digest
            && grant.revision == review.scenario.plan.intent.revision
            && grant.target == "local-guest"
    }

    static func healthHold(_ deployment: NornLocalDeployment) -> Bool {
        guard let diagnostics = deployment.diagnostics else { return false }
        return !["healthy", "idle"].contains(normalized(diagnostics.health))
    }

    static func repairHold(_ deployment: NornLocalDeployment) -> Bool {
        guard let diagnostics = deployment.diagnostics else { return false }
        return !["enabled", "manual"].contains(normalized(diagnostics.repair))
    }

    static func actionIsAllowed(_ action: String, by grant: NornLocalDeployment) -> Bool {
        action == "deploy"
            ? grant.canDeploy && !healthHold(grant) && !repairHold(grant) && !deploymentReasonBlocksDeploy(grant.reason)
            : action == "recover" && grant.canRecover
    }

    static func request(action: String, deployment: NornLocalDeployment) -> NornLocalDeploymentRequest? {
        guard actionIsAllowed(action, by: deployment), deployment.target == "local-guest" else { return nil }
        return .init(action: action, digest: deployment.digest, revision: deployment.revision, artifact: deployment.artifact, target: "local-guest")
    }

    static func requestMatchesGrant(_ request: NornLocalDeploymentRequest, grant: NornLocalDeployment) -> Bool {
        request.digest == grant.digest && request.revision == grant.revision
            && request.artifact == grant.artifact && request.target == grant.target
    }

    static func historyEvents(from deployment: NornLocalDeployment) -> [NornLocalDeployment.Event] {
        Array((deployment.timeline ?? []).prefix(32))
    }

    static func needsRunningRefresh(_ deployment: NornLocalDeployment) -> Bool {
        deployment.status == "running"
    }

    static func safeNextStep(for deployment: NornLocalDeployment, outcomeIsUncertain: Bool) -> String {
        if outcomeIsUncertain {
            return "Reconcile status before choosing any action. No attempt resumes automatically."
        }
        if needsRunningRefresh(deployment) {
            return "This operation is still running. Refresh when you are ready to check its current status."
        }
        if deployment.canRecover {
            return "Recovery is available. Review the history, then confirm one explicit recovery attempt."
        }
        if actionIsAllowed("deploy", by: deployment) {
            return deployment.status == "rolled-back"
                ? "Review the failure before trying again."
                : "Check the revision and artifact before confirming deployment."
        }
        if let guidance = reasonGuidance(deployment.reason) { return guidance }
        if let guidance = diagnosticsGuidance(deployment) { return guidance }
        if deployment.status == "verified" { return "Deployment verified. No further action is needed." }
        return "No local action is currently allowed. Reconcile status after resolving the recorded reason."
    }

    static func recommendedAction(for deployment: NornLocalDeployment, outcomeIsUncertain: Bool) -> String {
        if outcomeIsUncertain || needsRunningRefresh(deployment) { return "refresh" }
        if deployment.canRecover { return "recover" }
        if actionIsAllowed("deploy", by: deployment) { return "deploy" }
        return "refresh"
    }

    static func deploymentReasonBlocksDeploy(_ reason: String) -> Bool {
        ["inventory_clock_skew", "inventory_unavailable", "admission_hold", "review_recheck_required"].contains(normalized(reason))
    }

    static func reasonGuidance(_ reason: String) -> String? {
        switch normalized(reason) {
        case "inventory_clock_skew":
            return "The guest clock is ahead. Sync the guest clock, then refresh status before deploying."
        case "inventory_unavailable":
            return "Guest inventory is unavailable. Restore inventory access, then refresh status before deploying."
        case "review_recheck_required":
            #if DEBUG && NORN_MANUAL
            return "Refresh Status checks the guest again without deploying. If still blocked, check inventory and review evidence."
            #else
            return "The review no longer passes preflight. Refresh the evidence and review the deployment again."
            #endif
        case "admission_hold":
            return "An admission hold blocks deployment. Resolve the hold, then refresh status."
        default:
            return nil
        }
    }

    static func healthLabel(_ health: String?) -> String {
        guard let health, !health.isEmpty else { return "Not reported" }
        switch normalized(health) {
        case "healthy": return "Healthy"
        case "unhealthy": return "Unhealthy"
        case "unknown": return "Unknown"
        case "idle": return "Idle"
        default: return "Unknown"
        }
    }

    static func healthIcon(_ health: String?) -> String {
        switch normalized(health ?? "") {
        case "healthy": return "checkmark.circle.fill"
        case "unhealthy": return "exclamationmark.octagon.fill"
        case "idle": return "pause.circle"
        default: return "questionmark.circle"
        }
    }

    static func healthNeedsAttention(_ health: String?) -> Bool {
        normalized(health ?? "") == "unhealthy"
    }

    static func diagnosticsGuidance(_ deployment: NornLocalDeployment) -> String? {
        guard let diagnostics = deployment.diagnostics else { return nil }
        if healthHold(deployment) {
            return normalized(diagnostics.health) == "unhealthy"
                ? "Check the active worker: it is unhealthy. Then refresh status before deploying."
                : "Active worker health must be Healthy or Idle. Resolve diagnostics, then refresh status before deploying."
        }
        if repairHold(deployment) {
            return normalized(diagnostics.repair) == "paused"
                ? "Automatic repair is paused. Review the last attempt and resolve the repair failure before deploying."
                : "Repair status is unknown. Check the executor and refresh status before deploying."
        }
        return nil
    }

    static func repairLabel(_ repair: String) -> String {
        switch normalized(repair) {
        case "manual": return "Manual"
        case "enabled": return "Enabled"
        case "paused": return "Paused"
        case "unknown": return "Unknown"
        default: return repair.isEmpty ? "Not reported" : "Unknown"
        }
    }

    static func alertGuidance(_ alert: String) -> String? {
        switch normalized(alert) {
        case "", "none": return nil
        case "verified": return "The active revision is verified."
        case "rollback": return "The candidate was rolled back."
        case "attention": return "The active revision needs operator attention."
        case "blocked": return "The active revision is blocked."
        case "unhealthy": return "The active revision is unhealthy."
        case "repair-paused": return "Automatic repair is paused."
        case "unavailable": return "Active revision diagnostics are unavailable."
        default: return "An unrecognized active revision alert was reported."
        }
    }

    static func materialStateKey(_ deployment: NornLocalDeployment) -> String {
        let diagnostics = deployment.diagnostics
        let latest = deployment.timeline?.first
        return [
            deployment.status,
            deployment.operationId,
            deployment.activeRevision,
            deployment.reason,
            String(deployment.canDeploy),
            String(deployment.canRecover),
            diagnostics?.health ?? "",
            diagnostics?.repair ?? "",
            diagnostics?.alert ?? "",
            latest?.operationId ?? "",
            latest?.stage ?? "",
            latest?.reason ?? ""
        ].joined(separator: "\u{1f}")
    }

    static func changeAnnouncement(from previous: NornLocalDeployment, to current: NornLocalDeployment) -> String? {
        guard materialStateKey(previous) != materialStateKey(current) else { return nil }
        if previous.activeRevision != current.activeRevision {
            return current.activeRevision.isEmpty
                ? "The active revision is no longer reported."
                : "The active revision changed to \(current.activeRevision)."
        }
        if previous.diagnostics?.health != current.diagnostics?.health {
            return "Active revision health is now \(healthLabel(current.diagnostics?.health).lowercased())."
        }
        if previous.status != current.status {
            return "Deployment status changed to \(statusLabel(current.status).lowercased())."
        }
        return "Local deployment details changed. Review the current status and next action."
    }

    static func readableIdentifier(_ value: String) -> String {
        value.replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .capitalized
    }

    private static func normalized(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func statusLabel(_ status: String) -> String {
        readableIdentifier(status)
    }

    private static func statusIcon(_ status: String) -> String {
        switch normalized(status) {
        case "verified": return "checkmark.circle.fill"
        case "running": return "clock.arrow.circlepath"
        case "blocked", "attention", "interrupted": return "exclamationmark.triangle.fill"
        default: return "circle"
        }
    }

    private static func stageLabel(_ stage: String) -> String {
        stage.capitalized.replacingOccurrences(of: "-", with: " ")
    }

    private static func stageIcon(_ stage: String) -> String {
        switch stage {
        case "verified": return "checkmark.circle.fill"
        case "rolled-back": return "arrow.uturn.backward.circle"
        case "blocked", "attention", "interrupted": return "exclamationmark.triangle.fill"
        default: return "clock.arrow.circlepath"
        }
    }
}
