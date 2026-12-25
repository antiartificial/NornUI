import SwiftUI

nonisolated struct FleetMarkerPendingSelection: Codable, Hashable, Sendable {
    let authority: String
    let operation: String
    let candidate: String
    let challengeSha256: String
    let reviewRunId: UInt64
    let replacesReviewRunId: UInt64

    func canRetry(challenge: String, currentRun: UInt64?) -> Bool {
        challengeSha256 == challenge && (currentRun.map { $0 == replacesReviewRunId } ?? (replacesReviewRunId == 0))
    }

    static func decodeStored(_ raw: String) throws -> Set<Self> {
        guard !raw.isEmpty else { return [] }
        guard raw.utf8.count <= 65_536, let data = raw.data(using: .utf8),
              let objects = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]], objects.count <= 50,
              objects.allSatisfy({ Set($0.keys) == Set(["authority", "operation", "candidate", "challengeSha256", "reviewRunId", "replacesReviewRunId"]) }),
              let values = try? JSONDecoder().decode([Self].self, from: data), Set(values).count == values.count,
              values.allSatisfy({ value in
                  guard let authority = URLComponents(string: value.authority), authority.scheme != nil, authority.host != nil,
                        authority.user == nil, authority.password == nil, authority.query == nil, authority.fragment == nil else { return false }
                  return NornFleetMarkerRequest.validIDs(operation: value.operation, candidate: value.candidate) &&
                      value.challengeSha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil &&
                      value.reviewRunId > 0 && value.reviewRunId <= 9_007_199_254_740_991 &&
                      value.replacesReviewRunId <= 9_007_199_254_740_991 && value.reviewRunId != value.replacesReviewRunId
              }) else { throw NornClientError.invalidResponse }
        let identities = values.map { FleetMarkerIdentity(authority: $0.authority, operation: $0.operation, candidate: $0.candidate) }
        guard Set(identities).count == identities.count else { throw NornClientError.invalidResponse }
        return Set(values)
    }

    static func encodeStored(_ values: Set<Self>) throws -> String {
        guard values.count <= 50 else { throw NornClientError.invalidResponse }
        let ordered = values.sorted { ($0.authority, $0.operation, $0.candidate) < ($1.authority, $1.operation, $1.candidate) }
        guard let raw = String(data: try JSONEncoder().encode(ordered), encoding: .utf8), try decodeStored(raw) == values else { throw NornClientError.invalidResponse }
        return raw
    }

    static func removing<Context: Equatable>(_ value: Self, from raw: String, issued: Context, current: Context?) throws -> String? {
        guard current == issued else { return nil }
        var values = try decodeStored(raw)
        guard values.remove(value) != nil else { return nil }
        return try encodeStored(values)
    }
}

struct FleetMarkerApprovalView: View {
    @AppStorage private var retainedJSON: String
    @State private var challenge: NornFleetMarkerChallenge?
    @State private var selection: NornFleetMarkerReviewSelection?
    @State private var observation: NornFleetMarkerApprovalObservation?
    @State private var run = ""
    @State private var prior = "0"
    @State private var status = ""
    @State private var busy = false
    @State private var retryAvailable = false
    let authority: String
    let review: NornFleetMarkerReview
    let canOperate: Bool
    let selectionSupported: Bool
    let issueContext: () -> NornMutationContext?
    let readChallenge: (NornFleetMarkerReview) async throws -> NornFleetMarkerChallenge
    let requestChallenge: (NornFleetMarkerReview, String, NornMutationContext) async throws -> NornFleetMarkerChallenge
    let readSelection: (NornFleetMarkerChallenge) async throws -> NornFleetMarkerReviewSelection
    let selectReview: (NornFleetMarkerChallenge, UInt64, UInt64, String, NornMutationContext) async throws -> NornFleetMarkerReviewSelection
    let readApproval: (NornFleetMarkerChallenge, NornFleetMarkerReviewSelection) async throws -> NornFleetMarkerApprovalObservation

    init(profileID: UUID, authority: String, review: NornFleetMarkerReview, canOperate: Bool, selectionSupported: Bool,
         issueContext: @escaping () -> NornMutationContext?,
         readChallenge: @escaping (NornFleetMarkerReview) async throws -> NornFleetMarkerChallenge,
         requestChallenge: @escaping (NornFleetMarkerReview, String, NornMutationContext) async throws -> NornFleetMarkerChallenge,
         readSelection: @escaping (NornFleetMarkerChallenge) async throws -> NornFleetMarkerReviewSelection,
         selectReview: @escaping (NornFleetMarkerChallenge, UInt64, UInt64, String, NornMutationContext) async throws -> NornFleetMarkerReviewSelection,
         readApproval: @escaping (NornFleetMarkerChallenge, NornFleetMarkerReviewSelection) async throws -> NornFleetMarkerApprovalObservation) {
        _retainedJSON = AppStorage(wrappedValue: "", "fleet.marker.review.selections.\(profileID.uuidString)")
        self.authority = authority; self.review = review; self.canOperate = canOperate; self.selectionSupported = selectionSupported
        self.issueContext = issueContext; self.readChallenge = readChallenge; self.requestChallenge = requestChallenge
        self.readSelection = readSelection; self.selectReview = selectReview; self.readApproval = readApproval
    }

