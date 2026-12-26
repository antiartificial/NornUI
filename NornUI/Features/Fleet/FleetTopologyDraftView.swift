import SwiftUI
import UniformTypeIdentifiers

struct LifecycleDraftChangeHandoff {
    let operationID, targetID, sourceCommit, authority: String
    let context: NornMutationContext

    func permits(target: String, action: String, source: String, authority: String, context: NornMutationContext?) -> Bool {
        self.authority == authority && self.context == context && target == targetID && action == "change" &&
            source != sourceCommit && source.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil
    }
}

private struct TopologyDraftDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText] }
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct FleetTopologyDraftView: View {
    let profileID: UUID
    let authority: String
    let operation: NornFleetLifecycleRecord
    let disabled: Bool
    let load: (NornFleetLifecycleRecord, String) async throws -> NornFleetTopologyDraft
    var diagnosticAvailable: Bool = false
    var loadDiagnostic: (NornFleetLifecycleRecord, String) async throws -> NornFleetTopologyDiagnostic = { _, _ in throw NornClientError.invalidResponse }
    @State private var diagnostic: NornFleetTopologyDiagnostic?
    @State private var diagnosticUnavailable = false
    @Binding var draftID: String
    var issueContext: () -> NornMutationContext? = { nil }
    var canPrepareChange = false
    var prepareChange: (NornFleetTopologyDraft, NornMutationContext) -> Void = { _, _ in }
    var revisionAvailable = false
    var loadRevision: (NornFleetLifecycleRecord, NornFleetTopologyDraft, String) async throws -> NornFleetDraftRevision = { _, _, _ in throw NornClientError.invalidResponse }
    var revisionRequestAvailable = false
    var canRequestRevision = false
    var readActor: (String, NornMutationContext) async throws -> NornFleetLifecycleRequestActor = { _, _ in throw NornClientError.invalidResponse }
    var readOperation: (String) async throws -> NornFleetLifecycleRecord = { _ in throw NornClientError.invalidResponse }
    var readRevisionRequest: (NornFleetLifecycleRecord, NornFleetTopologyDraft, String) async throws -> NornFleetDraftRevisionRequest = { _, _, _ in throw NornClientError.invalidResponse }
    var submitRevisionRequest: (NornFleetLifecycleRecord, NornFleetTopologyDraft, String, String, String, String, NornMutationContext) async throws -> NornFleetDraftRevisionRequest = { _, _, _, _, _, _, _ in throw NornClientError.invalidResponse }
    @State private var report: NornFleetTopologyDraft?
    @State private var reportContext: NornMutationContext?
    @State private var loading = false
    @State private var unavailable = false
    @State private var generation = 0
    @State private var exporting = false
    @State private var exportFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Topology change draft").font(.headline)
            Text("Open a report using a draft ID. Review and merge the proposed document, then create a new change request using the reviewed commit. This operation remains bound to its original commit. Norn does not automatically verify that the new commit contains this draft. Recording a draft request is a separate step below when available.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                TextField("Draft UUID", text: $draftID)
                    .accessibilityIdentifier("topology.draft.id")
                    .disabled(loading || disabled)
                    .onChange(of: draftID) { _, _ in generation += 1; loading = false; report = nil; reportContext = nil; unavailable = false; diagnostic = nil; diagnosticUnavailable = false }
                Button(loading ? "Opening…" : "Open draft") { Task { await open() } }
                    .disabled(loading || disabled || draftID.isEmpty)
            }
            if diagnosticAvailable {
                Button("Inspect historical diagnostic") { Task { await inspectDiagnostic() } }
                    .disabled(loading || disabled || draftID.isEmpty)
                if diagnosticUnavailable { Text("Historical diagnostic unavailable or not recorded. Draft availability remains unconfirmed.").foregroundStyle(.orange) }
                if let diagnostic {
                    Text("Historical diagnostic: \(diagnostic.code) · \(diagnostic.recordedAt) · \(diagnostic.reportedBy)")
                    Text("This may be superseded by a draft report. Open the exact draft before considering a retry. This does not confirm verifier status or authorize a plan, apply, or fence release.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if unavailable { Text("Draft could not be confirmed. Check the draft ID and authority, then try again.").foregroundStyle(.orange) }
            if let report {
                Text("Historical verifier report: \(report.recordedAt) · \(report.reportedBy)")
                Text("Pool: \(report.change.pool)")
                ForEach(report.changes, id: \.field) { item in
                    Text("\(item.field): \(item.before.description) → \(item.after.description)")
                }
                Text("Source digest: \(report.sourceDigest)\nDraft digest: \(report.resultDigest)").font(.caption.monospaced()).textSelection(.enabled)
                Button("Save proposed document…") { exportFailed = false; exporting = true }.disabled(disabled)
                if canPrepareChange, let context = reportContext, context == issueContext() {
                    Button("Prepare new change request") {
                        guard context == issueContext(), !disabled else { return }
                        prepareChange(report, context)
                    }.disabled(disabled || loading)
                }
                if exportFailed { Text("The proposed document could not be saved.").foregroundStyle(.orange) }
                Text("This report does not verify current protected main, approve a plan, authorize an apply, or release a fence.")
                    .font(.caption).foregroundStyle(.secondary)
                if revisionAvailable || revisionRequestAvailable {
                    FleetDraftRevisionView(profileID: profileID, authority: authority, operation: operation, draft: report, disabled: disabled || loading, issueContext: issueContext, reportAvailable: revisionAvailable, load: loadRevision, requestAvailable: revisionRequestAvailable, canRequest: canRequestRevision, readActor: readActor, readOperation: readOperation, readRequest: readRevisionRequest, submitRequest: submitRevisionRequest)
                        .id(report.draftId + report.resultDigest)
                }
            }
        }
        .fileExporter(isPresented: $exporting, document: report.map { TopologyDraftDocument(data: $0.document) }, contentType: .plainText, defaultFilename: "norn-staging-topology-draft.yaml") { result in
            if case .failure = result { exportFailed = true }
        }
        .onDisappear { generation += 1; loading = false; report = nil; reportContext = nil; diagnostic = nil; exporting = false }
    }

    @MainActor private func inspectDiagnostic() async {
        let id = draftID.trimmingCharacters(in: .whitespacesAndNewlines)
        diagnostic = nil; diagnosticUnavailable = false
        guard NornFleetTopologyDraft.validID(id) else { diagnosticUnavailable = true; return }
        generation += 1
        let issued = generation
        loading = true
        do {
            let value = try await loadDiagnostic(operation, id)
            guard issued == generation else { return }
            guard value.matches(operation: operation, draft: id) else { diagnosticUnavailable = true; loading = false; return }
            diagnostic = value
        } catch {
            if issued == generation { diagnosticUnavailable = true }
        }
        if issued == generation { loading = false }
    }

    @MainActor private func open() async {
        let id = draftID.trimmingCharacters(in: .whitespacesAndNewlines)
        report = nil; reportContext = nil; unavailable = false
        guard NornFleetTopologyDraft.validID(id) else { unavailable = true; return }
        generation += 1
        let issued = generation
        let context = issueContext()
        loading = true
        do {
            let value = try await load(operation, id)
            guard issued == generation else { return }
            guard value.matches(operation: operation, draft: id) else { unavailable = true; loading = false; return }
            report = value
            if context == issueContext() { reportContext = context }
        } catch {
            if issued == generation { unavailable = true }
        }
        if issued == generation { loading = false }
    }
}

struct FleetDraftRevisionView: View {
    let profileID: UUID
    let authority: String
    let operation: NornFleetLifecycleRecord
    let draft: NornFleetTopologyDraft
    let disabled: Bool
    let issueContext: () -> NornMutationContext?
    let reportAvailable: Bool
    let load: (NornFleetLifecycleRecord, NornFleetTopologyDraft, String) async throws -> NornFleetDraftRevision
    let requestAvailable: Bool
    let canRequest: Bool
    let readActor: (String, NornMutationContext) async throws -> NornFleetLifecycleRequestActor
    let readOperation: (String) async throws -> NornFleetLifecycleRecord
    let readRequest: (NornFleetLifecycleRecord, NornFleetTopologyDraft, String) async throws -> NornFleetDraftRevisionRequest
    let submitRequest: (NornFleetLifecycleRecord, NornFleetTopologyDraft, String, String, String, String, NornMutationContext) async throws -> NornFleetDraftRevisionRequest
    @State private var successorID = ""
    @State private var report: NornFleetDraftRevision?
    @State private var reportContext: NornMutationContext?
    @State private var loading = false
    @State private var unavailable = false
    @State private var generation = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Draft revision evidence").font(.subheadline.weight(.semibold))
            Text("Open a report for a specific successor change. The verifier reports that the commit contained the exact draft when checked. This historical claim does not establish current protected main or GitHub review.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                TextField("Successor operation UUID", text: $successorID)
                    .disabled(disabled || loading)
                    .onChange(of: successorID) { _, _ in generation += 1; loading = false; report = nil; reportContext = nil; unavailable = false }
                if reportAvailable {
                    Button(loading ? "Opening…" : "Open revision report") { Task { await open() } }
                        .disabled(disabled || loading || successorID.isEmpty)
                }
            }
            if requestAvailable {
                FleetDraftRevisionRequestView(profileID: profileID, authority: authority, operation: operation, draft: draft, successorID: $successorID, disabled: disabled || loading, canRequest: canRequest, issueContext: issueContext, readActor: readActor, readOperation: readOperation, read: readRequest, submit: submitRequest)
            }
            if unavailable { Text("Revision report could not be confirmed. Check the successor ID and authority, then try again.").foregroundStyle(.orange) }
            if let report, let context = reportContext, context == issueContext() {
                Text("Verifier report recorded \(report.recordedAt) by \(report.reportedBy).")
                Text("Successor commit: \(report.sourceCommit)\nDraft document digest: \(report.documentDigest)").font(.caption.monospaced()).textSelection(.enabled)
                Text("This historical report does not approve a plan, authorize an apply, or release a fence.").font(.caption).foregroundStyle(.secondary)
            }
        }.onDisappear { generation += 1; loading = false; report = nil; reportContext = nil }
    }

    @MainActor private func open() async {
        let id = successorID.trimmingCharacters(in: .whitespacesAndNewlines)
        report = nil; reportContext = nil; unavailable = false
        guard NornFleetTopologyDraft.validID(id), id != operation.id, let context = issueContext() else { unavailable = true; return }
        generation += 1
        let issued = generation
        loading = true
        do {
            let value = try await load(operation, draft, id)
            guard issued == generation else { return }
            guard context == issueContext() else { loading = false; return }
            report = value; reportContext = context
        } catch { if issued == generation && context == issueContext() { unavailable = true } }
        if issued == generation { loading = false }
    }
}

