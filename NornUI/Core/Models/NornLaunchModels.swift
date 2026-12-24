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
}