    private var stored: Set<FleetMarkerPendingSelection>? { try? FleetMarkerPendingSelection.decodeStored(retainedJSON) }
    private var pending: FleetMarkerPendingSelection? {
        stored?.first { $0.authority == authority && $0.operation == review.operationId && $0.candidate == review.candidateId }
    }
    private var workStaging: Bool {
        review.account == "17f40050233d1cd4962b44050e82a0dd01f8dff7" &&
        review.stateBackend == "s3://norn-work-fleet-state/staging/nyc3/terraform.tfstate" &&
        review.sourceCommit.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil
    }
    private func exactRun(_ text: String, allowZero: Bool) -> UInt64? {
        guard let value = UInt64(text), String(value) == text, value <= 9_007_199_254_740_991, allowZero || value > 0 else { return nil }
        return value
    }

    var body: some View {
        GroupBox("Protected marker review") {
            VStack(alignment: .leading, spacing: 10) {
                Text("The handoff is historical. Fresh state and containment checks remain required; no apply or fence release is authorized.").foregroundStyle(.secondary)
                if !workStaging { Text("Work-staging review is unavailable for this account or backend.") }
                HStack {
                    Button("Reopen review status") { Task { await reopen() } }.disabled(busy)
                    if canOperate && workStaging { Button("Prepare review challenge") { Task { await prepare() } }.disabled(busy) }
                }
                if let pending { Text("Unconfirmed selection retained: run \(pending.reviewRunId), replacing \(pending.replacesReviewRunId). Reopen review status before retrying.") }
                if canOperate && workStaging && retryAvailable, let pending {
                    Button("Retry exact retained selection") { Task { await retry(pending) } }.disabled(busy)
                }
                if stored == nil { Text("The retained selection could not be read. Selection requests remain disabled; inspect the authority and retained data.") }
                if let challenge {
                    Text("Challenge SHA-256: \(challenge.bindingSha256)").textSelection(.enabled)
                    if workStaging, let url = URL(string: "https://github.com/antiartificial/norn-fleet/actions/workflows/work-staging-marker-review.yml") {
                        Text("Verify the bot request on protected main and the reviewed revision. As antiartificial, run the same workflow with decision approve or deny, request_run_id set to the bot run ID, and challenge_sha256 set to \(challenge.bindingSha256). Submit only the successful approval run ID within 30 minutes.")
                        Link("Open protected GitHub workflow", destination: url)
                    }
                }
                if let selection { Text("Selection observed at read: run \(selection.reviewRunId), replacing \(selection.replacesReviewRunId).") }
                if let observation { Text("Historical independent review recorded: \(observation.recordedAt); reviewer ID \(observation.evidence.reviewerId).") }
                if canOperate && workStaging && selectionSupported && challenge != nil {
                    TextField("Review run ID", text: $run).textFieldStyle(.roundedBorder).disabled(busy)
                    TextField("Replaced review run ID (0 for first)", text: $prior).textFieldStyle(.roundedBorder).disabled(busy)
                    Button("Select review run") { Task { await submit() } }.disabled(busy || pending != nil || stored == nil)
                }
                if !status.isEmpty { Text(status).accessibilityIdentifier("markerApprovalStatus") }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func prepare() async {
        guard !busy, canOperate, workStaging, let context = issueContext() else { return }
        busy = true; selection = nil; observation = nil; retryAvailable = false; defer { busy = false }
        do {
            let value = try await requestChallenge(review, authority, context)
            guard issueContext() == context else { return }
            guard value.matches(review) else { throw NornClientError.invalidResponse }
            challenge = value; status = "Challenge recorded. It is not an approval or execution grant."
        } catch { guard issueContext() == context else { return }; challenge = nil; status = "The challenge may have been recorded. Reopen review status before retrying." }
    }

    private func reopen() async {
        guard !busy else { return }
        let context = issueContext()
        busy = true; challenge = nil; selection = nil; observation = nil; retryAvailable = false; defer { busy = false }
        do {
            let value = try await readChallenge(review)
            guard issueContext() == context else { return }
            guard value.matches(review) else { throw NornClientError.invalidResponse }
            challenge = value
            guard selectionSupported else { status = "Historical challenge recorded. Review selection is unavailable on this authority."; return }
            let selected: NornFleetMarkerReviewSelection
            do {
                selected = try await readSelection(value)
                guard issueContext() == context else { return }
                guard selected.matches(value) else { throw NornClientError.invalidResponse }
            } catch {
                guard issueContext() == context else { return }
                if case NornClientError.http(status: 404, message: _, requestID: _) = error,
                   let pending, pending.canRetry(challenge: value.bindingSha256, currentRun: nil) {
                    retryAvailable = true; status = "No selection was found at this read. You can retry the exact retained first selection."
                } else { status = "Challenge recorded. Review selection is unavailable or not yet recorded; status is unconfirmed." }
                return
            }
            selection = selected
            if let pending, pending.challengeSha256 == selected.challengeSha256, pending.reviewRunId == selected.reviewRunId,
               pending.replacesReviewRunId == selected.replacesReviewRunId {
                var values = try FleetMarkerPendingSelection.decodeStored(retainedJSON); values.remove(pending)
                retainedJSON = try FleetMarkerPendingSelection.encodeStored(values)
                guard try FleetMarkerPendingSelection.decodeStored(retainedJSON) == values else { throw NornClientError.invalidResponse }
            } else if let pending, pending.canRetry(challenge: selected.challengeSha256, currentRun: selected.reviewRunId) {
                retryAvailable = true
            }
            do {
                let observed = try await readApproval(value, selected)
                guard issueContext() == context else { return }
                let rechecked = try await readSelection(value)
                guard issueContext() == context else { return }
                guard observed.matches(selected, challenge: value), rechecked == selected else { throw NornClientError.invalidResponse }
                observation = observed; status = "Historical independent review recorded. Current state and containment remain unconfirmed."
            } catch { guard issueContext() == context else { return }; status = "A review selection was observed. Independent review is unavailable or changed; current status is unconfirmed." }
        } catch { guard issueContext() == context else { return }; challenge = nil; selection = nil; observation = nil; status = "Review status could not be confirmed. Inspect the candidate before retrying." }
    }

    private func submit() async {
        guard !busy, canOperate, workStaging, selectionSupported, let challenge,
              let reviewRunId = exactRun(run, allowZero: false), let replacesReviewRunId = exactRun(prior, allowZero: true),
              reviewRunId != replacesReviewRunId, let context = issueContext() else {
            status = "Enter an exact review run and current prior run, or 0 for the first selection."; return
        }
        let value = FleetMarkerPendingSelection(authority: authority, operation: review.operationId, candidate: review.candidateId,
                                                challengeSha256: challenge.bindingSha256, reviewRunId: reviewRunId, replacesReviewRunId: replacesReviewRunId)
        do {
            var values = try FleetMarkerPendingSelection.decodeStored(retainedJSON)
            guard !values.contains(where: { $0.authority == authority && $0.operation == review.operationId && $0.candidate == review.candidateId }) else { throw NornClientError.invalidResponse }
            values.insert(value); retainedJSON = try FleetMarkerPendingSelection.encodeStored(values)
            guard try FleetMarkerPendingSelection.decodeStored(retainedJSON) == values else { throw NornClientError.invalidResponse }
        } catch { status = "Selection could not be retained, or a previous selection remains unconfirmed. No request was sent."; return }
        await sendRetained(value, context: context)
    }

    private func retry(_ value: FleetMarkerPendingSelection) async {
        guard !busy, retryAvailable, let context = issueContext() else { return }
        await sendRetained(value, context: context)
    }

    private func sendRetained(_ value: FleetMarkerPendingSelection, context: NornMutationContext) async {
        guard !busy, canOperate, workStaging, selectionSupported, let challenge, value.challengeSha256 == challenge.bindingSha256 else { return }
        do {
            guard try FleetMarkerPendingSelection.decodeStored(retainedJSON).contains(value) else { throw NornClientError.invalidResponse }
        } catch { status = "The retained selection changed or became unreadable. No request was sent."; return }
        busy = true; selection = nil; observation = nil; retryAvailable = false; defer { busy = false }
        do {
            let selected = try await selectReview(challenge, value.reviewRunId, value.replacesReviewRunId, authority, context)
            guard issueContext() == context else { return }
            guard selected.matches(challenge), selected.reviewRunId == value.reviewRunId, selected.replacesReviewRunId == value.replacesReviewRunId else { throw NornClientError.invalidResponse }
            guard let updated = try FleetMarkerPendingSelection.removing(value, from: retainedJSON, issued: context, current: issueContext()) else {
                status = "The retained selection changed while the request was in flight. Reopen the review before another action."
                return
            }
            retainedJSON = updated
            guard retainedJSON == updated else { throw NornClientError.invalidResponse }
            selection = selected; status = "Review run selected. Independent verification is not yet confirmed."
        } catch { guard issueContext() == context else { return }; status = "Selection may have been recorded. Reopen review status before retrying; the exact run is retained on this Mac." }
    }
}