struct PendingDraftRevisionRequest: Codable, Equatable {
    let authority, operationID, draftID, successorID, targetID, sourceCommit, documentDigest, actor: String
    var valid: Bool {
        guard let url = URLComponents(string: authority), ["http", "https"].contains(url.scheme ?? ""), url.host?.isEmpty == false,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return false }
        return NornFleetTopologyDraft.validID(operationID) && NornFleetTopologyDraft.validID(draftID) && NornFleetTopologyDraft.validID(successorID) && operationID != successorID &&
            targetID == NornFleetTopologyDraft.stagingTarget && sourceCommit.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil &&
            documentDigest.range(of: "^sha256:[0-9a-f]{64}$", options: .regularExpression) != nil && NornFleetLifecycleRequestActor.isValidBinding(actor)
    }
    static func decode(_ raw: String) -> Self? {
        guard raw.utf8.count <= 4096, let data = raw.data(using: .utf8), NornFleetDraftRevisionRequest.exactPendingShape(data), let value = try? JSONDecoder().decode(Self.self, from: data), value.valid else { return nil }
        return value
    }
    func matches(authority: String, operation: NornFleetLifecycleRecord, draft: NornFleetTopologyDraft) -> Bool {
        valid && self.authority == authority && operationID == operation.id && draftID == draft.draftId && targetID == draft.targetId &&
        documentDigest == draft.resultDigest && sourceCommit != draft.sourceCommit && draft.matches(operation: operation, draft: draftID)
    }
}

