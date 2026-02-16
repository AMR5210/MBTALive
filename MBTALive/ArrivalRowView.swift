//
//  ArrivalRowView.swift
//  MBTALive
//
//  Created by Akshay M R on 11/19/25.
//

import SwiftUI

// MARK: - Grouped Arrivals List
// Called from ContentView instead of iterating raw arrivals directly.

struct GroupedArrivalsView: View {
    let arrivals: [TrainArrival]

    /// Groups arrivals by destination, preserving chronological order of first arrival per group.
    private var groups: [DestinationGroup] {
        var seen: [String: DestinationGroup] = [:]
        var order: [String] = []

        for arrival in arrivals {
            let key = "\(arrival.routeId)|\(arrival.destination)"
            if seen[key] == nil {
                seen[key] = DestinationGroup(routeId: arrival.routeId, destination: arrival.destination, arrivals: [])
                order.append(key)
            }
            seen[key]!.arrivals.append(arrival)
        }

        return order.compactMap { seen[$0] }
    }

    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(groups) { group in
                DestinationGroupRow(group: group)

                if group.id != groups.last?.id {
                    Divider()
                        .padding(.leading, 16)
                }
            }
        }
        .background(Color(.systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .padding(.horizontal)
        .padding(.bottom, 20)
    }
}

// MARK: - Data Model

struct DestinationGroup: Identifiable {
    let routeId: String
    let destination: String
    var arrivals: [TrainArrival]

    var id: String { "\(routeId)|\(destination)" }

    /// Next arrival (always shown)
    var next: TrainArrival? { arrivals.first }

    /// Up to 2 subsequent times shown inline — only if under 2 hours (otherwise useless)
    var upcomingMinutes: [Int] {
        arrivals.dropFirst().prefix(2)
            .map { $0.minutesUntilArrival }
            .filter { $0 < 120 }
    }
}

// MARK: - Destination Group Row

struct DestinationGroupRow: View {
    let group: DestinationGroup

    @State private var isExpanded = false
    @State private var showAll = false

    private var routeColor: Color { MBTAColors.color(for: group.routeId) }

