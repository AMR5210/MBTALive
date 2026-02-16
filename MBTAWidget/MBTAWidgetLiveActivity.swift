//
//  MBTAWidgetLiveActivity.swift
//  MBTAWidget
//
//  Created by Akshay M R on 11/21/25.
//

import ActivityKit
import WidgetKit
import SwiftUI

// MBTALiveActivityAttributes is defined in SharedDataManager.swift (shared between targets)

// MARK: - Live Activity Widget

struct MBTAWidgetLiveActivity: Widget {
    
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MBTALiveActivityAttributes.self) { context in
            
            // ── Lock Screen / Notification Banner ──────────────────────────
            LockScreenLiveActivityView(context: context)
                .activityBackgroundTint(MBTAColors.color(for: context.attributes.routeId).opacity(0.15))
                .activitySystemActionForegroundColor(.white)
            
        } dynamicIsland: { context in
            
            DynamicIsland {
                // ── Expanded (long press) ───────────────────────────────────
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 8) {
                        Text(laLineCode(context.attributes))
                            .routeBadge(context.attributes.routeId, size: .small)

                        Text(context.attributes.stopName)
                            .font(.caption)
                            .fontWeight(.medium)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    .padding(.leading, 4)
                }

                DynamicIslandExpandedRegion(.trailing) {
                    if let next = context.state.nextArrival {
                        VStack(alignment: .trailing, spacing: 2) {
                            if next.minutesUntil == 0 {
                                Text("NOW")
                                    .font(.system(size: 20, weight: .bold, design: .rounded))
                                    .foregroundStyle(.green)
                            } else {
                                HStack(alignment: .firstTextBaseline, spacing: 2) {
                                    Text("\(next.minutesUntil)")
                                        .font(.system(size: 26, weight: .bold, design: .rounded))
                                        .monospacedDigit()
                                    Text("min")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }

                            HStack(spacing: 4) {
                                Circle()
                                    .fill(next.isRealTime ? Color.green : Color.orange)
                                    .frame(width: 5, height: 5)
                                Text(next.isRealTime ? "Live" : "Scheduled")
                                    .font(.caption2)
                                    .fontWeight(.medium)
                                    .foregroundStyle(next.isRealTime ? .green : .orange)
                            }
                        }
                        .padding(.trailing, 4)
                    }
                }

                DynamicIslandExpandedRegion(.bottom) {
                    if context.state.arrivals.isEmpty {
                        Text("No upcoming trains")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 4)
                    } else {
                        let shown = Array(context.state.arrivals.prefix(3))
                        HStack(spacing: 12) {
                            ForEach(Array(shown.enumerated()), id: \.element.arrivalTime) { index, arrival in
                                VStack(spacing: 2) {
                                    HStack(spacing: 3) {
                                        Circle()
                                            .fill(arrival.isRealTime ? Color.green : Color.orange)
                                            .frame(width: 5, height: 5)

                                        if arrival.minutesUntil == 0 {
                                            Text("now")
                                                .font(.system(size: 14, weight: .bold, design: .rounded))
                                                .foregroundStyle(.green)
                                        } else {
                                            Text("\(arrival.minutesUntil) min")
                                                .font(.system(size: 14, weight: .semibold, design: .rounded))
                                                .foregroundStyle(.primary)
                                        }
                                    }

                                    Text(laBottomDetail(arrival, attributes: context.attributes))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity)

                                if index != shown.count - 1 {
                                    Divider()
                                        .frame(height: 28)
                                }
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.top, 4)
                    }
                }
                
            } compactLeading: {
                // ── Compact (small left pill) — line + direction code ────────
                Text(laLineCode(context.attributes))
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundStyle(MBTAColors.color(for: context.attributes.routeId))
                
            } compactTrailing: {
                // ── Compact (small right pill) ──────────────────────────────
                if let next = context.state.nextArrival {
                    if next.minutesUntil == 0 {
                        Text("now")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.green)
                    } else {
                        Text("\(next.minutesUntil)m")
                            .font(.system(size: 12, weight: .bold, design: .rounded))
                            .monospacedDigit()
                    }
                }
                
            } minimal: {
                // ── Minimal (tiny icon only) ────────────────────────────────
                if let next = context.state.nextArrival, next.minutesUntil > 0 {
                    Text("\(next.minutesUntil)")
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .monospacedDigit()
                } else {
                    Image(systemName: "tram.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(MBTAColors.color(for: context.attributes.routeId))
                }
            }
            .keylineTint(MBTAColors.color(for: context.attributes.routeId))
            .widgetURL(URL(string: "mbtalive://arrivals"))
        }
    }
}