struct FleetDraftRevisionRequestView: View {
    @AppStorage private var retained: String
    let profileID: UUID
    let authority: String
    let operation: NornFleetLifecycleRecord
    let draft: NornFleetTopologyDraft
    @Binding var successorID: String
    let disabled, canRequest: Bool
    let issueContext: () -> NornMutationContext?
    let readActor: (String, NornMutationContext) async throws -> NornFleetLifecycleRequestActor
    let readOperation: (String) async throws -> NornFleetLifecycleRecord
    let read: (NornFleetLifecycleRecord, NornFleetTopologyDraft, String) async throws -> NornFleetDraftRevisionRequest
    let submit: (NornFleetLifecycleRecord, NornFleetTopologyDraft, String, String, String, String, NornMutationContext) async throws -> NornFleetDraftRevisionRequest
    @State private var busy = false
    @State private var inspectedContext: NornMutationContext?
    @State private var status = ""
    @State private var generation = 0
    @State private var clearConfirmation = false

    init(profileID: UUID, authority: String, operation: NornFleetLifecycleRecord, draft: NornFleetTopologyDraft, successorID: Binding<String>, disabled: Bool, canRequest: Bool, issueContext: @escaping () -> NornMutationContext?, readActor: @escaping (String, NornMutationContext) async throws -> NornFleetLifecycleRequestActor, readOperation: @escaping (String) async throws -> NornFleetLifecycleRecord, read: @escaping (NornFleetLifecycleRecord, NornFleetTopologyDraft, String) async throws -> NornFleetDraftRevisionRequest, submit: @escaping (NornFleetLifecycleRecord, NornFleetTopologyDraft, String, String, String, String, NornMutationContext) async throws -> NornFleetDraftRevisionRequest) {
        self.profileID = profileID; self.authority = authority; self.operation = operation; self.draft = draft; self._successorID = successorID
        self.disabled = disabled; self.canRequest = canRequest; self.issueContext = issueContext; self.readActor = readActor
        self.readOperation = readOperation; self.read = read; self.submit = submit
        _retained = AppStorage(wrappedValue: "", "fleet.draft-revision.pending.\(profileID.uuidString)")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("A verification request does not establish verifier processing or authorize a plan or apply.").font(.caption)
            if let pending = PendingDraftRevisionRequest.decode(retained) {
                Text("Retained request: \(pending.operationID) · \(pending.draftID) · \(pending.successorID)").font(.caption.monospaced()).textSelection(.enabled)
                Text("The request may already be recorded. Inspect it before retrying or clearing it.").font(.caption)
                if pending.matches(authority: authority, operation: operation, draft: draft) {
                    HStack {
                        Button("Use retained successor") { successorID = pending.successorID }.disabled(disabled || busy)
                        Button("Inspect verification request") { Task { await inspect(pending) } }.disabled(disabled || busy)
                        Button("Retry same verification request") { Task { await send(pending, requiresInspection: true) } }.disabled(disabled || busy || !canRequest || inspectedContext != issueContext() || inspectedContext == nil)
                    }
                } else { Text("This retained request belongs to another draft or authority. Reopen it there before clearing.").foregroundStyle(.orange) }
                Button("Clear retained verification request…", role: .destructive) { clearConfirmation = true }.disabled(busy)
                    .confirmationDialog("Clear the local request? Inspect its original authority first; it may already be recorded.", isPresented: $clearConfirmation) {
                        Button("Clear local request", role: .destructive) { retained = ""; inspectedContext = nil; status = "" }
                    }
            } else if !retained.isEmpty {
                Text("The retained request cannot be read. Inspect the original authority before clearing local application data.").foregroundStyle(.orange)
            } else if canRequest {
                Button(busy ? "Recording…" : "Request revision verification") { Task { await prepare() } }.disabled(disabled || busy || successorID.isEmpty)
            }
            if retained.isEmpty {
                Button("Inspect verification request") { Task { await inspectSelected() } }.disabled(disabled || busy || successorID.isEmpty)
            }
            if !status.isEmpty { Text(status).font(.caption).foregroundStyle(.secondary) }
        }.onDisappear { generation += 1; busy = false; inspectedContext = nil }
    }
    @MainActor private func inspectSelected() async {
        let id = successorID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard retained.isEmpty, !busy, NornFleetTopologyDraft.validID(id), id != operation.id, let context = issueContext(), context.profileID == profileID else { return }
        busy = true; generation += 1; let issued = generation
        do {
            _ = try await read(operation, draft, id)
            if issued == generation && issueContext() == context && successorID.trimmingCharacters(in: .whitespacesAndNewlines) == id {
                status = "Verification request is recorded. Verifier processing and report availability remain unconfirmed."
            }
        } catch { if issued == generation && issueContext() == context { status = "The verification request could not be confirmed. Check the successor ID and authority." } }
        if issued == generation { busy = false }
    }
    @MainActor private func prepare() async {
        let id = successorID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard retained.isEmpty, canRequest, !busy, NornFleetTopologyDraft.validID(id), id != operation.id, let context = issueContext(), context.profileID == profileID else { return }
        busy = true; generation += 1; let issued = generation
        do {
            let successor = try await readOperation(id)
            guard issued == generation, issueContext() == context, successorID.trimmingCharacters(in: .whitespacesAndNewlines) == id,
                  successor.id == id, successor.targetId == draft.targetId, successor.action == "change", successor.phase == "requested", successor.revision == 1,
                  successor.sourceCommit != draft.sourceCommit, successor.sourceCommit.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil else { busy = false; return }
            let actor = try await readActor(authority, context)
            guard issued == generation, issueContext() == context, retained.isEmpty, successorID.trimmingCharacters(in: .whitespacesAndNewlines) == id else { busy = false; return }
            let value = PendingDraftRevisionRequest(authority: authority, operationID: operation.id, draftID: draft.draftId, successorID: id,
                targetID: draft.targetId, sourceCommit: successor.sourceCommit, documentDigest: draft.resultDigest, actor: actor.actorSha256)
            guard value.matches(authority: authority, operation: operation, draft: draft), let encoded = String(data: try JSONEncoder().encode(value), encoding: .utf8) else { throw NornClientError.invalidResponse }
            retained = encoded
            UserDefaults.standard.synchronize()
            guard UserDefaults.standard.string(forKey: "fleet.draft-revision.pending.\(profileID.uuidString)") == encoded, PendingDraftRevisionRequest.decode(retained) == value else { throw NornClientError.invalidResponse }
            busy = false; await send(value)
        } catch { if issued == generation { status = "Successor, operator identity or request retention could not be confirmed. No new request was sent."; busy = false } }
    }
    @MainActor private func inspect(_ value: PendingDraftRevisionRequest) async {
        guard value.matches(authority: authority, operation: operation, draft: draft), let context = issueContext(), context.profileID == profileID else { return }
        busy = true; inspectedContext = nil; generation += 1; let issued = generation
        do {
            let result = try await read(operation, draft, value.successorID)
            guard issued == generation, issueContext() == context, PendingDraftRevisionRequest.decode(retained) == value else { busy = false; return }
            guard result.sourceCommit == value.sourceCommit, result.documentDigest == value.documentDigest else { status = "The request differs; inspect the authority before retrying."; busy = false; return }
            status = "Verification request is recorded. Verifier processing and report availability remain unconfirmed."; inspectedContext = context
        } catch {
            if issued == generation && issueContext() == context && PendingDraftRevisionRequest.decode(retained) == value {
                if error as? NornClientError == .draftRevisionRequestNotFound { status = "The authority did not find this exact request at inspection. You may retry with the same identity."; inspectedContext = context }
                else { status = "Request inspection is unconfirmed. Inspect the same request before retrying." }
            }
        }
        if issued == generation { busy = false }
    }
    @MainActor private func send(_ value: PendingDraftRevisionRequest, requiresInspection: Bool = false) async {
        guard canRequest, !busy, value.matches(authority: authority, operation: operation, draft: draft), PendingDraftRevisionRequest.decode(retained) == value,
              let context = issueContext(), context.profileID == profileID, (!requiresInspection || inspectedContext == context) else { return }
        busy = true; inspectedContext = nil; generation += 1; let issued = generation
        var sent = false
        do {
            let actor = try await readActor(authority, context)
            guard issued == generation, issueContext() == context, PendingDraftRevisionRequest.decode(retained) == value, actor.actorSha256 == value.actor else { status = "The original operator identity cannot be confirmed. No new request was sent."; busy = false; return }
            sent = true
            let result = try await submit(operation, draft, value.successorID, value.sourceCommit, value.actor, authority, context)
            guard issued == generation, issueContext() == context, PendingDraftRevisionRequest.decode(retained) == value,
                  result.sourceCommit == value.sourceCommit, result.documentDigest == value.documentDigest else { busy = false; return }
            status = "Verification request is recorded. Verifier processing and report availability remain unconfirmed."
        } catch { if issued == generation && issueContext() == context { status = sent ? "The request may have been recorded. Inspect this exact request before retrying." : "Operator identity could not be confirmed. No new request was sent." } }
        if issued == generation { busy = false }
    }
}