    var body: some View {
        VStack(spacing: 0) {
            // ── Collapsed header (always visible) ────────────────────────
            Button(action: {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                    isExpanded.toggle()
                    if !isExpanded { showAll = false }
                }
            }) {
                HStack(spacing: 14) {
                    // Route line bullet — circular roundel with a subtle gradient
                    // and a soft colored shadow, so it reads as a premium chip.
                    ZStack {
                        Circle()
                            .fill(routeColor.gradient)
                        Text(group.routeId.prefix(1).uppercased())
                            .font(.system(size: 17, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                    }
                    .frame(width: 40, height: 40)
                    .shadow(color: routeColor.opacity(0.35), radius: 4, y: 2)

                    // Destination name + subtitle
                    VStack(alignment: .leading, spacing: 4) {
                        Text(group.destination)
                            .font(.headline)
                            .foregroundStyle(.primary)

                        // Live/Scheduled + clock time for the next train
                        if let next = group.next {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(next.isRealTime ? Color.green : Color.orange)
                                    .frame(width: 5, height: 5)
                                Text(next.isRealTime ? "Live" : "Scheduled")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(next.isRealTime ? .green : .orange)
                                Text("·")
                                    .font(.caption)
                                    .foregroundStyle(.quaternary)
                                Text(next.arrivalTime, style: .time)
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    // ── Inline times: "3 · 12 · 25 min" ─────────────────
                    HStack(alignment: .lastTextBaseline, spacing: 0) {
                        if let next = group.next {
                            minuteText(
                                minutes: next.minutesUntilArrival,
                                isFirst: true
                            )
                        }

                        ForEach(Array(group.upcomingMinutes.enumerated()), id: \.offset) { _, mins in
                            Text(" · ")
                                .font(.system(size: 13))
                                .foregroundStyle(.quaternary)
                            minuteText(minutes: mins, isFirst: false)
                        }

                        if group.arrivals.count > 1 || (group.next?.minutesUntilArrival ?? 0) > 0 {
                            Text(" min")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .monospacedDigit()
                    .fixedSize(horizontal: true, vertical: false)  // prevents number wrapping
                    .lineLimit(1)

                    // Expand chevron
                    Image(systemName: "chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                        .padding(.leading, 4)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
            .buttonStyle(.plain)

            // ── Expanded: individual trains (max 3, then "Show full schedule") ──
            if isExpanded {
                let visibleArrivals = showAll ? group.arrivals : Array(group.arrivals.prefix(3))

                VStack(spacing: 0) {
                    Divider()
                        .padding(.leading, 70)

                    ForEach(visibleArrivals) { arrival in
                        ExpandedArrivalRow(arrival: arrival)

                        if arrival.id != visibleArrivals.last?.id {
                            Divider()
                                .padding(.leading, 70)
                        }
                    }

                    // Reveal the rest only on demand — keeps the group compact.
                    if !showAll && group.arrivals.count > 3 {
                        Divider()
                            .padding(.leading, 70)

                        Button(action: {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                                showAll = true
                            }
                        }) {
                            HStack(spacing: 6) {
                                Text("Show full schedule")
                                    .font(.system(size: 13, weight: .semibold))
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundStyle(routeColor)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    @ViewBuilder
    private func minuteText(minutes: Int, isFirst: Bool) -> some View {
        if minutes == 0 {
            Text("Now")
                .font(.system(size: isFirst ? 24 : 16, weight: isFirst ? .bold : .regular, design: .rounded))
                .foregroundStyle(.green)
        } else if minutes > 59 {
            // Use h/m notation for long waits — never wraps
            let h = minutes / 60
            let m = minutes % 60
            Text(m > 0 ? "\(h)h \(m)m" : "\(h)h")
                .font(.system(size: isFirst ? 19 : 13, weight: isFirst ? .bold : .regular, design: .rounded))
                .foregroundStyle(isFirst ? .primary : .secondary)
                .fixedSize()
        } else {
            Text("\(minutes)")
                .font(.system(size: isFirst ? 26 : 16, weight: isFirst ? .bold : .regular, design: .rounded))
                .foregroundStyle(isFirst ? .primary : .secondary)
                .fixedSize()
        }
    }
}

// MARK: - Expanded Individual Row

/// Shown inside the expanded group — one row per train with full detail.
private struct ExpandedArrivalRow: View {
    let arrival: TrainArrival

    var body: some View {
        HStack(spacing: 14) {
            // Indent to align under group content (badge width)
            Color.clear.frame(width: 40)

            // Minutes
            Group {
                if arrival.minutesUntilArrival == 0 {
                    Text("Now")
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                        .foregroundStyle(.green)
                } else {
                    HStack(alignment: .lastTextBaseline, spacing: 2) {
                        Text(arrival.formattedTime)
                            .font(.system(size: 18, weight: .semibold, design: .rounded))
                            .foregroundStyle(.primary)
                            .monospacedDigit()
                            .fixedSize()
                    }
                }
            }
            .frame(width: 70, alignment: .leading)

            // Clock time — spelled out so it reads as an arrival time, not a duration
            (Text("arrives at ") + Text(arrival.arrivalTime, style: .time))
                .font(.system(size: 14))
                .foregroundStyle(.secondary)

            Spacer()

            // Live / Scheduled badge
            HStack(spacing: 3) {
                Circle()
                    .fill(arrival.isRealTime ? Color.green : Color.orange)
                    .frame(width: 5, height: 5)
                Text(arrival.isRealTime ? "Live" : "Scheduled")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(arrival.isRealTime ? .green : .orange)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(.systemGroupedBackground).opacity(0.5))
    }
}

// MARK: - Legacy single-row view (kept for widget/preview compatibility)

struct ArrivalRowView: View {
    let arrival: TrainArrival

    var body: some View {
        HStack(spacing: 14) {
            VStack(spacing: 2) {
                if arrival.minutesUntilArrival == 0 {
                    Text("NOW")
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                        .foregroundStyle(.green)
                } else if arrival.minutesUntilArrival > 59 {
                    Text(arrival.formattedTime)
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundStyle(.primary)
                } else {
                    Text("\(arrival.minutesUntilArrival)")
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .foregroundStyle(.primary)
                    Text("min")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 56)

            RoundedRectangle(cornerRadius: 2)
                .fill(MBTAColors.color(for: arrival.routeId))
                .frame(width: 4, height: 40)

            VStack(alignment: .leading, spacing: 4) {
                Text(arrival.destination)
                    .font(.subheadline)
                    .fontWeight(.semibold)

                HStack(spacing: 6) {
                    HStack(spacing: 3) {
                        Circle()
                            .fill(arrival.isRealTime ? Color.green : Color.orange)
                            .frame(width: 5, height: 5)
                        Text(arrival.isRealTime ? "Live" : "Scheduled")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(arrival.isRealTime ? .green : .orange)
                    }
                    Text("·")
                        .font(.caption2)
                        .foregroundStyle(.quaternary)
                    Text(arrival.arrivalTime, style: .time)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Text(arrival.routeId.uppercased())
                .routeBadge(arrival.routeId, size: .small)
        }
        .padding(.vertical, 12)
    }
}
