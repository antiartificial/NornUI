import Foundation

nonisolated struct NornLaunchIntent: Codable, Hashable, Sendable {
    var name: String
    var source: String
    var environment: String
    var revision: String?
    var workloads: [NornLaunchScenario.Discovery.Workload]
}

nonisolated struct NornLaunchReviewRequest: Codable, Hashable, Sendable {
    var intent: NornLaunchIntent
    var ref: String
    var mappings: [String: String]
}

nonisolated struct NornLaunchSummary: Codable, Hashable, Sendable, Identifiable {
    var reviewId: String
    var app: String
    var environment: String
    var revision: String
    var status: String
    var requester: String?
    var updatedAt: String?
    var operationId: String?
    var rehearsalStatus: String?
    var activeRevision: String?
    var observedAt: String?

    var id: String { reviewId }
}

nonisolated struct NornLaunchSummaryList: Codable, Hashable, Sendable {
    var reviews: [NornLaunchSummary]
}

nonisolated struct NornLaunchFinding: Codable, Hashable, Sendable, Identifiable {
    var code: String
    var severity: String
    var message: String
    var action: String

    var id: String { "\(code):\(severity):\(message)" }
    var blocksReview: Bool { ["block", "blocker", "critical", "error"].contains(severity.lowercased()) }
}

nonisolated struct NornLaunchAssessment: Codable, Hashable, Sendable {
    var status: String
    var findings: [NornLaunchFinding]
}

nonisolated struct NornLaunchScenario: Codable, Hashable, Sendable {
    nonisolated struct Discovery: Codable, Hashable, Sendable {
        nonisolated struct Workload: Codable, Hashable, Sendable, Identifiable {
            var name: String
            var kind: String
            var port: Int?
            var dockerfile: String?

            var id: String { name }
        }

        var workloads: [Workload]
    }

    nonisolated struct Plan: Codable, Hashable, Sendable {
        var intent: NornLaunchIntent
        var specYaml: String
    }

    var version: String
    var discovery: Discovery
    var plan: Plan
    var readiness: NornLaunchAssessment
    var verification: NornLaunchAssessment
}

nonisolated struct NornLaunchReview: Codable, Hashable, Sendable {
    var id: String
    var digest: String
    var scenario: NornLaunchScenario
    var candidates: [String]

    var blockingFindings: [NornLaunchFinding] {
        (scenario.readiness.findings + scenario.verification.findings).filter(\.blocksReview)
    }

    var isReady: Bool {
        blockingFindings.isEmpty
            && scenario.readiness.status.lowercased() == "ready"
            && ["unknown", "verified"].contains(scenario.verification.status.lowercased())
    }

    var isLocal: Bool {
        scenario.plan.intent.environment.lowercased() == "local"
    }
}

nonisolated enum NornLaunchReviewAction: String, Codable, Hashable, Sendable {
    case request
    case approve
    case reject
    case submit
    case cancel

    var isRequesterAction: Bool {
        self == .request || self == .submit || self == .cancel
    }
}

nonisolated struct NornLaunchReviewActionRequest: Codable, Hashable, Sendable {
    var action: NornLaunchReviewAction
    var digest: String
}

nonisolated struct NornLocalDeploymentRequest: Codable, Hashable, Sendable {
    var action: String
    var digest: String
    var revision: String
    var artifact: String
    var target: String

    init(action: String, digest: String, revision: String, artifact: String, target: String) {
        self.action = action
        self.digest = digest
        self.revision = revision
        self.artifact = artifact
        self.target = target
    }
}

nonisolated struct NornLocalDeployment: Codable, Hashable, Sendable {
    nonisolated struct Event: Codable, Hashable, Sendable {
        var operationId: String
        var stage: String
        var observedAt: String
        var reason: String
    }

    nonisolated struct Diagnostics: Codable, Hashable, Sendable {
        var health: String
        var checkedAt: String
        var repair: String
        var alert: String
    }

    var reviewId: String
    var digest: String
    var revision: String
    var artifact: String
    var target: String
    var status: String
    var operationId: String
    var activeRevision: String
    var observedAt: String
    var reason: String
    var canDeploy: Bool
    var canRecover: Bool
    var timeline: [Event]? = nil
    var diagnostics: Diagnostics? = nil
}

nonisolated struct NornLaunchReviewReceipt: Codable, Hashable, Sendable {
    nonisolated enum Status: String, Codable, Hashable, Sendable {
        case pending
        case approved
        case rejected
        case rehearsed
        case cancelled
    }

    var reviewId: String
    var digest: String
    var status: Status
    var requester: String
    var decider: String?
    var operationId: String?
    var updatedAt: String
}

nonisolated enum NornLaunchReviewStatusLookup: Hashable, Sendable {
    case missing
    case receipt(NornLaunchReviewReceipt)

    var receipt: NornLaunchReviewReceipt? {
        guard case let .receipt(receipt) = self else { return nil }
        return receipt
    }
}

nonisolated struct NornLaunchRehearsal: Codable, Hashable, Sendable {
    nonisolated enum Mode: String, Codable, Hashable, Sendable {
        case healthy
        case failedCanary = "failed-canary"
        case failedRoute = "failed-route"
        case stale
        case interrupted
    }

    nonisolated enum Status: String, Codable, Hashable, Sendable {
        case verified
        case rolledBack = "rolled-back"
        case blocked
        case interrupted
    }

    nonisolated struct Observation: Codable, Hashable, Sendable, Identifiable {
        nonisolated enum Signal: String, Codable, Hashable, Sendable {
            case route
            case canary
        }

        nonisolated enum Result: String, Codable, Hashable, Sendable {
            case pass
            case fail
        }

        var name: String
        var revision: String
        var signal: Signal
        var result: Result
        var observedAt: String

        var id: String { "\(name):\(revision):\(signal.rawValue):\(observedAt)" }
    }

    var reviewId: String
    var operationId: String
    var revision: String
    var mode: Mode
    var status: Status
    var activeRevision: String
    var observations: [Observation]
    var verification: NornLaunchAssessment
    var events: [String]
    var updatedAt: String
}

nonisolated enum NornRehearsalLookup: Sendable {
    case missing
    case found(NornLaunchRehearsal)
}
