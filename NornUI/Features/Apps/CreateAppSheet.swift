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
    @State private var isWorking = false
    @State private var errorMessage: String?
    @State private var mutationGate = NornProfileBoundMutationGate<NornCreateAppRequest>()
    let issueMutationContext: () -> NornMutationContext?
    let onCreate: (NornCreateAppRequest, NornMutationContext) async -> Bool
    let onReview: (NornLaunchReviewRequest, NornMutationContext) async -> NornLaunchReview?
    let onResumeReview: (String, NornMutationContext) async -> NornLaunchReview?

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

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Create App").font(.title2.weight(.semibold))
                Text(source == .blank
                     ? "Norn creates a safe InfraSpec draft with deployment disabled."
                     : "Analyze a repository and review the proposed launch scenario before creating anything.")
                    .foregroundStyle(.secondary)
            }

            Picker("Creation source", selection: $source) {
                ForEach(CreationSource.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)

            if source == .blank { blankForm } else { repositoryForm }

            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red).accessibilityLabel("Error: \(errorMessage)")
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                if source == .blank {
                    Button("Create Draft") { createBlankDraft() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!isBlankValid || isWorking || !canCreate)
                        .help(canCreate ? "Create a disabled app draft" : "Requires authenticated api:write and the app-creation capability")
                } else {
                    Button(review == nil ? "Review Repository" : "Refresh Review") { createReview() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!isRepositoryValid || isWorking || !canCreate)
                        .help(canCreate ? "Ask this Norn server to analyze the repository" : "Requires authenticated api:write and the app-creation capability")
                }
            }
        }
        .padding(20)
        .frame(width: 600)
        .interactiveDismissDisabled(isWorking)
        .onChange(of: profileID) { _, _ in invalidateAndDismiss() }
        .onChange(of: canCreate) { _, _ in invalidateAndDismiss() }
        .onChange(of: source) { _, _ in errorMessage = nil }
    }

    private var blankForm: some View {
        Form {
            appNameField
            Picker("Template", selection: $kind) {
                Label("Endpoint", systemImage: "network").tag(NornAppTemplateKind.endpoint)
                Label("Worker", systemImage: "gearshape.2").tag(NornAppTemplateKind.worker)
            }
            .pickerStyle(.segmented)
            if kind == .endpoint { TextField("Container port", value: $port, format: .number) }
            LabeledContent("Deployment") { Label("Off", systemImage: "lock.shield").foregroundStyle(.secondary) }
        }
    }

    private var repositoryForm: some View {
        Form {
            appNameField.disabled(review != nil)
            TextField("Repository", text: $repository, prompt: Text("https://github.com/owner/repository.git"))
                .textContentType(.URL).disabled(review != nil)
            TextField("Branch or full SHA", text: $ref, prompt: Text("main")).disabled(review != nil)

            if let review {
                Button("Change source") {
                    self.review = nil
                    ref = "main"
                    dockerfileMappings = [:]
                    selectedWorkloads = []
                }.disabled(isWorking)
                reviewDetails(review)
            } else {
                LabeledContent("Resume review") {
                    HStack {
                        TextField("Review ID", text: $resumeID).textFieldStyle(.roundedBorder)
                        Button("Resume") { resumeReview() }
                            .disabled(resumeID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isWorking || !canCreate)
                    }
                }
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
            DisclosureGroup("Disabled plan") {
                Text(review.scenario.plan.specYaml).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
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
                            if let port = workload.port { Text(":\(port)").foregroundStyle(.secondary) }
                        }
                    }
                    if !review.candidates.isEmpty {
                        Menu("Choose Dockerfile") {
                            ForEach(review.candidates, id: \.self) { path in
                                Button(path) { dockerfileMappings[workload.name] = path }
                            }
                        }.disabled(!selectedWorkloads.contains(workload.name))
                    }
                    TextField("Dockerfile path", text: dockerfileBinding(workload))
                        .textFieldStyle(.roundedBorder)
                        .disabled(!selectedWorkloads.contains(workload.name))
                }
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
    }

    private func workloadSelectionBinding(_ name: String) -> Binding<Bool> {
        Binding(
            get: { selectedWorkloads.contains(name) },
            set: { selected in
                if selected { selectedWorkloads.insert(name) } else { selectedWorkloads.remove(name) }
            }
        )
    }

    private func dockerfileBinding(_ workload: NornLaunchScenario.Discovery.Workload) -> Binding<String> {
        Binding(
            get: { dockerfileMappings[workload.name] ?? workload.dockerfile ?? "" },
            set: { dockerfileMappings[workload.name] = $0 }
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
        Task {
            if let result = await onReview(request, context) { apply(result) }
            else { errorMessage = "The repository review could not be loaded. Review the server message and try again." }
            isWorking = false
        }
    }

    private func resumeReview() {
        guard let context = issueMutationContext() else { return }
        let id = resumeID.trimmingCharacters(in: .whitespacesAndNewlines)
        isWorking = true
        errorMessage = nil
        Task {
            if let result = await onResumeReview(id, context) { apply(result) }
            else { errorMessage = "The saved review could not be loaded. Review the server message and try again." }
            isWorking = false
        }
    }

    private func apply(_ result: NornLaunchReview) {
        review = result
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

    private func invalidateAndDismiss() {
        mutationGate.invalidate()
        if !isWorking { dismiss() }
    }
}
