import CryptoKit
import Foundation

// JSONDecoder and JSONSerialization otherwise accept repeated object keys.
nonisolated private struct TopologyJSONKeys {
    let bytes: [UInt8]
    var offset = 0
    mutating func whitespace() { while offset < bytes.count && [9, 10, 13, 32].contains(bytes[offset]) { offset += 1 } }
    mutating func string() -> String? {
        guard offset < bytes.count, bytes[offset] == 34 else { return nil }
        let start = offset; offset += 1
        while offset < bytes.count {
            let byte = bytes[offset]; offset += 1
            if byte == 92 { guard offset < bytes.count else { return nil }; offset += 1; continue }
            if byte == 34 { return try? JSONDecoder().decode(String.self, from: Data(bytes[start..<offset])) }
            if byte < 32 { return nil }
        }
        return nil
    }
    mutating func value(depth: Int) -> Bool {
        guard depth <= 32 else { return false }
        whitespace(); guard offset < bytes.count else { return false }
        if bytes[offset] == 34 { return string() != nil }
        if bytes[offset] == 123 {
            offset += 1; whitespace(); var keys = Set<String>()
            if offset < bytes.count && bytes[offset] == 125 { offset += 1; return true }
            while true {
                whitespace(); guard let key = string(), keys.insert(key).inserted else { return false }
                whitespace(); guard offset < bytes.count && bytes[offset] == 58 else { return false }
                offset += 1; guard value(depth: depth + 1) else { return false }; whitespace()
                guard offset < bytes.count else { return false }
                if bytes[offset] == 125 { offset += 1; return true }
                guard bytes[offset] == 44 else { return false }; offset += 1
            }
        }
        if bytes[offset] == 91 {
            offset += 1; whitespace()
            if offset < bytes.count && bytes[offset] == 93 { offset += 1; return true }
            while true {
                guard value(depth: depth + 1) else { return false }; whitespace()
                guard offset < bytes.count else { return false }
                if bytes[offset] == 93 { offset += 1; return true }
                guard bytes[offset] == 44 else { return false }; offset += 1
            }
        }
        let start = offset
        while offset < bytes.count && ![9, 10, 13, 32, 44, 93, 125].contains(bytes[offset]) { offset += 1 }
        return offset > start
    }
    mutating func valid() -> Bool { guard value(depth: 0) else { return false }; whitespace(); return offset == bytes.count }
}

