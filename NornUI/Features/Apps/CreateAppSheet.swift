import AppKit
import Foundation
import SwiftUI

struct CreateAppSheet: View {
    private enum CreationSource: String, CaseIterable, Identifiable {
        case blank = "Blank draft"
        case repository = "From repository"

        var id: Self { self }
    }

    @Environment(\.dismiss) private var dismiss
    let profileID: UUID?
    let canCreate: Bool
    let environment: String
    var initialReviewID: String? = nil
    var isInboxReview: Bool = false
    @State private var source: CreationSource = .blank
    @State private var name = ""
    @State private var kind: NornAppTemplateKind = .endpoint
    @State private var port = 8080
    @State private var repository = ""
    @State private var ref = "main"
    @State private var resumeID = ""
    @State private var selectedWorkloads = Set<String>()
    @State private var dockerfileMappings: [String: String] = [:]
    @State private var review: NornLaunchReview?
    @State private var reviewStatus: NornLaunchReviewStatusLookup?
    @State private var rehearsal: NornLaunchRehearsal?
    @State private var isReviewStale = false
    @State private var statusCheckFailed = false
    @State private var isWorking = false
    @State private var errorMessage: String?
    @State private var isConfirmingCancellation = false
    @State private var inboxDecision: NornLaunchReviewAction?
    @State private var isPlanExpanded = false
    @State private var didInspectPlan = false
    @State private var statusRequestGeneration = 0
    @State private var didStartInitialReview = false
    @State private var mutationGate = NornProfileBoundMutationGate<NornCreateAppRequest>()
    let canUseLocalExecutor: Bool
    let localExecutorRequester: String?
    let issueMutationContext: () -> NornMutationContext?
    let onCreate: (NornCreateAppRequest, NornMutationContext) async -> Bool
    let onReview: (NornLaunchReviewRequest, NornMutationContext) async -> NornLaunchReview?
    let onResumeReview: (String, NornMutationContext) async -> NornLaunchReview?
    let onReviewStatus: (String, NornMutationContext) async -> NornLaunchReviewStatusLookup?
    let onReviewRehearsal: (String, NornMutationContext) async -> NornRehearsalLookup?
    let onReviewAction: (String, String, NornLaunchReviewAction, String, NornMutationContext) async -> NornLaunchReviewReceipt?
    let onLocalDeployment: (NornLaunchReview, NornLaunchReviewReceipt, NornMutationContext) async -> NornLocalDeploymentLookup?
    let onPerformLocalDeployment: (NornLaunchReview, NornLaunchReviewReceipt, NornLocalDeploymentRequest, String, NornMutationContext) async -> NornLocalDeployment?

