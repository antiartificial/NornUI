import SwiftUI

nonisolated struct FleetMarkerIdentity: Codable, Hashable, Sendable {
    let authority: String
    let operation: String
    let candidate: String

    static func decodeStored(_ raw: String) throws -> Set<Self> {
        guard !raw.isEmpty else { return [] }
        guard raw.utf8.count <= 65_536, let data = raw.data(using: .utf8),
              let objects = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]], objects.count <= 50,
              objects.allSatisfy({ Set($0.keys) == Set(["authority", "operation", "candidate"]) }),
              let values = try? JSONDecoder().decode([Self].self, from: data), Set(values).count == values.count,
              values.allSatisfy({ value in
                  guard let authority = URLComponents(string: value.authority), authority.scheme != nil, authority.host != nil,
                        authority.user == nil, authority.password == nil, authority.query == nil, authority.fragment == nil else { return false }
                  return NornFleetMarkerRequest.validIDs(operation: value.operation, candidate: value.candidate)
              }) else { throw NornClientError.invalidResponse }
        return Set(values)
    }

    static func encodeStored(_ values: Set<Self>) throws -> String {
        guard values.count <= 50 else { throw NornClientError.invalidResponse }
        let ordered = values.sorted { ($0.authority, $0.operation, $0.candidate) < ($1.authority, $1.operation, $1.candidate) }
        guard let raw = String(data: try JSONEncoder().encode(ordered), encoding: .utf8), try decodeStored(raw) == values else { throw NornClientError.invalidResponse }
        return raw
    }
}

struct FleetMarkerCandidateView: View {
    @AppStorage private var retainedJSON: String
    @State private var operation = ""
    @State private var candidate = ""
    @State private var request: NornFleetMarkerRequest?
    @State private var review: NornFleetMarkerReview?
    @State private var message = ""
    @State private var busy = false
    let authority: String
    let canRequest: Bool
    let issueContext: () -> NornMutationContext?
    let record: (String, String, String, NornMutationContext) async throws -> NornFleetMarkerRequest
    let readRequest: (String, String) async throws -> NornFleetMarkerRequest
    let readReview: (NornFleetMarkerRequest) async throws -> NornFleetMarkerReview
    let profileID: UUID
    let challengeSupported: Bool
    let selectionSupported: Bool
    let readChallenge: (NornFleetMarkerReview) async throws -> NornFleetMarkerChallenge
    let requestChallenge: (NornFleetMarkerReview, String, NornMutationContext) async throws -> NornFleetMarkerChallenge
    let readSelection: (NornFleetMarkerChallenge) async throws -> NornFleetMarkerReviewSelection
    let selectReview: (NornFleetMarkerChallenge, UInt64, UInt64, String, NornMutationContext) async throws -> NornFleetMarkerReviewSelection
    let readApproval: (NornFleetMarkerChallenge, NornFleetMarkerReviewSelection) async throws -> NornFleetMarkerApprovalObservation

    init(profileID: UUID, authority: String, canRequest: Bool, issueContext: @escaping () -> NornMutationContext?,
         record: @escaping (String, String, String, NornMutationContext) async throws -> NornFleetMarkerRequest,
         readRequest: @escaping (String, String) async throws -> NornFleetMarkerRequest,
         readReview: @escaping (NornFleetMarkerRequest) async throws -> NornFleetMarkerReview,
         challengeSupported: Bool = false, selectionSupported: Bool = false,
         readChallenge: @escaping (NornFleetMarkerReview) async throws -> NornFleetMarkerChallenge = { _ in throw NornClientError.invalidResponse },
         requestChallenge: @escaping (NornFleetMarkerReview, String, NornMutationContext) async throws -> NornFleetMarkerChallenge = { _, _, _ in throw NornClientError.invalidResponse },
         readSelection: @escaping (NornFleetMarkerChallenge) async throws -> NornFleetMarkerReviewSelection = { _ in throw NornClientError.invalidResponse },
         selectReview: @escaping (NornFleetMarkerChallenge, UInt64, UInt64, String, NornMutationContext) async throws -> NornFleetMarkerReviewSelection = { _, _, _, _, _ in throw NornClientError.invalidResponse },
         readApproval: @escaping (NornFleetMarkerChallenge, NornFleetMarkerReviewSelection) async throws -> NornFleetMarkerApprovalObservation = { _, _ in throw NornClientError.invalidResponse }) {
        _retainedJSON = AppStorage(wrappedValue: "", "fleet.marker.candidates.\(profileID.uuidString)")
        self.authority = authority; self.canRequest = canRequest; self.issueContext = issueContext
        self.record = record; self.readRequest = readRequest; self.readReview = readReview
        self.profileID = profileID; self.challengeSupported = challengeSupported; self.selectionSupported = selectionSupported
        self.readChallenge = readChallenge; self.requestChallenge = requestChallenge; self.readSelection = readSelection
        self.selectReview = selectReview; self.readApproval = readApproval
    }

    private var retained: [FleetMarkerIdentity] {
        ((try? FleetMarkerIdentity.decodeStored(retainedJSON)) ?? []).filter { $0.authority == authority }
            .sorted { ($0.operation, $0.candidate) < ($1.operation, $1.candidate) }
    }
    private var validIdentity: Bool { NornFleetMarkerRequest.validIDs(operation: operation, candidate: candidate) }