nonisolated struct NornFleetTopologyDraft: Decodable, Sendable {
    enum Value: Decodable, Equatable, Sendable, CustomStringConvertible {
        case text(String), number(Int)
        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let number = try? container.decode(Int.self) { self = .number(number); return }
            self = .text(try container.decode(String.self))
        }
        var description: String {
            switch self { case .text(let value): value; case .number(let value): String(value) }
        }
    }
    struct Change: Decodable, Sendable {
        let pool: String
        let size: String?
        let min: Int?
        let desired: Int?
        let max: Int?
        func value(for field: String) -> Value? {
            switch field {
            case "size": size.map(Value.text)
            case "min": min.map(Value.number)
            case "desired": desired.map(Value.number)
            case "max": max.map(Value.number)
            default: nil
            }
        }
    }
    struct FieldChange: Decodable, Sendable { let field: String; let before: Value; let after: Value }
    let schemaVersion: String
    let operationId: String
    let draftId: String
    let targetId: String
    let sourceCommit: String
    let repository: String
    let sourcePath: String
    let sourceDigest: String
    let resultDigest: String
    let source: Data
    let document: Data
    let change: Change
    let changes: [FieldChange]
    let reportedBy: String
    let recordedAt: String
    let requiresNewCommit: Bool
    let authorizesPlan: Bool
    let authorizesApply: Bool
    let releasesFence: Bool

    static let stagingTarget = "tgt_db6f430350ca86311259b6d18fad75b5c90099ba06cc08961023039c8e0cc801"
    static func validID(_ value: String) -> Bool { UUID(uuidString: value)?.uuidString.lowercased() == value }
    static func exactShape(_ data: Data) -> Bool {
        var keys = TopologyJSONKeys(bytes: Array(data))
        guard keys.valid(), let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              Set(object.keys) == Set(["schemaVersion", "operationId", "draftId", "targetId", "sourceCommit", "repository", "sourcePath", "sourceDigest", "resultDigest", "source", "document", "change", "changes", "reportedBy", "recordedAt", "requiresNewCommit", "authorizesPlan", "authorizesApply", "releasesFence"]),
              let change = object["change"] as? [String: Any], change["pool"] is String,
              Set(change.keys).isSubset(of: Set(["pool", "size", "min", "desired", "max"])), change.count >= 2,
              !change.values.contains(where: { $0 is NSNull }),
              let rows = object["changes"] as? [[String: Any]] else { return false }
        return rows.allSatisfy { Set($0.keys) == Set(["field", "before", "after"]) }
    }
    func matches(operation: NornFleetLifecycleRecord, draft: String) -> Bool {
        guard schemaVersion == "norn.fleet-lifecycle-topology-draft/v1", Self.validID(operation.id), Self.validID(draft),
              operation.action == "change", operationId == operation.id, draftId == draft, targetId == operation.targetId,
              targetId == Self.stagingTarget, sourceCommit == operation.sourceCommit,
              sourceCommit.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil,
              repository == "antiartificial/norn-fleet", sourcePath == "environments/staging/nyc3/cluster.yaml",
              !source.isEmpty, source.count <= 131_072, !document.isEmpty, document.count <= 131_072,
              sourceDigest == "sha256:" + SHA256.hash(data: source).map({ String(format: "%02x", $0) }).joined(),
              resultDigest == "sha256:" + SHA256.hash(data: document).map({ String(format: "%02x", $0) }).joined(),
              sourceDigest != resultDigest, !reportedBy.isEmpty, NornFleetMarkerRequest.validDate(recordedAt),
              requiresNewCommit, !authorizesPlan, !authorizesApply, !releasesFence,
              change.pool.range(of: "^[a-z0-9][a-z0-9-]{0,127}$", options: .regularExpression) != nil,
              change.size.map({ !$0.isEmpty }) ?? true, [change.min, change.desired, change.max].allSatisfy({ $0.map { $0 >= 0 } ?? true }),
              (1...4).contains(changes.count), Set(changes.map(\.field)).count == changes.count else { return false }
        return changes.allSatisfy { item in
            guard item.before != item.after, change.value(for: item.field) == item.after else { return false }
            switch (item.before, item.after) {
            case (.text(let before), .text(let after)): return item.field == "size" && !before.isEmpty && !after.isEmpty
            case (.number(let before), .number(let after)): return ["min", "desired", "max"].contains(item.field) && before >= 0 && after >= 0
            default: return false
            }
        }
    }
}


nonisolated struct NornFleetDraftRevisionPoll: Decodable, Sendable {
    nonisolated struct Report: Decodable, Sendable {
        let schemaVersion, status, reportedBy, recordedAt: String
        let authorizesPlan, authorizesApply, releasesFence: Bool
    }
    let report: Report?
    let recency, readiness: String
    let authorizesPlan, authorizesApply, releasesFence: Bool
    static func exactShape(_ data: Data) -> Bool {
        var keys = TopologyJSONKeys(bytes: Array(data))
        guard keys.valid(), let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              Set(object.keys) == Set(["report", "recency", "readiness", "authorizesPlan", "authorizesApply", "releasesFence"]), let report = object["report"] else { return false }
        if report is NSNull { return true }
        guard let row = report as? [String: Any] else { return false }
        return Set(row.keys) == Set(["schemaVersion", "status", "reportedBy", "recordedAt", "authorizesPlan", "authorizesApply", "releasesFence"])
    }
    var valid: Bool {
        guard readiness == "not_checked", !authorizesPlan, !authorizesApply, !releasesFence else { return false }
        guard let report else { return recency == "never_recorded" }
        return ["recent", "stale", "clock_unconfirmed"].contains(recency) && report.schemaVersion == "norn.fleet-lifecycle-draft-revision-controller-poll/v1" &&
            ["poll_completed", "poll_incomplete", "poll_failed"].contains(report.status) && !report.reportedBy.isEmpty &&
            NornFleetMarkerRequest.validDate(report.recordedAt) && !report.authorizesPlan && !report.authorizesApply && !report.releasesFence
    }
}