// MARK: - Shared Helpers

/// True when the activity was started for one specific direction.
private func laIsFiltered(_ attributes: MBTALiveActivityAttributes) -> Bool {
    !(attributes.filteredDestination ?? "").isEmpty
}

/// Headline direction: the chosen destination when filtered, else the line name
/// (individual departures then carry their own destinations).
private func laDirectionTitle(_ attributes: MBTALiveActivityAttributes) -> String {
    if let dest = attributes.filteredDestination, !dest.isEmpty {
        return "toward \(dest)"
    }
    return attributes.routeName
}

/// Single-letter line indicator for the compact island: the branch letter for
/// Green Line branches (Green-E → "E"), otherwise the line's initial.
private func laLineLetter(_ routeId: String) -> String {
    if routeId.contains("-"), let branch = routeId.split(separator: "-").last?.first {
        return String(branch).uppercased()
    }
    return routeId.prefix(1).uppercased()
}

/// Compact line + direction code for the tight Dynamic Island regions:
/// the line letter plus the destination's initial in parens — e.g. "E (H)"
/// (Green-E toward Heath Street), "E (M)" (toward Medford/Tufts). Falls back
/// to just the line letter when the activity is all-directions.
private func laLineCode(_ attributes: MBTALiveActivityAttributes) -> String {
    let letter = laLineLetter(attributes.routeId)
    if let dest = attributes.filteredDestination?.trimmingCharacters(in: .whitespaces),
       let initial = dest.first {
        return "\(letter) (\(String(initial).uppercased()))"
    }
    return letter
}

/// Per-departure detail line: clock time when the activity is direction-filtered,
/// otherwise the train's own destination (all-directions activities).
private func laBottomDetail(_ arrival: MBTALiveActivityAttributes.ContentState.LiveArrival,
                            attributes: MBTALiveActivityAttributes) -> String {
    if laIsFiltered(attributes) {
        return arrival.arrivalTime.formatted(date: .omitted, time: .shortened)
    }
    return arrival.destination
}

// MARK: - Lock Screen View

/// A compact "departure board": the direction is the headline, the soonest
/// train is the hero countdown with its clock time, and the next two
/// departures follow with live/scheduled dots.
private struct LockScreenLiveActivityView: View {
    let context: ActivityViewContext<MBTALiveActivityAttributes>

    private typealias LiveArrival = MBTALiveActivityAttributes.ContentState.LiveArrival

    private var isFiltered: Bool { laIsFiltered(context.attributes) }
    private var directionTitle: String { laDirectionTitle(context.attributes) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // ── Header: direction + live/scheduled chip ──────────────────
            HStack(spacing: 8) {
                Text(context.attributes.routeId.uppercased())
                    .routeBadge(context.attributes.routeId, size: .small)

                Text(directionTitle)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 6)

                if let next = context.state.nextArrival {
                    liveChip(isRealTime: next.isRealTime)
                }
            }