    var body: some View {
        GroupBox("State marker candidate") {
            VStack(alignment: .leading, spacing: 12) {
                Text("Record or reopen an identity for the remaining local state marker after external-removal reconciliation. Recording it does not start planning or authorize an apply or fence release.")
                    .foregroundStyle(.secondary)
                TextField("Reconciliation operation UUID", text: $operation).textFieldStyle(.roundedBorder).disabled(busy).onChange(of: operation) { _, _ in clearEvidence() }
                TextField("Marker candidate UUID", text: $candidate).textFieldStyle(.roundedBorder).disabled(busy).onChange(of: candidate) { _, _ in clearEvidence() }
                HStack {
                    Button("Open candidate") { Task { await open() } }.disabled(busy || !validIdentity)
                    if canRequest {
                        Button("Generate candidate UUID") { candidate = UUID().uuidString.lowercased() }.disabled(busy)
                        Button(busy ? "Working…" : "Record candidate") { Task { await submit() } }.disabled(busy || !validIdentity)
                    }
                }
                if !retained.isEmpty {
                    Text("Candidate identities retained on this Mac:").foregroundStyle(.secondary)
                    ForEach(retained, id: \.self) { value in
                        HStack {
                            Text("\(value.operation) / \(value.candidate)").font(.caption.monospaced()).textSelection(.enabled)
                            Button("Restore identity") { operation = value.operation; candidate = value.candidate }.disabled(busy)
                        }
                    }
                }
                if !message.isEmpty { Text(message).accessibilityIdentifier("markerStatus") }
                if let request {
                    Divider(); Text("Recorded request").font(.headline)
                    Text("Recorded: \(request.requestedAt)")
                    Text("Target: \(request.targetId)")
                    Text("Source: \(request.sourceCommit)")
                    Text("Predecessor state: \(request.postLineage), serial \(request.postSerial), version \(request.postBackendVersionId)")
                    Text("State SHA-256: \(request.postStateSha256)")
                    Text("Terminal evidence SHA-256: \(request.terminalEvidenceSha256)")
                }
                if let review {
                    Divider(); Text("Historical verifier review").font(.headline)
                    Text("Recorded: \(review.recordedAt)")
                    Text("Account: \(review.account)")
                    Text("Backend: \(review.stateBackend)")
                    Text("Plan SHA-256: \(review.evidence.planSha256)")
                    Text("Plan JSON SHA-256: \(review.evidence.planJsonSha256)")
                    Text("Marker: terraform_data.fleet_contract; identity SHA-256 \(review.evidence.markerIdSha256)")
                    Text("Outputs to remove: \(review.evidence.outputs.count)")
                    ForEach(review.evidence.outputs, id: \.name) { output in Text("\(output.name) (\(output.sensitive ? "sensitive" : "not marked sensitive"); value withheld)") }
                    Text("This review is not approval and does not authorize an apply or fence release.").foregroundStyle(.secondary)
                    if challengeSupported {
                        FleetMarkerApprovalView(profileID: profileID, authority: authority, review: review, canOperate: canRequest,
                                                selectionSupported: selectionSupported, issueContext: issueContext,
                                                readChallenge: readChallenge, requestChallenge: requestChallenge,
                                                readSelection: readSelection, selectReview: selectReview, readApproval: readApproval)
                            .id("\(review.operationId):\(review.candidateId)")
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
        }
    }

    private func clearEvidence() { request = nil; review = nil; message = "" }

    private func open() async {
        guard !busy, validIdentity else { return }
        let context = issueContext(), operationID = operation, candidateID = candidate
        clearEvidence(); busy = true; defer { busy = false }
        do {
            let value = try await readRequest(operationID, candidateID)
            guard issueContext() == context, operation == operationID, candidate == candidateID else { return }
            guard value.matches(operation: operationID, candidate: candidateID) else { throw NornClientError.invalidResponse }
            request = value
            await loadReview(value, context: context)
        } catch { guard issueContext() == context, operation == operationID, candidate == candidateID else { return }; message = "Candidate request could not be confirmed. Its current status is unknown." }
    }

    private func submit() async {
        guard !busy, canRequest, validIdentity, let context = issueContext() else { return }
        clearEvidence()
        do {
            var values = try FleetMarkerIdentity.decodeStored(retainedJSON)
            values.insert(FleetMarkerIdentity(authority: authority, operation: operation, candidate: candidate))
            retainedJSON = try FleetMarkerIdentity.encodeStored(values)
            guard try FleetMarkerIdentity.decodeStored(retainedJSON) == values else { throw NornClientError.invalidResponse }
        } catch { message = "The candidate identity could not be retained on this Mac. No request was sent."; return }
        busy = true; defer { busy = false }
        do {
            let value = try await record(operation, candidate, authority, context)
            guard issueContext() == context else { return }
            guard value.matches(operation: operation, candidate: candidate) else { throw NornClientError.invalidResponse }
            request = value
            await loadReview(value, context: context)
        } catch { guard issueContext() == context else { return }; message = "The request may have been recorded. Reopen this same candidate before retrying." }
    }

    private func loadReview(_ value: NornFleetMarkerRequest, context: NornMutationContext?) async {
        do {
            let found = try await readReview(value)
            guard issueContext() == context, value.matches(operation: operation, candidate: candidate) else { return }
            guard found.matches(value) else { throw NornClientError.invalidResponse }
            review = found
            message = "Historical verifier review recorded. Current state and fence ownership remain unconfirmed."
        } catch { guard issueContext() == context, value.matches(operation: operation, candidate: candidate) else { return }; review = nil; message = "Candidate request is recorded. The review is unavailable or not yet recorded; review status is unconfirmed." }
    }
}
