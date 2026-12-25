import SwiftUI

enum LaunchAttention: String, Equatable {
    case pendingApproval
    case interrupted
    case blocked
    case rolledBack
    case unavailable

    init?(review: NornLaunchSummary) {
        if review.status.lowercased() == "pending" {
            self = .pendingApproval
            return
        }

        switch review.rehearsalStatus?.lowercased() {
        case "interrupted": self = .interrupted
        case "blocked": self = .blocked
        case "rolled-back": self = .rolledBack
        default:
            guard review.status.lowercased() == "unavailable" else { return nil }
            self = .unavailable
        }
    }

    var nextAction: String {
        switch self {
        case .pendingApproval: "Await reviewer approval."
        case .interrupted: "Check saved events, then retry the local simulation."
        case .blocked: "Resolve the blocking finding, then rehearse again."
        case .rolledBack: "Inspect the failed check before another simulation."
        case .unavailable: "Refresh or reopen the review to load rehearsal details."
        }
    }
}

struct LaunchHistoryView: View {
    let reviews: [NornLaunchSummary]
    let inbox: [NornLaunchSummary]
    let selectedAppName: String?
    let canReviewInbox: Bool
    let isRefreshing: Bool
    let errorMessage: String?
    var onRefresh: () -> Void = {}
    var onOpenReview: (NornLaunchSummary, Bool) -> Void = { _, _ in }

    private enum Collection: String, CaseIterable, Identifiable {
        case history = "My reviews"
        case inbox = "Reviewer inbox"

        var id: Self { self }
    }

    private enum Scope: String, CaseIterable, Identifiable {
        case all = "All apps"
        case selected = "Selected app"

        var id: Self { self }
    }

    @State private var collection: Collection = .history
    @State private var scope: Scope = .all
    @State private var needsAttentionOnly = false
    @State private var isExpanded = true

    private var isInbox: Bool { collection == .inbox && canReviewInbox }
    private var source: [NornLaunchSummary] { isInbox ? inbox : reviews }
    private var filteredReviews: [NornLaunchSummary] {
        source.filter { review in
            (scope != .selected || selectedAppName == nil || review.app == selectedAppName)
                && (!needsAttentionOnly || LaunchAttention(review: review) != nil)
        }
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 8) {
                controls

                Label("Saved API simulation history and past observations — not live health.", systemImage: "clock.arrow.circlepath")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if filteredReviews.isEmpty {
                    Text(emptyMessage)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 4)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(filteredReviews, id: \.reviewId) { review in
                                Button { onOpenReview(review, isInbox) } label: {
                                    LaunchHistoryRow(review: review, isInbox: isInbox)
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("launch-review.\(review.reviewId)")
                                if review.reviewId != filteredReviews.last?.reviewId { Divider() }
                            }
                        }
                    }
                    .frame(maxHeight: 220)
                }
            }
            .padding(.top, 8)
        } label: {
            HStack {
                Label("Launch Reviews", systemImage: "checklist.checked")
                    .font(.headline)
                Spacer()
                if isRefreshing { ProgressView().controlSize(.small) }
                Text("\(source.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.45))
        .onChange(of: canReviewInbox) { _, canReview in
            if !canReview { collection = .history }
        }
        .onChange(of: selectedAppName) { _, selected in
            if selected == nil { scope = .all }
        }
    }

    @ViewBuilder
    private var controls: some View {
        VStack(alignment: .leading, spacing: 6) {
            if canReviewInbox {
                Picker("Review collection", selection: $collection) {
                    ForEach(Collection.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("launch-reviews.collection")
            }

            HStack(spacing: 6) {
                Picker("App filter", selection: $scope) {
                    Text(Scope.all.rawValue).tag(Scope.all)
                    if selectedAppName != nil { Text(Scope.selected.rawValue).tag(Scope.selected) }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .accessibilityIdentifier("launch-reviews.scope")

                Toggle("Needs attention", isOn: $needsAttentionOnly)
                    .toggleStyle(.button)
                    .controlSize(.small)
                    .accessibilityIdentifier("launch-reviews.attention")

                Spacer(minLength: 0)
                Button("Refresh", systemImage: "arrow.clockwise", action: onRefresh)
                    .labelStyle(.iconOnly)
                    .disabled(isRefreshing)
                    .help("Refresh launch reviews")
            }
        }
    }

    private var emptyMessage: String {
        if needsAttentionOnly { return "No reviews need attention in this view." }
        if scope == .selected, let selectedAppName {
            return isInbox
                ? "No pending reviews for \(selectedAppName)."
                : "No saved reviews for \(selectedAppName)."
        }
        return isInbox ? "No pending reviews from other operators." : "No saved launch reviews."
    }
}

private struct LaunchHistoryRow: View {
    let review: NornLaunchSummary
    let isInbox: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(review.app).fontWeight(.medium)
                Text(review.status.capitalized)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(statusColor)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            Text(metadata)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let attention = LaunchAttention(review: review) {
                Label(attention.nextAction, systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text(revisionComparison)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if review.activeRevision != nil {
                Label("Local simulation", systemImage: "clock")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .contentShape(Rectangle())
        .padding(.vertical, 7)
    }

    private var metadata: String {
        var parts = [review.environment]
        if isInbox, review.requester != nil { parts.append("From requester") }
        if let updatedAt = review.updatedAt { parts.append("Updated \(updatedAt)") }
        return parts.joined(separator: " · ")
    }

    private var revisionComparison: String {
        var parts = ["Requested \(review.revision.prefix(10))"]
        parts.append(review.activeRevision.map { "Active \($0.prefix(10))" } ?? "Active unavailable")
        if let rehearsalStatus = review.rehearsalStatus {
            parts.append(rehearsalStatus.replacingOccurrences(of: "-", with: " "))
        }
        if let observedAt = review.observedAt { parts.append("Observed \(observedAt)") }
        return parts.joined(separator: " · ")
    }

    private var statusColor: Color {
        if let attention = LaunchAttention(review: review) {
            return attention == .pendingApproval ? .orange : .red
        }
        switch review.status.lowercased() {
        case "approved", "rehearsed": return .green
        case "rejected", "cancelled": return .red
        default: return .secondary
        }
    }
}
