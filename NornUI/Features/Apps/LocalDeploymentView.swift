import SwiftUI

nonisolated enum NornLocalDeploymentLookup: Sendable {
    case missing
    case found(NornLocalDeployment)
}

struct LocalDeploymentView: View {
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
    @State private var mutationGate = NornProfileBoundMutationGate<NornLocalDeploymentRequest>()

    var body: some View {
        Section("Local execution") {
            Label("Execution is separate from the recorded simulation. It requires an operator-provisioned grant for this exact review and expires server-side.", systemImage: "desktopcomputer.and.arrow.down")
                .foregroundStyle(.secondary)

            if let deployment {
                deploymentDetails(deployment)

                if outcomeIsUncertain {
                    Label("The last reply was lost or invalid. Reconcile the saved state before starting another attempt.", systemImage: "exclamationmark.arrow.trianglehead.2.clockwise.rotate.90")
                        .foregroundStyle(.orange)
                }

                HStack {
                    Button("Reconcile Status") { loadGrant() }.disabled(isWorking)
                    Spacer()
                    Button("Recover Local Guest") { presentConfirmation(action: "recover", deployment: deployment) }
                        .disabled(isWorking || outcomeIsUncertain || !deployment.canRecover)
                    Button("Deploy to Local Guest") { presentConfirmation(action: "deploy", deployment: deployment) }
                        .disabled(isWorking || outcomeIsUncertain || !deployment.canDeploy)
                }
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
        .onChange(of: profileID) { _, _ in reset() }
        .onChange(of: review.id) { _, _ in reset() }
        .onChange(of: review.digest) { _, _ in reset() }
        .onChange(of: receipt.updatedAt) { _, _ in reset() }
        .onChange(of: canUseLocalExecutor) { _, allowed in if !allowed { reset() } }
    }

    @ViewBuilder
    private func deploymentDetails(_ value: NornLocalDeployment) -> some View {
        LabeledContent("Grant", value: value.canDeploy || value.canRecover ? "Available" : "Held")
        LabeledContent("Status", value: value.status.capitalized.replacingOccurrences(of: "-", with: " "))
        LabeledContent("Target", value: value.target)
        LabeledContent("Review digest", value: value.digest).textSelection(.enabled)
        LabeledContent("Revision", value: value.revision).textSelection(.enabled)
        LabeledContent("Artifact", value: value.artifact).textSelection(.enabled)
        LabeledContent("Operation", value: value.operationId.isEmpty ? "Not started" : value.operationId).textSelection(.enabled)
        LabeledContent("Active revision", value: value.activeRevision.isEmpty ? "Not observed" : value.activeRevision).textSelection(.enabled)
        LabeledContent("Observed", value: value.observedAt.isEmpty ? "Not observed" : value.observedAt)
        if !value.reason.isEmpty { LabeledContent("Reason", value: value.reason) }
    }

    private var confirmationPresented: Binding<Bool> {
        Binding(get: { confirmationAction != nil }, set: { if !$0 { cancelConfirmation() } })
    }

    private var confirmationTitle: String {
        confirmationAction == "recover" ? "Recover the local guest?" : "Deploy to the local guest?"
    }

    private func loadGrant() {
        guard !isWorking,
              Self.receiptMatches(review: review, receipt: receipt, requester: requester),
              canUseLocalExecutor,
              let context = issueMutationContext() else { return }
        isWorking = true
        errorMessage = nil
        Task {
            let lookup = await onLoad(review, receipt, context)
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
                deployment = value
                grantIsMissing = false
                outcomeIsUncertain = false
            case .missing:
                deployment = nil
                grantIsMissing = true
                outcomeIsUncertain = false
            case nil:
                errorMessage = "Could not confirm the local execution grant."
            }
            isWorking = false
        }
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
        guard let current = deployment,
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
        Task {
            if let result = await onPerform(review, receipt, request, idempotencyKey, context),
               Self.grantMatches(result, review: review) {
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
        mutationGate.invalidate()
        confirmationAction = nil
        deployment = nil
        grantIsMissing = false
        outcomeIsUncertain = false
        errorMessage = nil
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

    static func actionIsAllowed(_ action: String, by grant: NornLocalDeployment) -> Bool {
        action == "deploy" ? grant.canDeploy : action == "recover" && grant.canRecover
    }

    static func request(action: String, deployment: NornLocalDeployment) -> NornLocalDeploymentRequest? {
        guard actionIsAllowed(action, by: deployment), deployment.target == "local-guest" else { return nil }
        return .init(action: action, digest: deployment.digest, revision: deployment.revision, artifact: deployment.artifact, target: "local-guest")
    }

    static func requestMatchesGrant(_ request: NornLocalDeploymentRequest, grant: NornLocalDeployment) -> Bool {
        request.digest == grant.digest && request.revision == grant.revision
            && request.artifact == grant.artifact && request.target == grant.target
    }
}