struct PendingTopologyRequest: Codable, Equatable {
    let authority, operationID, draftID, targetID, sourceCommit, actor: String
    let change: NornFleetTopologyRequestChange
    var valid: Bool {
        guard let url = URLComponents(string: authority), ["http", "https"].contains(url.scheme ?? ""),
              url.host?.isEmpty == false, url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return false }
        return NornFleetTopologyDraft.validID(operationID) && NornFleetTopologyDraft.validID(draftID) &&
            targetID == NornFleetTopologyDraft.stagingTarget && sourceCommit.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil &&
            NornFleetLifecycleRequestActor.isValidBinding(actor) && change.isValid
    }
    static func confirmStored(_ raw: String, key: String, defaults: UserDefaults) -> Bool {
        defaults.synchronize() && defaults.string(forKey: key) == raw && decode(raw) != nil
    }
    static func decode(_ raw: String) -> Self? {
        guard raw.utf8.count <= 4096, let data = raw.data(using: .utf8), let value = try? JSONDecoder().decode(Self.self, from: data), value.valid else { return nil }
        return value
    }
    func matches(authority: String, operation: NornFleetLifecycleRecord) -> Bool {
        valid && self.authority == authority && operationID == operation.id && targetID == operation.targetId && sourceCommit == operation.sourceCommit && operation.action == "change"
    }
}