nonisolated struct NornFleetDraftRevision: Decodable, Sendable {
    let schemaVersion, predecessorId, draftId, successorId, targetId, sourceCommit, sourcePath, documentDigest, reportedBy, recordedAt: String
    let authorizesPlan, authorizesApply, releasesFence: Bool

    static func exactShape(_ data: Data) -> Bool {
        var keys = TopologyJSONKeys(bytes: Array(data))
        guard keys.valid(), let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return false }
        return Set(object.keys) == Set(["schemaVersion", "predecessorId", "draftId", "successorId", "targetId", "sourceCommit", "sourcePath", "documentDigest", "reportedBy", "recordedAt", "authorizesPlan", "authorizesApply", "releasesFence"])
    }
    func matches(operation: NornFleetLifecycleRecord, draft: NornFleetTopologyDraft, successor: NornFleetLifecycleRecord) -> Bool {
        schemaVersion == "norn.fleet-lifecycle-draft-revision/v1" && draft.matches(operation: operation, draft: draft.draftId) &&
        NornFleetTopologyDraft.validID(successor.id) && successor.id != operation.id && predecessorId == operation.id &&
        draftId == draft.draftId && successorId == successor.id && targetId == draft.targetId && successor.targetId == targetId &&
        successor.action == "change" && sourceCommit == successor.sourceCommit && sourceCommit != draft.sourceCommit &&
        sourceCommit.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil &&
        sourcePath == "environments/staging/nyc3/cluster.yaml" && documentDigest == draft.resultDigest &&
        !reportedBy.isEmpty && NornFleetMarkerRequest.validDate(recordedAt) && !authorizesPlan && !authorizesApply && !releasesFence
    }
}

nonisolated struct NornFleetDraftRevisionRequest: Decodable, Equatable, Sendable {
    let schemaVersion, predecessorId, draftId, successorId, targetId, sourceCommit, documentDigest, requestedBy, requestedAt: String
    let authorizesPlan, authorizesApply, releasesFence: Bool
    static func exactShape(_ data: Data) -> Bool {
        var keys = TopologyJSONKeys(bytes: Array(data))
        guard keys.valid(), let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return false }
        return Set(object.keys) == Set(["schemaVersion", "predecessorId", "draftId", "successorId", "targetId", "sourceCommit", "documentDigest", "requestedBy", "requestedAt", "authorizesPlan", "authorizesApply", "releasesFence"])
    }
    static func exactPendingShape(_ data: Data) -> Bool {
        var keys = TopologyJSONKeys(bytes: Array(data))
        guard keys.valid(), let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return false }
        return Set(object.keys) == Set(["authority", "operationID", "draftID", "successorID", "targetID", "sourceCommit", "documentDigest", "actor"])
    }
    static func isNotFoundProblem(_ data: Data) -> Bool {
        var keys = TopologyJSONKeys(bytes: Array(data))
        guard keys.valid(), let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              object["code"] as? String == "draft_revision_request_not_found",
              object["type"] as? String == "https://norn.dev/problems/draft_revision_request_not_found",
              let status = object["status"] as? NSNumber, CFGetTypeID(status) != CFBooleanGetTypeID(), status.doubleValue == 404 else { return false }
        return true
    }
    func matches(operation: NornFleetLifecycleRecord, draft: NornFleetTopologyDraft, successor: NornFleetLifecycleRecord) -> Bool {
        schemaVersion == "norn.fleet-lifecycle-draft-revision-request/v1" && draft.matches(operation: operation, draft: draft.draftId) &&
        NornFleetTopologyDraft.validID(successor.id) && successor.id != operation.id && predecessorId == operation.id &&
        draftId == draft.draftId && successorId == successor.id && targetId == draft.targetId && successor.targetId == targetId &&
        successor.action == "change" && sourceCommit == successor.sourceCommit && sourceCommit != draft.sourceCommit &&
        sourceCommit.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil && documentDigest == draft.resultDigest &&
        !requestedBy.isEmpty && NornFleetMarkerRequest.validDate(requestedAt) && !authorizesPlan && !authorizesApply && !releasesFence
    }
}