    private var normalizedName: String {
        name.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "-" }
    }

    private var isBlankValid: Bool {
        normalizedName.range(of: "^[a-z0-9][a-z0-9-]*$", options: .regularExpression) != nil
            && (kind == .worker || (1 ... 65535).contains(port))
    }

    private var trimmedRepository: String { repository.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedRef: String { ref.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isRepositoryValid: Bool { !normalizedName.isEmpty && !trimmedRepository.isEmpty && !trimmedRef.isEmpty && (review == nil || !selectedWorkloads.isEmpty) }
    private var isRepositoryMode: Bool { isInboxReview || source == .repository }
    private var showsExecution: Bool {
        guard canUseLocalExecutor, !isInboxReview, !isReviewStale, !statusCheckFailed,
              let review, let receipt = reviewStatus?.receipt, let requester = localExecutorRequester else { return false }
        return LocalDeploymentView.receiptMatches(review: review, receipt: receipt, requester: requester)
    }

    private var reviewReceipt: NornLaunchReviewReceipt? { reviewStatus?.receipt }
    private var pendingReviewPollingID: String? {
        guard let review,
              reviewReceipt?.status == .pending,
              !isReviewStale,
              !isWorking,
              !statusCheckFailed else { return nil }
        return "\(review.id):\(review.digest)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text(isInboxReview ? "Review Launch Request" : "Create App").font(.title2.weight(.semibold))
                Text(isInboxReview
                     ? "Inspect the disabled local plan before making an independent decision."
                     : source == .blank
                     ? "Norn creates a safe InfraSpec draft with deployment disabled."
                     : "Analyze a repository and review the proposed launch scenario before creating anything.")
                    .foregroundStyle(.secondary)
            }

            if !isInboxReview {
                Picker("Creation source", selection: $source) {
                    ForEach(CreationSource.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            }

            if isRepositoryMode {
                repositoryForm
                    .formStyle(.grouped)
                    .frame(minHeight: 240, idealHeight: 440, maxHeight: 500)
            } else {
                blankForm
            }

            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red).accessibilityLabel("Error: \(errorMessage)")
            }

            HStack {
                if isWorking {
                    ProgressView().controlSize(.small)
                } else if isRepositoryMode, let review, !isReviewStale {
                    if let rehearsal {
                        Text("Dry run · " + rehearsal.status.rawValue.capitalized)
                            .font(.callout.monospacedDigit())
                    } else {
                        Text(reviewReceipt?.status.rawValue.capitalized ?? (review.isReady ? "Ready for review" : "Needs attention"))
                            .foregroundStyle(.secondary)
                    }
                    if let receipt = reviewReceipt, receipt.status != .pending {
                        Button("Refresh Status") { refreshReviewStatus() }.buttonStyle(.link)
                    }
                }
                Spacer()
                Button(showsExecution ? "Close" : "Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction).disabled(isWorking)
                if !isRepositoryMode {
                    Button("Create Draft") { createBlankDraft() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!isBlankValid || isWorking || !canCreate)
                        .help(canCreate ? "Create a disabled app draft" : "Requires authenticated api:write and the app-creation capability")
                } else if !showsExecution {
                    repositoryAction
                        .buttonStyle(.borderedProminent)
                        .disabled(isWorking || !canCreate)
                }
            }
        }
        .padding(20)
        .frame(width: 600)
        .interactiveDismissDisabled(isWorking)
        .confirmationDialog("Cancel this review?", isPresented: $isConfirmingCancellation) {
            Button("Cancel Review", role: .destructive) { performReviewAction(.cancel) }
            Button("Keep Review", role: .cancel) {}
        } message: {
            Text("This asks Norn to cancel the saved review as its requester. It does not dismiss this window or affect a deployment.")
        }
        .confirmationDialog(inboxDecisionTitle, isPresented: inboxDecisionPresented) {
            if let action = inboxDecision {
                Button(action == .approve ? "Approve Local Rehearsal" : "Reject Review", role: action == .reject ? .destructive : nil) {
                    inboxDecision = nil
                    performReviewAction(action)
                }
            }
            Button("Keep Reviewing", role: .cancel) { inboxDecision = nil }
        } message: {
            Text("Confirm the decision for this exact reviewed digest. Approval permits one local simulation only; it does not deploy, queue a runner, or grant requester authority.")
        }
        .onChange(of: profileID) { _, _ in invalidateAndDismiss() }
        .onChange(of: canCreate) { _, _ in invalidateAndDismiss() }
        .onChange(of: source) { _, _ in errorMessage = nil }
        .task(id: initialReviewID) {
            guard !didStartInitialReview,
                  let id = initialReviewID?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !id.isEmpty else { return }
            didStartInitialReview = true
            source = .repository
            resumeID = id
            await resumeReview(id)
        }
        .task(id: pendingReviewPollingID) {
            guard let review, pendingReviewPollingID != nil else { return }
            await pollPendingReview(review)
        }
    }

    private var inboxDecisionPresented: Binding<Bool> {
        Binding(
            get: { inboxDecision != nil },
            set: { if !$0 { inboxDecision = nil } }
        )
    }

    private var inboxDecisionTitle: String {
        inboxDecision == .approve ? "Approve this reviewed plan?" : "Reject this reviewed plan?"
    }

    private func changeSource() {
        review = nil
        reviewStatus = nil
        rehearsal = nil
        isReviewStale = false
        statusCheckFailed = false
        ref = "main"
        dockerfileMappings = [:]
        selectedWorkloads = []
        errorMessage = nil
        resumeID = ""
        isPlanExpanded = false
        didInspectPlan = false
        statusRequestGeneration += 1
    }

    @ViewBuilder
    private var repositoryAction: some View {
        if let review {
            if isInboxReview {
                if statusCheckFailed {
                    Button("Check Review Status") { refreshReviewStatus() }
                } else if reviewReceipt?.status == .pending {
                    HStack {
                        Button("Reject") { inboxDecision = .reject }
                            .disabled(!canPerform(.reject, on: review))
                        Button("Approve Local Rehearsal") { inboxDecision = .approve }
                            .disabled(!canPerform(.approve, on: review))
                    }
                } else {
                    Button("Refresh Status") { refreshReviewStatus() }
                }
            } else if isReviewStale {
                Button("Review Changes") { createReview() }.disabled(!isRepositoryValid)
            } else if !review.isLocal || !review.isReady {
                Button("Recheck Readiness") { createReview() }.disabled(!isRepositoryValid)
            } else {
                if statusCheckFailed {
                    Button("Check Review Status") { refreshReviewStatus() }
                } else {
                    switch reviewReceipt?.status {
                case nil:
                    Button("Request Approval") { performReviewAction(.request) }
                        .disabled(!canRequestApproval(review))
                case .pending:
                    Button("Check Approval Status") { refreshReviewStatus() }
                case .approved:
                    Button("Submit Local Dry Run") { performReviewAction(.submit) }
                        .disabled(!canSubmitDryRun(review))
                case .rehearsed:
                    Button("Refresh Rehearsal Result") { refreshRehearsal(review) }
                case .rejected:
                    Button("Change Source") { changeSource() }
                case .cancelled:
                    Button("Change Source") { changeSource() }
                    }
                }
            }
        } else if isInboxReview {
            Button("Open Saved Review") { resumeReview() }
                .disabled(resumeID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } else if !resumeID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Button("Resume Review") { resumeReview() }
        } else {
            Button("Review Repository") { createReview() }
                .keyboardShortcut(.defaultAction)
                .disabled(!isRepositoryValid)
        }
    }

    private var blankForm: some View {
        Form {
            appNameField
            Picker("Template", selection: $kind) {
                Label("Endpoint", systemImage: "network").tag(NornAppTemplateKind.endpoint)
                Label("Worker", systemImage: "gearshape.2").tag(NornAppTemplateKind.worker)
            }
            .pickerStyle(.segmented)
            if kind == .endpoint { TextField("Container port", value: $port, format: .number.grouping(.never)) }
            LabeledContent("Deployment") { Label("Off", systemImage: "lock.shield").foregroundStyle(.secondary) }
        }
    }

    private var repositoryForm: some View {
        Form {
            appNameField.disabled(review != nil || isInboxReview)
            TextField("Repository", text: $repository, prompt: Text("https://github.com/owner/repository.git"))
                .textContentType(.URL).disabled(review != nil || isInboxReview)
            TextField("Branch or full SHA", text: $ref, prompt: Text("main")).disabled(review != nil || isInboxReview)

            if let review {
                if !isInboxReview {
                    Button("Change source") { changeSource() }.disabled(isWorking)
                }
                reviewDetails(review)
            } else {
                LabeledContent("Resume review") {
                    TextField("Review ID", text: $resumeID).textFieldStyle(.roundedBorder)
                }
                Text(isInboxReview
                     ? "Open the saved inbox review, inspect its disabled plan, then make an independent decision."
                     : "Enter a saved review ID to continue, or provide repository details to begin a new review.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var appNameField: some View {
        TextField("Name", text: $name, prompt: Text("orders-api"))
            .onChange(of: name) { _, value in if value != normalizedName { name = normalizedName } }
    }

    @ViewBuilder
    private func reviewDetails(_ review: NornLaunchReview) -> some View {
        Section("Review") {
            LabeledContent("Review ID", value: review.id).textSelection(.enabled)
            LabeledContent("Environment", value: review.scenario.plan.intent.environment)
            DisclosureGroup(isExpanded: Binding(
                get: { isPlanExpanded },
                set: {
                    isPlanExpanded = $0
                    if $0 { didInspectPlan = true }
                }
            )) {
                Text(review.scenario.plan.specYaml).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            } label: {
                Text("Disabled plan")
            }
            LabeledContent("Resolved revision", value: review.scenario.plan.intent.revision ?? "Not resolved")
            LabeledContent("Readiness", value: review.scenario.readiness.status)
            LabeledContent("Verification", value: review.scenario.verification.status)
        }

        Section("Workloads") {
            if review.scenario.discovery.workloads.isEmpty {
                Text("No workloads were discovered.").foregroundStyle(.secondary)
            }
            ForEach(review.scenario.discovery.workloads) { workload in
                VStack(alignment: .leading, spacing: 6) {
                    Toggle(isOn: workloadSelectionBinding(workload.name)) {
                        HStack {
                            Text(workload.name)
                            Text(workload.kind).foregroundStyle(.secondary)
                            if let port = workload.port { Text(verbatim: ":\(port)").foregroundStyle(.secondary) }
                        }
                    }
                    .disabled(isInboxReview)
                    if !review.candidates.isEmpty {
                        Menu("Choose Dockerfile") {
                            ForEach(review.candidates, id: \.self) { path in
                                Button(path) {
                                    dockerfileMappings[workload.name] = path
                                    markReviewStale()
                                }
                            }
                        }.disabled(isInboxReview || !selectedWorkloads.contains(workload.name))
                    }
                    TextField("Dockerfile path", text: dockerfileBinding(workload))
                        .textFieldStyle(.roundedBorder)
                        .disabled(isInboxReview || !selectedWorkloads.contains(workload.name))
                }
            }
        }

        Section("Guided progress") {
            ProgressView(value: stageProgress)
            LabeledContent("Stage", value: stageLabel)
            Text(nextActionMessage).font(.caption).foregroundStyle(.secondary)
            if reviewReceipt?.status == .pending {
                Text("Status refreshes automatically while this review is visible, with increasing delay between checks.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Refresh Status Now") { refreshReviewStatus() }
                    .disabled(isWorking)
            }
        }

        let findings = review.scenario.readiness.findings + review.scenario.verification.findings
        Section(review.blockingFindings.isEmpty ? "Review findings" : "Review blockers") {
            if findings.isEmpty {
                Label("No findings reported", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            }
            ForEach(findings) { finding in
                VStack(alignment: .leading, spacing: 3) {
                    Label(finding.message, systemImage: finding.blocksReview ? "exclamationmark.octagon.fill" : "info.circle")
                        .foregroundStyle(finding.blocksReview ? .red : .primary)
                    Text(finding.action).font(.caption).foregroundStyle(.secondary)
                }
            }
        }

        Section("Local dry run") {
            Label("Approval allows one simulation. Deploying requires a separate grant and confirmation.", systemImage: "lock.shield")
                .foregroundStyle(.secondary)

            if !review.isLocal {
                Label("Dry-run submission is limited to reviews whose environment is local.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            } else if !review.isReady {
                Label("Resolve the blockers and refresh readiness. Verification follows the local dry run.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            } else if isReviewStale {
                Label("Workload selections changed. Review changes before requesting approval.", systemImage: "arrow.clockwise.circle")
                    .foregroundStyle(.orange)
            }

            if let receipt = reviewReceipt {
                LabeledContent("Approval status", value: receipt.status.rawValue.capitalized)
                LabeledContent("Updated", value: receipt.updatedAt)
                if let decider = receipt.decider { LabeledContent("Decider", value: decider) }
                if let operationID = receipt.operationId {
                    LabeledContent("Dry-run operation", value: operationID).textSelection(.enabled)
                }
                Text(receiptMessage(receipt)).font(.caption).foregroundStyle(.secondary)
            } else {
                Text(reviewStatus == .missing
                     ? "No approval request has been recorded for this review."
                     : "No approval status has been loaded for this review.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            if !isInboxReview, let status = reviewReceipt?.status, status == .pending || status == .approved {
                Button("Cancel Review", role: .destructive) { isConfirmingCancellation = true }
                    .disabled(isWorking || statusCheckFailed)
            }

            if showsExecution {
                DisclosureGroup("Dry-run results") {
                    rehearsalDetails(review)
                    Button("Refresh Rehearsal Result") { refreshRehearsal(review) }.disabled(isWorking)
                }
            } else if reviewReceipt?.status == .rehearsed {
                rehearsalDetails(review)
            }
        }

        if showsExecution, let receipt = reviewReceipt, let requester = localExecutorRequester {
            LocalDeploymentView(
                profileID: profileID,
                review: review,
                receipt: receipt,
                requester: requester,
                canUseLocalExecutor: canUseLocalExecutor,
                issueMutationContext: issueMutationContext,
                onLoad: onLocalDeployment,
                onPerform: onPerformLocalDeployment
            )
        }
    }

    @ViewBuilder
    private func rehearsalDetails(_ review: NornLaunchReview) -> some View {
        Label("Recorded simulation results", systemImage: "clock.arrow.circlepath")
            .foregroundStyle(.secondary)

        if let rehearsal {
            LabeledContent("Rehearsal status", value: rehearsal.status.rawValue.capitalized.replacingOccurrences(of: "-", with: " "))
            LabeledContent("Mode", value: rehearsal.mode.rawValue)
            LabeledContent("Requested revision", value: rehearsal.revision).textSelection(.enabled)
            LabeledContent("Observed active revision", value: rehearsal.activeRevision.isEmpty ? "Not observed" : rehearsal.activeRevision).textSelection(.enabled)
            LabeledContent("Verification", value: rehearsal.verification.status)
            LabeledContent("Recorded at", value: rehearsal.updatedAt)

            Text(Self.rehearsalNextAction(
                mode: rehearsal.mode,
                status: rehearsal.status,
                hasCheckpoints: !rehearsal.observations.isEmpty
            ))
            .font(.caption)
            .foregroundStyle(.secondary)

            Button("Copy Safe Diagnostic") { copySafeDiagnostic(rehearsal) }
                .help("Copies validated identifiers, status, and recorded time only")

            if rehearsal.observations.isEmpty {
                Label("No observations were recorded for this simulation.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            } else {
                Label("These observations came from the local simulation.", systemImage: "clock")
                    .foregroundStyle(.secondary)
                DisclosureGroup("Checkpoint history") {
                    ForEach(rehearsal.observations) { observation in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(observation.name)
                            Text("\(observation.observedAt) · \(observation.signal.rawValue) · \(observation.result.rawValue)")
                                .font(.caption).foregroundStyle(.secondary)
                            Text(observation.revision).font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                }
            }

            if !rehearsal.events.isEmpty {
                DisclosureGroup("Events") {
                    ForEach(Array(rehearsal.events.enumerated()), id: \.offset) { _, event in
                        Text(event).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
            }

            if !rehearsal.verification.findings.isEmpty {
                DisclosureGroup("Verification findings") {
                    ForEach(rehearsal.verification.findings) { finding in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(finding.message)
                            Text(finding.action).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } else {
            Text("No simulation result is available. Refresh to check for a saved result.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func copySafeDiagnostic(_ rehearsal: NornLaunchRehearsal) {
        let diagnostic = Self.safeDiagnostic(
            reviewID: rehearsal.reviewId,
            operationID: rehearsal.operationId,
            requestedRevision: rehearsal.revision,
            activeRevision: rehearsal.activeRevision,
            mode: rehearsal.mode,
            status: rehearsal.status,
            recordedAt: rehearsal.updatedAt
        )
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(diagnostic, forType: .string)
    }

    static func rehearsalNextAction(
        mode: NornLaunchRehearsal.Mode,
        status: NornLaunchRehearsal.Status,
        hasCheckpoints: Bool
    ) -> String {
        if mode == .failedCanary {
            return "The previous revision is active in the simulation. Check the worker and fix the failed canary before retrying."
        }
        if status == .interrupted || mode == .interrupted {
            return "Reconnect and refresh once. Resume this review if the interruption persists."
        }
        if !hasCheckpoints {
            return "Refresh to check for a saved result. If it is missing, do not infer success from the receipt."
        }
        if status == .rolledBack {
            return "Before retrying, inspect the failed checkpoint and confirm the restored revision."
        }
        if status == .verified {
            return "The simulation passed. After deployment, verify live health separately."
        }
        return "Resolve the blocked check before retrying."
    }

    static func safeDiagnostic(
        reviewID: String,
        operationID: String,
        requestedRevision: String,
        activeRevision: String,
        mode: NornLaunchRehearsal.Mode,
        status: NornLaunchRehearsal.Status,
        recordedAt: String
    ) -> String {
        let active = activeRevision.isEmpty ? "not-observed" : validatedRevision(activeRevision)
        return [
            "Norn local rehearsal diagnostic",
            "evidence=api-rehearsal-history",
            "checkpoint_scope=local-simulation",
            "live_health=not-observed",
            "review_id=\(validatedIdentifier(reviewID))",
            "operation_id=\(validatedIdentifier(operationID))",
            "requested_revision=\(validatedRevision(requestedRevision))",
            "observed_active_revision=\(active)",
            "status=\(status.rawValue)",
            "mode=\(mode.rawValue)",
            "recorded_at=\(validatedTimestamp(recordedAt))",
        ].joined(separator: "\n")
    }

    private static func validatedIdentifier(_ value: String) -> String {
        guard (1 ... 128).contains(value.count),
              value.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._:-").contains($0) }) else {
            return "unavailable"
        }
        return value
    }

    private static func validatedRevision(_ value: String) -> String {
        guard (7 ... 64).contains(value.count),
              value.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "0123456789abcdefABCDEF").contains($0) }) else {
            return "unavailable"
        }
        return value
    }

    private static func validatedTimestamp(_ value: String) -> String {
        guard (10 ... 40).contains(value.count),
              value.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "0123456789-:TtZz.+").contains($0) }) else {
            return "unavailable"
        }
        let parser = ISO8601DateFormatter()
        if parser.date(from: value) != nil { return value }
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return parser.date(from: value) == nil ? "unavailable" : value
    }

    private func workloadSelectionBinding(_ name: String) -> Binding<Bool> {
        Binding(
            get: { selectedWorkloads.contains(name) },
            set: { selected in
                if selected { selectedWorkloads.insert(name) } else { selectedWorkloads.remove(name) }
                markReviewStale()
            }
        )
    }

    private func dockerfileBinding(_ workload: NornLaunchScenario.Discovery.Workload) -> Binding<String> {
        Binding(
            get: { dockerfileMappings[workload.name] ?? workload.dockerfile ?? "" },
            set: {
                dockerfileMappings[workload.name] = $0
                markReviewStale()
            }
        )
    }

    private func createBlankDraft() {
        let requested = NornCreateAppRequest(name: normalizedName, kind: kind, port: kind == .endpoint ? port : nil)
        mutationGate.present(requested, profileID: profileID, isAuthorized: canCreate)
        guard let context = issueMutationContext() else { return }
        isWorking = true
        errorMessage = nil
        Task {
            guard let request = mutationGate.confirmedIntent(profileID: profileID, isAuthorized: canCreate, isStillCurrent: { $0 == requested }) else {
                isWorking = false
                return
            }
            if await onCreate(request, context) { dismiss() }
            else { errorMessage = "The app could not be created. Review the server message and try again." }
            isWorking = false
        }
    }

    private func createReview() {
        guard let context = issueMutationContext() else { return }
        let mappings = dockerfileMappings.reduce(into: [String: String]()) { result, entry in
            let path = entry.value.trimmingCharacters(in: .whitespacesAndNewlines)
            if selectedWorkloads.contains(entry.key), !path.isEmpty { result[entry.key] = path }
        }
        let request = NornLaunchReviewRequest(
            intent: .init(
                name: normalizedName,
                source: trimmedRepository,
                environment: review?.scenario.plan.intent.environment ?? environment,
                revision: review?.scenario.plan.intent.revision,
                workloads: review?.scenario.discovery.workloads.filter { selectedWorkloads.contains($0.name) } ?? []
            ),
            ref: trimmedRef,
            mappings: mappings
        )
        isWorking = true
        errorMessage = nil
        statusRequestGeneration += 1
        Task {
            if let result = await onReview(request, context) { apply(result, status: .missing) }
            else { errorMessage = "The repository review could not be loaded. Review the server message and try again." }
            isWorking = false
        }
    }

    private func resumeReview() {
        let id = resumeID.trimmingCharacters(in: .whitespacesAndNewlines)
        Task { await resumeReview(id) }
    }

    private func resumeReview(_ id: String) async {
        guard !id.isEmpty, let context = issueMutationContext() else { return }
        isWorking = true
        errorMessage = nil
        statusRequestGeneration += 1
        if let result = await onResumeReview(id, context), !Task.isCancelled {
            apply(result)
            if await loadReviewStatus(for: result, context: context, reportFailure: true),
               reviewReceipt?.status == .rehearsed {
                await loadLatestRehearsal(for: result, context: context)
            } else if reviewStatus == nil, !statusCheckFailed {
                statusCheckFailed = true
                errorMessage = "The review was restored, but its status is unavailable. Check the connection before taking an action."
            }
        } else if !Task.isCancelled {
            errorMessage = "The saved review could not be loaded. Review the server message and try again."
        }
        if !Task.isCancelled {
            isWorking = false
        }
    }

    private func apply(_ result: NornLaunchReview, status: NornLaunchReviewStatusLookup? = nil) {
        review = result
        reviewStatus = status
        rehearsal = nil
        isReviewStale = false
        statusCheckFailed = false
        statusRequestGeneration += 1
        name = result.scenario.plan.intent.name
        repository = result.scenario.plan.intent.source
        ref = result.scenario.plan.intent.revision ?? ref
        dockerfileMappings = [:]
        selectedWorkloads = Set(result.scenario.plan.intent.workloads.map(\.name))
        if selectedWorkloads.isEmpty { selectedWorkloads = Set(result.scenario.discovery.workloads.map(\.name)) }
        for workload in result.scenario.discovery.workloads {
            if let dockerfile = workload.dockerfile { dockerfileMappings[workload.name] = dockerfile }
        }
    }

    private func markReviewStale() {
        isReviewStale = true
        reviewStatus = nil
        rehearsal = nil
        statusCheckFailed = false
        statusRequestGeneration += 1
    }

    private func canRequestApproval(_ review: NornLaunchReview) -> Bool {
        review.isLocal && review.isReady && !isReviewStale && !isWorking && !statusCheckFailed
            && (reviewStatus == .missing || reviewStatus == nil)
    }

    private func canSubmitDryRun(_ review: NornLaunchReview) -> Bool {
        review.isLocal && review.isReady && !isReviewStale && !isWorking && reviewReceipt?.status == .approved
    }

    private func refreshReviewStatus() {
        guard let review, let context = issueMutationContext() else { return }
        isWorking = true
        errorMessage = nil
        Task {
            if await loadReviewStatus(for: review, context: context, reportFailure: true) {
                if reviewReceipt?.status == .rehearsed {
                    await loadLatestRehearsal(for: review, context: context)
                }
            }
            isWorking = false
        }
    }

    private func pollPendingReview(_ expectedReview: NornLaunchReview) async {
        guard let context = issueMutationContext() else { return }
        var attempt = 0
        while !Task.isCancelled,
              review?.id == expectedReview.id,
              review?.digest == expectedReview.digest,
              reviewReceipt?.status == .pending,
              !isReviewStale {
            do {
                try await Task.sleep(for: .seconds(Self.pollingDelay(after: attempt)))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            let loaded = await loadReviewStatus(for: expectedReview, context: context, reportFailure: false)
            if loaded, reviewReceipt?.status != .pending { return }
            attempt += 1
        }
    }

    @discardableResult
    private func loadReviewStatus(
        for expectedReview: NornLaunchReview,
        context: NornMutationContext,
        reportFailure: Bool
    ) async -> Bool {
        statusRequestGeneration += 1
        let generation = statusRequestGeneration
        let status = await onReviewStatus(expectedReview.id, context)
        guard !Task.isCancelled,
              generation == statusRequestGeneration,
              review?.id == expectedReview.id,
              review?.digest == expectedReview.digest,
              !isReviewStale else { return false }
        guard let status, statusMatches(status, review: expectedReview) else {
            if reportFailure {
                statusCheckFailed = true
                errorMessage = "Could not confirm the status of this review. Check the connection and try again."
            }
            return false
        }
        reviewStatus = status
        rehearsal = nil
        statusCheckFailed = false
        return true
    }

    private func refreshRehearsal(_ review: NornLaunchReview) {
        guard let receipt = reviewReceipt,
              receipt.status == .rehearsed,
              let operationID = receipt.operationId,
              let revision = review.scenario.plan.intent.revision,
              let context = issueMutationContext() else { return }
        isWorking = true
        errorMessage = nil
        Task {
            await loadLatestRehearsal(for: review, context: context, operationID: operationID, revision: revision)
            isWorking = false
        }
    }

    private func loadLatestRehearsal(
        for review: NornLaunchReview,
        context: NornMutationContext,
        operationID: String? = nil,
        revision: String? = nil
    ) async {
        guard let receipt = reviewReceipt,
              receipt.status == .rehearsed,
              let expectedOperationID = operationID ?? receipt.operationId,
              let expectedRevision = revision ?? review.scenario.plan.intent.revision else { return }
        let lookup = await onReviewRehearsal(review.id, context)
        guard self.review?.id == review.id, reviewReceipt?.operationId == expectedOperationID, !isReviewStale else { return }
        if case .missing? = lookup {
            rehearsal = nil
            errorMessage = "No simulation result has been recorded yet. Run the local simulation, then refresh."
            return
        }
        if case .found(let result)? = lookup,
           result.reviewId == review.id,
           result.operationId == expectedOperationID,
           result.revision == expectedRevision,
           self.review?.id == review.id,
           self.review?.scenario.plan.intent.revision == expectedRevision,
           reviewReceipt?.status == .rehearsed,
           reviewReceipt?.operationId == expectedOperationID,
           !isReviewStale {
            rehearsal = result
        } else {
            errorMessage = "Could not verify the current simulation result. Check your connection and refresh the review status."
        }
    }

    private func performReviewAction(_ action: NornLaunchReviewAction) {
        guard Self.allowsReviewAction(action, isInboxReview: isInboxReview),
              !statusCheckFailed,
              let review,
              canPerform(action, on: review),
              let context = issueMutationContext() else { return }
        isWorking = true
        errorMessage = nil
        statusRequestGeneration += 1
        let idempotencyKey = "launch-\(action.rawValue)-\(review.id)"
        Task {
            if let receipt = await onReviewAction(review.id, review.digest, action, idempotencyKey, context),
               receipt.reviewId == review.id, receipt.digest == review.digest, self.review?.id == review.id, !isReviewStale {
                reviewStatus = .receipt(receipt)
                statusCheckFailed = false
                rehearsal = nil
            } else {
                // The server may have accepted the action before the reply was lost.
                if let status = await onReviewStatus(review.id, context),
                   statusMatches(status, review: review),
                   self.review?.id == review.id, !isReviewStale {
                    reviewStatus = status
                    statusCheckFailed = true
                    errorMessage = "The action outcome is uncertain. Review the confirmed status before taking another action."
                } else {
                    statusCheckFailed = true
                    errorMessage = "The action outcome is uncertain and status is unavailable. Check the connection before taking another action."
                }
            }
            isWorking = false
        }
    }

    private func receiptMessage(_ receipt: NornLaunchReviewReceipt) -> String {
        switch receipt.status {
        case .pending: "Awaiting a decision from an independent administrator in the web review."
        case .approved: "Approved for one local dry-run submission. No deployment is authorized."
        case .rejected: "The administrator rejected this digest. Change the source to address the decision."
        case .rehearsed: "The dry run finished. See its results below."
        case .cancelled: "The requester cancelled this review. No further action is authorized."
        }
    }

    private func canPerform(_ action: NornLaunchReviewAction, on review: NornLaunchReview) -> Bool {
        guard review.isLocal, review.isReady, !isReviewStale, !isWorking else { return false }
        switch action {
        case .request:
            return reviewStatus == .missing || reviewStatus == nil
        case .submit:
            return reviewReceipt?.status == .approved
        case .cancel:
            return reviewReceipt?.status == .pending || reviewReceipt?.status == .approved
        case .approve, .reject:
            return isInboxReview && didInspectPlan && reviewReceipt?.status == .pending
        }
    }

    static func allowsReviewAction(_ action: NornLaunchReviewAction, isInboxReview: Bool) -> Bool {
        if isInboxReview { return action == .approve || action == .reject }
        return action.isRequesterAction
    }

    static func pollingDelay(after attempt: Int) -> TimeInterval {
        min(pow(2, Double(max(1, attempt + 1))), 30)
    }

    private var stageProgress: Double {
        switch reviewReceipt?.status {
        case nil: 0.25
        case .pending: 0.5
        case .approved: 0.75
        case .rehearsed, .rejected, .cancelled: 1
        }
    }

    private var nextActionMessage: String {
        if isReviewStale { return "Review the changed workload plan before requesting another approval." }
        if statusCheckFailed { return "Refresh status manually before taking any action." }
        if isInboxReview, !didInspectPlan { return "Open Disabled plan and inspect the exact local simulation plan before deciding." }
        switch reviewReceipt?.status {
        case nil:
            return isInboxReview ? "Refresh status to confirm this inbox review is still pending." : "Request an independent administrator's approval for this digest."
        case .pending:
            return isInboxReview ? "Approve or reject this exact digest after inspecting its plan." : "Waiting for an independent administrator. You can refresh status at any time."
        case .approved:
            return isInboxReview ? "The requester can now submit one local simulation; no deployment is authorized." : "Submit the approved plan for one local simulation."
        case .rehearsed:
            return showsExecution ? "Check the active revision and health under Local execution." : "Review the recorded simulation results."
        case .rejected:
            return isInboxReview ? "The decision is complete. The requester must revise the plan." : "Change the source or plan before creating a new review."
        case .cancelled:
            return "This review is closed. Start or open another review if needed."
        }
    }

    private var stageLabel: String {
        switch reviewReceipt?.status {
        case nil: "Plan review"
        case .pending: "Independent decision"
        case .approved: "Local rehearsal ready"
        case .rehearsed: "Simulation evidence"
        case .rejected: "Decision complete"
        case .cancelled: "Review closed"
        }
    }

    private func statusMatches(_ status: NornLaunchReviewStatusLookup, review: NornLaunchReview) -> Bool {
        guard let receipt = status.receipt else { return true }
        return receipt.reviewId == review.id && receipt.digest == review.digest
    }

    private func invalidateAndDismiss() {
        mutationGate.invalidate()
        if !isWorking { dismiss() }
    }
}