struct FleetTopologyRequestView: View {
    @AppStorage private var retained: String
    let profileID: UUID
    let authority: String
    let operation: NornFleetLifecycleRecord
    let disabled: Bool
    let canRequest: Bool
    let issueContext: () -> NornMutationContext?
    let readActor: (String, NornMutationContext) async throws -> NornFleetLifecycleRequestActor
    let read: (NornFleetLifecycleRecord, String) async throws -> NornFleetTopologyRequest
    let submit: (NornFleetLifecycleRecord, String, NornFleetTopologyRequestChange, String, String, NornMutationContext) async throws -> NornFleetTopologyRequest
    let selectDraft: (String) -> Void
    @State private var pool = ""
    @State private var size = ""
    @State private var minimum = ""
    @State private var desired = ""
    @State private var maximum = ""
    @State private var busy = false
    @State private var inspected = false
    @State private var inspectedContext: NornMutationContext?
    @State private var status = ""
    @State private var clearConfirmation = false
    @State private var generation = 0

    init(profileID: UUID, authority: String, operation: NornFleetLifecycleRecord, disabled: Bool, canRequest: Bool, issueContext: @escaping () -> NornMutationContext?, readActor: @escaping (String, NornMutationContext) async throws -> NornFleetLifecycleRequestActor, read: @escaping (NornFleetLifecycleRecord, String) async throws -> NornFleetTopologyRequest, submit: @escaping (NornFleetLifecycleRecord, String, NornFleetTopologyRequestChange, String, String, NornMutationContext) async throws -> NornFleetTopologyRequest, selectDraft: @escaping (String) -> Void) {
        self.profileID = profileID; self.authority = authority; self.operation = operation; self.disabled = disabled; self.canRequest = canRequest
        self.issueContext = issueContext; self.readActor = readActor; self.read = read; self.submit = submit; self.selectDraft = selectDraft
        _retained = AppStorage(wrappedValue: "", "fleet.topology.pending.\(profileID.uuidString)")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Topology draft request").font(.headline)
            Text("Record a pool change for a verifier. This does not create a draft or authorize a plan, apply, or fence release.").font(.caption)
            if let pending = PendingTopologyRequest.decode(retained) {
                Text("Retained draft: \(pending.draftID)").textSelection(.enabled).accessibilityIdentifier("topology.request.retained")
                Text("Authority: \(pending.authority)\nOperation: \(pending.operationID)\nTarget: \(pending.targetID)\nSource commit: \(pending.sourceCommit)").font(.caption.monospaced()).textSelection(.enabled)
                Text(pending.change.displayedFields.joined(separator: " · ")).textSelection(.enabled)
                Text("The request may already be recorded. Inspect it before retrying or clearing it.").font(.caption)
                if pending.matches(authority: authority, operation: operation) {
                    HStack {
                        Button("Inspect request") { Task { await inspect(pending) } }.accessibilityIdentifier("topology.request.inspect").disabled(disabled || busy)
                        Button("Use draft ID above") { selectDraft(pending.draftID) }.disabled(disabled || busy)
                        Button("Retry same request") { Task { await send(pending, requiresInspection: true) } }.accessibilityIdentifier("topology.request.retry").disabled(disabled || busy || !canRequest || !inspected || inspectedContext != issueContext())
                    }
                    Text("Inspect the exact request before retrying. The retained identity remains available until cleared.").font(.caption)
                } else { Text("This retained request belongs to another operation or authority. Reopen it there before clearing.").foregroundStyle(.orange) }
                Button("Clear retained request…", role: .destructive) { clearConfirmation = true }.disabled(busy)
                    .confirmationDialog("Clear the local request? Inspect its original authority first; it may already be recorded.", isPresented: $clearConfirmation) {
                        Button("Clear local request", role: .destructive) { retained = ""; inspected = false; inspectedContext = nil; status = "" }
                    }
            } else if !retained.isEmpty {
                Text("The retained request cannot be read. Inspect the original authority before clearing local application data.").foregroundStyle(.orange)
            } else if canRequest {
                TextField("Pool", text: $pool).accessibilityIdentifier("topology.request.pool").disabled(busy || disabled)
                TextField("Size (optional)", text: $size).disabled(busy || disabled)
                HStack {
                    TextField("Minimum", text: $minimum)
                    TextField("Desired", text: $desired).accessibilityIdentifier("topology.request.desired")
                    TextField("Maximum", text: $maximum)
                }.disabled(busy || disabled)
                Button(busy ? "Recording…" : "Record draft request") { Task { await prepare() } }.accessibilityIdentifier("topology.request.record").disabled(busy || disabled)
            } else {
                Text("A new request is unavailable for this operation or current access. Reopen the operation to check its phase and permissions.").font(.caption).foregroundStyle(.secondary)
            }
            if !status.isEmpty { Text(status).foregroundStyle(.secondary).accessibilityIdentifier("topology.request.status") }
        }.onDisappear { generation += 1; busy = false; inspected = false; inspectedContext = nil }
    }
    private func number(_ raw: String) -> Int? {
        guard !raw.isEmpty, raw.range(of: "^(0|[1-9][0-9]*)$", options: .regularExpression) != nil else { return nil }
        return Int(raw)
    }
    @MainActor private func prepare() async {
        guard retained.isEmpty, canRequest, !busy, let context = issueContext(), context.profileID == profileID else { return }
        let pool = pool.trimmingCharacters(in: .whitespacesAndNewlines), size = size.trimmingCharacters(in: .whitespacesAndNewlines)
        let min = minimum.trimmingCharacters(in: .whitespacesAndNewlines), desired = desired.trimmingCharacters(in: .whitespacesAndNewlines), max = maximum.trimmingCharacters(in: .whitespacesAndNewlines)
        let change = NornFleetTopologyRequestChange(pool: pool, size: size.isEmpty ? nil : size, min: number(min), desired: number(desired), max: number(max))
        guard (min.isEmpty || change.min != nil), (desired.isEmpty || change.desired != nil), (max.isEmpty || change.max != nil), change.isValid else { status = "Enter a valid pool and at least one valid change."; return }
        busy = true; generation += 1; let issued = generation
        do {
            let actor = try await readActor(authority, context)
            guard issued == generation, !Task.isCancelled, issueContext() == context, retained.isEmpty else { busy = false; return }
            let value = PendingTopologyRequest(authority: authority, operationID: operation.id, draftID: UUID().uuidString.lowercased(), targetID: operation.targetId, sourceCommit: operation.sourceCommit, actor: actor.actorSha256, change: change)
            guard value.matches(authority: authority, operation: operation), let encoded = String(data: try JSONEncoder().encode(value), encoding: .utf8) else { throw NornClientError.invalidResponse }
            retained = encoded
            guard PendingTopologyRequest.confirmStored(encoded, key: "fleet.topology.pending.\(profileID.uuidString)", defaults: .standard),
                  PendingTopologyRequest.decode(retained) == value else { throw NornClientError.invalidResponse }
            selectDraft(value.draftID)
            busy = false
            await send(value)
        } catch { if issued == generation { status = "Operator binding or request retention could not be confirmed. No new request was sent."; busy = false } }
    }
    @MainActor private func inspect(_ value: PendingTopologyRequest) async {
        guard value.matches(authority: authority, operation: operation), let context = issueContext(), context.profileID == profileID else { return }
        busy = true; inspected = false; inspectedContext = nil; generation += 1; let issued = generation
        do {
            let result = try await read(operation, value.draftID)
            guard issued == generation, issueContext() == context, PendingTopologyRequest.decode(retained) == value else { busy = false; return }
            guard result.matches(operation: operation, draft: value.draftID, expected: value.change) else { status = "The recorded request differs. Do not retry this identity; inspect the authority."; busy = false; return }
            status = "Request is recorded. Verifier processing and draft availability remain unconfirmed."
            inspected = true; inspectedContext = context
        } catch {
            if issued == generation && issueContext() == context && PendingTopologyRequest.decode(retained) == value {
                if error as? NornClientError == .topologyRequestNotFound {
                    status = "The authority did not find this request at the time of inspection. You may retry this same identity."
                    inspected = true; inspectedContext = context
                } else {
                    status = "Request inspection is unconfirmed. Try inspecting the same ID again before retrying."
                    inspected = false
                }
            }
        }
        if issued == generation { busy = false }
    }
    @MainActor private func send(_ value: PendingTopologyRequest, requiresInspection: Bool = false) async {
        guard canRequest, !busy, value.matches(authority: authority, operation: operation), PendingTopologyRequest.decode(retained) == value, let context = issueContext(), context.profileID == profileID, (!requiresInspection || (inspected && inspectedContext == context)) else { return }
        busy = true; inspected = false; inspectedContext = nil; status = "Recording request; outcome is unconfirmed."; generation += 1; let issued = generation
        do {
            let result = try await submit(operation, value.draftID, value.change, value.actor, authority, context)
            guard issued == generation, issueContext() == context, PendingTopologyRequest.decode(retained) == value, result.matches(operation: operation, draft: value.draftID, expected: value.change) else { busy = false; return }
            status = "Request is recorded. Verifier processing and draft availability remain unconfirmed."
        } catch { if issued == generation && issueContext() == context { status = "Request may have been recorded. Inspect this same ID before retrying." } }
        if issued == generation { busy = false }
    }
}