            // ── Stop (secondary context) ─────────────────────────────────
            Text("at \(context.attributes.stopName)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            // ── Hero countdown + next two departures ─────────────────────
            HStack(alignment: .bottom, spacing: 8) {
                if let next = context.state.nextArrival {
                    VStack(alignment: .leading, spacing: 2) {
                        heroCountdown(next)
                        Text(heroSubtitle(next))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                } else {
                    Text("No upcoming trains")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                let upcoming = Array(context.state.arrivals.dropFirst().prefix(2))
                if !upcoming.isEmpty {
                    VStack(alignment: .trailing, spacing: 3) {
                        Text("then")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                        ForEach(upcoming, id: \.arrivalTime) { arrival in
                            thenRow(arrival)
                        }
                    }
                }
            }
            .padding(.top, 2)

            // ── Footer: freshness ────────────────────────────────────────
            HStack(spacing: 6) {
                Circle()
                    .fill(.secondary)
                    .frame(width: 6, height: 6)
                Text("Updated \(context.state.updatedAt, style: .time)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.top, 2)
        }
        .padding(14)
    }

    // MARK: Pieces

    @ViewBuilder
    private func liveChip(isRealTime: Bool) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(isRealTime ? Color.green : Color.orange)
                .frame(width: 6, height: 6)
            Text(isRealTime ? "Live" : "Scheduled")
                .font(.caption2)
                .fontWeight(.medium)
                .foregroundStyle(isRealTime ? .green : .orange)
        }
    }

    @ViewBuilder
    private func heroCountdown(_ arrival: LiveArrival) -> some View {
        if arrival.minutesUntil == 0 {
            Text("NOW")
                .font(.system(size: 30, weight: .bold, design: .rounded))
                .foregroundStyle(.green)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text("\(arrival.minutesUntil)")
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    .foregroundStyle(.primary)
                    .monospacedDigit()
                Text("min")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Clock time when filtered; destination + clock time when all-directions.
    private func heroSubtitle(_ arrival: LiveArrival) -> String {
        let clock = arrival.arrivalTime.formatted(date: .omitted, time: .shortened)
        return isFiltered ? "arrives \(clock)" : "toward \(arrival.destination) · \(clock)"
    }

    @ViewBuilder
    private func thenRow(_ arrival: LiveArrival) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(arrival.isRealTime ? Color.green : Color.orange)
                .frame(width: 5, height: 5)

            if arrival.minutesUntil == 0 {
                Text("now")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(.green)
            } else {
                Text("\(arrival.minutesUntil) min")
                    .font(.system(size: 13, weight: .medium, design: .rounded))
                    .foregroundStyle(.primary)
                    .monospacedDigit()
            }

            Text(thenDetail(arrival))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    /// Clock time when filtered; destination when all-directions.
    private func thenDetail(_ arrival: LiveArrival) -> String {
        if isFiltered {
            return "· " + arrival.arrivalTime.formatted(date: .omitted, time: .shortened)
        }
        return "· " + arrival.destination
    }
}

// MARK: - Preview

#Preview("Lock Screen", as: .content, using: MBTALiveActivityAttributes(
    routeId: "green-c",
    routeName: "Green Line C",
    stopName: "Government Center",
    filteredDestination: nil
)) {
    MBTAWidgetLiveActivity()
} contentStates: {
    MBTALiveActivityAttributes.ContentState(
        arrivals: [
            .init(destination: "Cleveland Circle", minutesUntil: 4, arrivalTime: Date().addingTimeInterval(240), isRealTime: true),
            .init(destination: "Cleveland Circle", minutesUntil: 12, arrivalTime: Date().addingTimeInterval(720), isRealTime: false),
            .init(destination: "Cleveland Circle", minutesUntil: 20, arrivalTime: Date().addingTimeInterval(1200), isRealTime: false)
        ],
        updatedAt: Date()
    )
}

#Preview("Dynamic Island Expanded", as: .dynamicIsland(.expanded), using: MBTALiveActivityAttributes(
    routeId: "Red",
    routeName: "Red Line",
    stopName: "Downtown Crossing",
    filteredDestination: "Ashmont"
)) {
    MBTAWidgetLiveActivity()
} contentStates: {
    MBTALiveActivityAttributes.ContentState(
        arrivals: [
            .init(destination: "Ashmont", minutesUntil: 2, arrivalTime: Date().addingTimeInterval(120), isRealTime: true),
            .init(destination: "Braintree", minutesUntil: 8, arrivalTime: Date().addingTimeInterval(480), isRealTime: true),
            .init(destination: "Ashmont", minutesUntil: 14, arrivalTime: Date().addingTimeInterval(840), isRealTime: false)
        ],
        updatedAt: Date()
    )
}