nonisolated struct NornFleetTopologyDiagnostic: Decodable, Sendable {
    let schemaVersion, operationId, draftId, targetId, code, reportedBy, recordedAt: String
    let authorizesPlan, authorizesApply, releasesFence: Bool

    static func exactShape(_ data: Data) -> Bool {
        var keys = TopologyJSONKeys(bytes: Array(data))
        guard keys.valid(), let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return false }
        return Set(object.keys) == Set(["schemaVersion", "operationId", "draftId", "targetId", "code", "reportedBy", "recordedAt", "authorizesPlan", "authorizesApply", "releasesFence"])
    }
    func matches(operation: NornFleetLifecycleRecord, draft: String) -> Bool {
        schemaVersion == "norn.fleet-lifecycle-topology-draft-diagnostic/v1" &&
        NornFleetTopologyDraft.validID(operation.id) && NornFleetTopologyDraft.validID(draft) &&
        operation.action == "change" && operation.targetId == NornFleetTopologyDraft.stagingTarget &&
        operationId == operation.id && draftId == draft && targetId == operation.targetId &&
        ["draft_unconfirmed", "publication_unconfirmed"].contains(code) && !reportedBy.isEmpty &&
        NornFleetMarkerRequest.validDate(recordedAt) && !authorizesPlan && !authorizesApply && !releasesFence
    }
}

nonisolated struct NornFleetTopologyRequestChange: Codable, Equatable, Sendable {
    let pool: String
    let size: String?
    let min: Int?
    let desired: Int?
    let max: Int?
    var displayedFields: [String] {
        var fields = ["Pool: \(pool)"]
        if let size { fields.append("Size: \(size)") }
        if let min { fields.append("Minimum: \(min)") }
        if let desired { fields.append("Desired: \(desired)") }
        if let max { fields.append("Maximum: \(max)") }
        return fields
    }
    var isValid: Bool {
        pool.range(of: "^[a-z0-9][a-z0-9-]{0,127}$", options: .regularExpression) != nil &&
        (size != nil || min != nil || desired != nil || max != nil) &&
        (size.map { !$0.isEmpty && $0.utf8.count <= 128 } ?? true) &&
        [min, desired, max].allSatisfy { $0.map { $0 >= 0 } ?? true }
    }
}

