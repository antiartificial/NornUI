import SwiftUI

struct FleetControllerPollView: View {
    let authority: String
    let load: () async throws -> NornFleetControllerPoll
    @State private var report: NornFleetControllerPoll?
    @State private var unavailable = false
    @State private var loading = true

    var body: some View {
        GroupBox("Lifecycle controller polling") {
            VStack(alignment: .leading) {
                if unavailable {
                    Text("Controller polling evidence could not be refreshed. Current status is unknown.")
                } else if loading {
                    Text("Checking controller polling evidence…")
                } else if let report, let sweep = report.report {
                    Text("At \(sweep.recordedAt), the authority recorded a controller report: sweep \(sweep.status == "poll_completed" ? "completed" : "failed"). The sweep time is not recorded. At readback, report age was \(report.recency.replacingOccurrences(of: "_", with: " ")). This is one historical controller report; service liveness and executor readiness are not established.")
                } else {
                    Text("No controller polling report has been recorded.")
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: authority) {
            report = nil; unavailable = false; loading = true
            while !Task.isCancelled {
                do {
                    let current = try await load()
                    guard !Task.isCancelled else { return }
                    report = current; unavailable = false; loading = false
                } catch {
                    guard !Task.isCancelled else { return }
                    unavailable = true; loading = false
                }
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
            }
        }
    }
}

struct FleetDraftRevisionPollView: View {
    let authority: String
    let load: () async throws -> NornFleetDraftRevisionPoll
    @State private var report: NornFleetDraftRevisionPoll?
    @State private var unavailable = false
    @State private var loading = true

    var body: some View {
        GroupBox("Draft revision verifier polling") {
            VStack(alignment: .leading) {
                if unavailable {
                    Text("Revision polling evidence could not be refreshed. Current status is unknown.")
                } else if loading {
                    Text("Checking revision polling evidence…")
                } else if let report, let sweep = report.report {
                    let detail = sweep.status == "poll_completed" ? "a full scan completed with no unconfirmed items" : sweep.status == "poll_incomplete" ? "the scan was partial or items were unconfirmed" : "the scan failed"
                    Text("At \(sweep.recordedAt), the authority recorded a revision poll report: \(detail). The scan time is not recorded. At readback, report age was \(report.recency.replacingOccurrences(of: "_", with: " ")). This historical report does not establish current verifier liveness or readiness, and does not authorize a plan, apply, or fence release.")
                } else {
                    Text("No draft revision polling report has been recorded.")
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: authority) {
            report = nil; unavailable = false; loading = true
            while !Task.isCancelled {
                do {
                    let current = try await load()
                    guard !Task.isCancelled else { return }
                    report = current; unavailable = false; loading = false
                } catch {
                    guard !Task.isCancelled else { return }
                    unavailable = true; loading = false
                }
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
            }
        }
    }
}