struct FleetTopologyWorkspace: View {
    let profileID: UUID
    let authority: String
    let operation: NornFleetLifecycleRecord
    let disabled: Bool
    let canReadDiagnostic: Bool
    let canReadRequest: Bool
    let canRequest: Bool
    let issueContext: () -> NornMutationContext?
    let readActor: (String, NornMutationContext) async throws -> NornFleetLifecycleRequestActor
    let readDraft: (NornFleetLifecycleRecord, String) async throws -> NornFleetTopologyDraft
    let readDiagnostic: (NornFleetLifecycleRecord, String) async throws -> NornFleetTopologyDiagnostic
    let readRequest: (NornFleetLifecycleRecord, String) async throws -> NornFleetTopologyRequest
    let requestDraft: (NornFleetLifecycleRecord, String, NornFleetTopologyRequestChange, String, String, NornMutationContext) async throws -> NornFleetTopologyRequest
    let canReadDirectory: Bool
    let readDirectory: (NornFleetLifecycleRecord, String) async throws -> NornFleetTopologyDirectory
    var canPrepareChange = false
    var prepareChange: (NornFleetTopologyDraft, NornMutationContext) -> Void = { _, _ in }
    var revisionAvailable = false
    var loadRevision: (NornFleetLifecycleRecord, NornFleetTopologyDraft, String) async throws -> NornFleetDraftRevision = { _, _, _ in throw NornClientError.invalidResponse }
    var revisionRequestAvailable = false
    var canRequestRevision = false
    var readOperation: (String) async throws -> NornFleetLifecycleRecord = { _ in throw NornClientError.invalidResponse }
    var readRevisionRequest: (NornFleetLifecycleRecord, NornFleetTopologyDraft, String) async throws -> NornFleetDraftRevisionRequest = { _, _, _ in throw NornClientError.invalidResponse }
    var submitRevisionRequest: (NornFleetLifecycleRecord, NornFleetTopologyDraft, String, String, String, String, NornMutationContext) async throws -> NornFleetDraftRevisionRequest = { _, _, _, _, _, _, _ in throw NornClientError.invalidResponse }
    @State private var selectedDraftID = ""
    @State private var directory: NornFleetTopologyDirectory?
    @State private var directoryBusy = false
    @State private var directoryError = false
    @State private var directoryGeneration = 0
    @State private var directoryContext: NornMutationContext?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            FleetTopologyDraftView(profileID: profileID, authority: authority, operation: operation, disabled: disabled, load: readDraft, diagnosticAvailable: canReadDiagnostic, loadDiagnostic: readDiagnostic, draftID: $selectedDraftID, issueContext: issueContext, canPrepareChange: canPrepareChange, prepareChange: prepareChange, revisionAvailable: revisionAvailable, loadRevision: loadRevision, revisionRequestAvailable: revisionRequestAvailable, canRequestRevision: canRequestRevision, readActor: readActor, readOperation: readOperation, readRevisionRequest: readRevisionRequest, submitRevisionRequest: submitRevisionRequest)
            if canReadDirectory {
                Text("Historical draft requests do not establish verifier processing or draft availability. Pages are not a snapshot; refresh from the beginning for concurrent additions.").font(.caption)
                HStack {
                    Button("Refresh request directory") { Task { await loadDirectory("") } }.disabled(disabled || directoryBusy)
                    if let directory, directoryContext == issueContext(), !directory.nextCursor.isEmpty {
                        Button("Next requests") { Task { await loadDirectory(directory.nextCursor) } }.disabled(disabled || directoryBusy)
                    }
                }
                if directoryError && directoryContext == issueContext() { Text("The request directory could not be confirmed.").foregroundStyle(.orange) }
                if let directory, directoryContext == issueContext() {
                    if directory.items.isEmpty { Text("No requests in this page.") }
                    ForEach(directory.items, id: \.draftId) { item in
                        HStack {
                            Text("\(item.draftId) · \(item.change.displayedFields.joined(separator: " · "))").textSelection(.enabled)
                            Button("Use draft ID") { if directoryContext == issueContext() { selectedDraftID = item.draftId } }.disabled(disabled || directoryBusy)
                        }
                    }
                }
            }
            if canReadRequest {
                FleetTopologyRequestView(profileID: profileID, authority: authority, operation: operation, disabled: disabled, canRequest: canRequest, issueContext: issueContext, readActor: readActor, read: readRequest, submit: requestDraft, selectDraft: { selectedDraftID = $0 })
            }
        }.onDisappear { directoryGeneration += 1; directoryBusy = false }
    }

    @MainActor private func loadDirectory(_ cursor: String) async {
        guard !directoryBusy, canReadDirectory, let context = issueContext(), context.profileID == profileID else { return }
        directoryBusy = true; directoryError = false; directoryGeneration += 1
        let issued = directoryGeneration
        do {
            let value = try await readDirectory(operation, cursor)
            guard issued == directoryGeneration, issueContext() == context else { directoryBusy = false; return }
            guard value.matches(operation: operation, cursor: cursor) else { throw NornClientError.invalidResponse }
            directory = value; directoryContext = context
        } catch {
            if issued == directoryGeneration && issueContext() == context { directory = nil; directoryContext = context; directoryError = true }
        }
        if issued == directoryGeneration { directoryBusy = false }
    }
}
