//
//  InsightsView.swift
//  MBTALive
//
//  On-time performance and recent delays for the user's own commute line(s),
//  backed by the platform's insights-api and charted with Swift Charts.
//
//  Commute-gated by design: no saved commute -> a friendly invite to add one;
//  commute set -> only that line's insights. The view never surfaces raw
//  errors or internal/plumbing states.
//

import Charts
import SwiftUI

struct InsightsView: View {
    @StateObject private var viewModel = InsightsViewModel()

    var body: some View {
        NavigationStack {
            Group {
                switch viewModel.phase {
                case .loading:
                    ProgressView("Loading insights…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                case .noCommute:
                    InsightsMessage(
                        icon: "clock.arrow.2.circlepath",
                        title: "Add a commute to unlock insights",
                        message: "Set up at least one commute and MBTALive will track how your line is really performing — on-time rates and recent delays, just for you."
                    )

                case .empty:
                    InsightsMessage(
                        icon: "chart.bar.xaxis",
                        title: "Nothing to show yet",
                        message: "There isn't enough recent data for your line yet. Check back soon."
                    )

                case .unavailable:
                    InsightsMessage(
                        icon: "chart.bar.xaxis",
                        title: "Insights aren't ready right now",
                        message: "Pull down to refresh."
                    )

                case .ready:
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            if let updated = viewModel.lastUpdated {
                                Text("Updated \(updated.formatted(.relative(presentation: .named)))")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                    .padding(.horizontal)
                            }

                            ForEach(viewModel.performance) { route in
                                LineInsightSection(
                                    route: route,
                                    delays: viewModel.recentDelays[route.routeId] ?? [],
                                    summary: viewModel.summaries[route.routeId]
                                )
                            }
                        }
                        .padding(.vertical)
                    }
                    .navigationDestination(for: String.self) { routeId in
                        RouteDelayDetailView(routeId: routeId, viewModel: viewModel)
                    }
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Insights")
            .refreshable { await viewModel.load() }
        }
        .task { await viewModel.load() }
    }
}

// MARK: - Per-line insight section

private struct LineInsightSection: View {
    let route: RoutePerformance
    let delays: [PlatformDelayEvent]
    let summary: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(MBTAColors.displayName(for: route.routeId))
                .font(.footnote)
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)
                .padding(.horizontal)

            if let summary {
                SummaryCard(text: summary)
            }

            NavigationLink(value: route.routeId) {
                RoutePerformanceCard(performance: route)
            }
            .buttonStyle(.plain)

            if delays.isEmpty {
                OnTimeNote()
            } else {
                DelayChart(events: delays)
                    .padding(.horizontal)
            }
        }
    }
}

private struct SummaryCard: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "sparkles")
                .font(.subheadline)
                .foregroundStyle(MBTAColors.color(for: "green"))
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(MBTAColors.color(for: "green").opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal)
    }
}

private struct OnTimeNote: View {
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Text("No delays on this line lately")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(14)
        .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal)
    }
}

// MARK: - Route row card

private struct RoutePerformanceCard: View {
    let performance: RoutePerformance

    var body: some View {
        HStack(spacing: 12) {
            Text(MBTAColors.displayName(for: performance.routeId))
                .routeBadge(performance.routeId, size: .medium)

            VStack(alignment: .leading, spacing: 5) {
                Text(MBTAColors.displayName(for: performance.routeId))
                    .font(.headline)
                    .foregroundStyle(.primary)
                ProgressView(value: performance.onTimePct)
                    .tint(MBTAColors.color(for: performance.routeId))
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 1) {
                Text("\(Int((performance.onTimePct * 100).rounded()))%")
                    .font(.title3)
                    .fontWeight(.bold)
                    .foregroundStyle(color(for: performance.onTimePct))
                Text("on time")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(14)
        .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal)
    }

    private func color(for pct: Double) -> Color {
        switch pct {
        case 0.9...: return .green
        case 0.75..<0.9: return .orange
        default: return .red
        }
    }
}

// MARK: - Charts

private struct DelayChart: View {
    let events: [PlatformDelayEvent]

    var body: some View {
        Chart(events) { event in
            BarMark(
                x: .value("When", event.time),
                y: .value("Delay (min)", event.delayMinutes)
            )
            .foregroundStyle(event.severity == "major" ? Color.red : Color.orange)
            .cornerRadius(4)
        }
        .chartYAxis { AxisMarks(position: .leading) }
        .frame(height: 150)
        .padding(16)
        .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 16))
    }
}

// MARK: - Route delay detail

private struct RouteDelayDetailView: View {
    let routeId: String
    @ObservedObject var viewModel: InsightsViewModel

    var body: some View {
        Group {
            let events = viewModel.recentDelays[routeId]
            if let events, !events.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        Text("Recent delays")
                            .font(.footnote)
                            .fontWeight(.semibold)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal)

                        DelayChart(events: events)
                            .padding(.horizontal)

                        ForEach(events) { event in
                            DelayEventRow(event: event)
                        }
                    }
                    .padding(.vertical)
                }
                .background(Color(.systemGroupedBackground))
            } else if events != nil {
                InsightsMessage(
                    icon: "checkmark.circle",
                    title: "No recent delays",
                    message: "This line has been running on time lately."
                )
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(MBTAColors.displayName(for: routeId))
        .navigationBarTitleDisplayMode(.inline)
        .task { await viewModel.loadRecentDelays(for: routeId) }
    }
}

private struct DelayEventRow: View {
    let event: PlatformDelayEvent

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(event.delayMinutes) min delay")
                    .font(.headline)
                Text(event.time, style: .relative)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(event.severity.capitalized)
                .font(.caption)
                .fontWeight(.medium)
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(event.severity == "major" ? Color.red : Color.orange)
                .clipShape(Capsule())
        }
        .padding(14)
        .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal)
    }
}

// MARK: - Shared empty/message state

private struct InsightsMessage: View {
    let icon: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: icon)
                .font(.system(size: 52))
                .foregroundStyle(MBTAColors.color(for: "green").opacity(0.9))

            Text(title)
                .font(.title3)
                .fontWeight(.semibold)
                .multilineTextAlignment(.center)

            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }
}

#Preview {
    InsightsView()
}
