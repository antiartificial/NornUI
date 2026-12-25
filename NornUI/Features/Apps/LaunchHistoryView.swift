import SwiftUI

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
    @State private var isExpanded = true

    private var isInbox: Bool { collection == .inbox && canReviewInbox }
    private var source: [NornLaunchSummary] { isInbox ? inbox : reviews }
    private var filteredReviews: [NornLaunchSummary] {
        guard scope == .selected, let selectedAppName else { return source }
        return source.filter { $0.app == selectedAppName }
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 8) {
                controls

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
        HStack(spacing: 8) {
            if canReviewInbox {
                Picker("Review collection", selection: $collection) {
                    ForEach(Collection.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("launch-reviews.collection")
            }

            Picker("App filter", selection: $scope) {
                Text(Scope.all.rawValue).tag(Scope.all)
                if selectedAppName != nil { Text(Scope.selected.rawValue).tag(Scope.selected) }
            }
            .labelsHidden()
            .frame(maxWidth: 150)
            .accessibilityIdentifier("launch-reviews.scope")

            Spacer()
            Button("Refresh", systemImage: "arrow.clockwise", action: onRefresh)
                .labelStyle(.iconOnly)
                .disabled(isRefreshing)
                .help("Refresh launch reviews")
        }
    }

    private var emptyMessage: String {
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

            HStack(spacing: 8) {
                Text(review.environment)
                Text(String(review.revision.prefix(10))).font(.system(.caption, design: .monospaced))
                if isInbox, let requester = review.requester { Text("From \(requester)") }
                if let operationID = review.operationId { Text("Operation \(operationID.prefix(10))") }
                if let updatedAt = review.updatedAt { Text(updatedAt) }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)

            if review.rehearsalStatus != nil || review.activeRevision != nil || review.observedAt != nil {
                HStack(spacing: 7) {
                    Label("Simulation only", systemImage: "desktopcomputer")
                    if let rehearsalStatus = review.rehearsalStatus { Text(rehearsalStatus) }
                    if let activeRevision = review.activeRevision {
                        Text("Active \(activeRevision.prefix(10))").font(.system(.caption, design: .monospaced))
                    }
                    if let observedAt = review.observedAt { Text(observedAt) }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
        }
        .contentShape(Rectangle())
        .padding(.vertical, 7)
    }

    private var statusColor: Color {
        switch review.status.lowercased() {
        case "approved", "rehearsed": return .green
        case "pending": return .orange
        case "rejected", "cancelled": return .red
        default: return .secondary
        }
    }
}