nonisolated struct NornFleetTopologyRequest: Decodable, Sendable {
    static func canRequest(operation: NornFleetLifecycleRecord) -> Bool {
        operation.action == "change" && operation.targetId == NornFleetTopologyDraft.stagingTarget &&
        operation.phase == "requested" && operation.revision == 1 && operation.plan == nil
    }
    let schemaVersion, operationId, draftId, targetId, sourceCommit: String
    let change: NornFleetTopologyRequestChange
    let requestedBy, requestedAt: String
    let authorizesPlan, authorizesApply, releasesFence: Bool
    static func isNotFoundProblem(_ data: Data) -> Bool {
        var keys = TopologyJSONKeys(bytes: Array(data))
        guard keys.valid(), let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              object["code"] as? String == "topology_request_not_found",
              object["type"] as? String == "https://norn.dev/problems/topology_request_not_found",
              let status = object["status"] as? NSNumber, CFGetTypeID(status) != CFBooleanGetTypeID(), status.doubleValue == 404 else { return false }
        return true
    }
    static func exactShape(_ data: Data) -> Bool {
        var keys = TopologyJSONKeys(bytes: Array(data))
        guard keys.valid(), let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              Set(object.keys) == Set(["schemaVersion", "operationId", "draftId", "targetId", "sourceCommit", "change", "requestedBy", "requestedAt", "authorizesPlan", "authorizesApply", "releasesFence"]),
              let change = object["change"] as? [String: Any], change["pool"] is String,
              Set(change.keys).isSubset(of: Set(["pool", "size", "min", "desired", "max"])), change.count >= 2,
              !change.values.contains(where: { $0 is NSNull }) else { return false }
        return true
    }
    func matches(operation: NornFleetLifecycleRecord, draft: String, expected: NornFleetTopologyRequestChange? = nil) -> Bool {
        schemaVersion == "norn.fleet-lifecycle-topology-draft-request/v1" &&
        NornFleetTopologyDraft.validID(operation.id) && NornFleetTopologyDraft.validID(draft) &&
        operation.action == "change" && operation.targetId == NornFleetTopologyDraft.stagingTarget &&
        operationId == operation.id && draftId == draft && targetId == operation.targetId && sourceCommit == operation.sourceCommit &&
        sourceCommit.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil &&
        change.isValid && (expected.map { $0 == change } ?? true) && !requestedBy.isEmpty &&
        NornFleetMarkerRequest.validDate(requestedAt) && !authorizesPlan && !authorizesApply && !releasesFence
    }
}

nonisolated struct TopologyReceiptKeys {
    let data: Data
    mutating func requestData() -> Data? {
        var keys = TopologyJSONKeys(bytes: Array(data))
        guard keys.valid(), let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              Set(object.keys) == Set(["request", "replayed"]),
              let replayed = object["replayed"] as? NSNumber, CFGetTypeID(replayed) == CFBooleanGetTypeID(),
              let request = object["request"] as? [String: Any], JSONSerialization.isValidJSONObject(request) else { return nil }
        return try? JSONSerialization.data(withJSONObject: request)
    }
}

nonisolated struct NornFleetTopologyDirectory: Decodable, Sendable {
    let schemaVersion, operationId: String
    let items: [NornFleetTopologyRequest]
    let nextCursor: String
    let authorizesPlan, authorizesApply, releasesFence: Bool
    static func exactShape(_ data: Data) -> Bool {
        var keys = TopologyJSONKeys(bytes: Array(data))
        guard keys.valid(), let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              Set(object.keys) == Set(["schemaVersion", "operationId", "items", "nextCursor", "authorizesPlan", "authorizesApply", "releasesFence"]),
              let rows = object["items"] as? [[String: Any]], rows.count <= 50 else { return false }
        return rows.allSatisfy { row in
            guard let data = try? JSONSerialization.data(withJSONObject: row) else { return false }
            return NornFleetTopologyRequest.exactShape(data)
        }
    }
    func matches(operation: NornFleetLifecycleRecord, cursor: String) -> Bool {
        guard schemaVersion == "norn.fleet-lifecycle-topology-draft-directory/v1", operationId == operation.id,
              items.count <= 50, !authorizesPlan, !authorizesApply, !releasesFence,
              cursor.isEmpty || NornFleetTopologyDraft.validID(cursor) else { return false }
        var last = cursor
        for item in items {
            guard NornFleetTopologyDraft.validID(item.draftId), (last.isEmpty || item.draftId > last),
                  item.matches(operation: operation, draft: item.draftId) else { return false }
            last = item.draftId
        }
        return nextCursor.isEmpty || (items.count == 50 && nextCursor == last)
    }
}
