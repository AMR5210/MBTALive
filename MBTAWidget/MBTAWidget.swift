//
//  MBTAWidget.swift
//  MBTAWidget
//
//  Created by Akshay M R on 11/21/25.
//

import WidgetKit
import SwiftUI
import AppIntents

// MARK: - Helper Extensions

extension Date {
    func widgetTimeAgo() -> String {
        let seconds = Date().timeIntervalSince(self)
        let minutes = Int(seconds / 60)
        let hours = Int(seconds / 3600)
        
        if seconds < 60 {
            return "just now"
        } else if minutes < 60 {
            return "\(minutes)m ago"
        } else if hours == 1 {
            return "1h ago"
        } else {
            return "\(hours)h ago"
        }
    }
}

// MARK: - Widget Time Formatting Helper

/// Format minutes for display: "5" for under 60, "1h 18m" for over 60
func widgetFormattedMinutes(_ minutes: Int) -> String {
    if minutes > 59 {
        let h = minutes / 60
        let m = minutes % 60
        return m > 0 ? "\(h)h \(m)m" : "\(h)h"
    }
    return "\(minutes)"
}

// MARK: - Timeline Entry

struct MBTAWidgetEntry: TimelineEntry {
    let date: Date
    let widgetData: WidgetData?
    let commuteData: CommuteWidgetData?
    let isRefreshing: Bool
    /// The configured direction filter, shown as a subtitle in the widget
    let directionFilter: String?  // nil = show all directions
}

// MARK: - Timeline Provider

struct MBTAWidgetProvider: AppIntentTimelineProvider {
    
    // MARK: Placeholder — shown while loading
    func placeholder(in context: Context) -> MBTAWidgetEntry {
        MBTAWidgetEntry(
            date: Date(),
            widgetData: placeholderData(),
            commuteData: nil,
            isRefreshing: false,
            directionFilter: nil
        )
    }
    
    // MARK: Snapshot — shown in the widget gallery picker
    func snapshot(for configuration: FavoriteStopIntent, in context: Context) async -> MBTAWidgetEntry {
        MBTAWidgetEntry(
            date: Date(),
            widgetData: SharedDataManager.shared.getWidgetData(),
            commuteData: SharedDataManager.shared.getCommuteData(),
            isRefreshing: false,
            directionFilter: configuration.direction
        )
    }
    
    // MARK: Timeline — the real data fetch
    func timeline(for configuration: FavoriteStopIntent, in context: Context) async -> Timeline<MBTAWidgetEntry> {
        let directionFilter = configuration.direction
        let commuteData = SharedDataManager.shared.getCommuteData()
        let now = Date()
        
        // If a favorite is configured, fetch arrivals for it directly
        if let fav = configuration.favorite {
            // Read cached data as immediate content + fallback
            let cachedData = SharedDataManager.shared.getWidgetData()
            
            // Entry 1: show cached data immediately with spinning indicator
            let spinningEntry = MBTAWidgetEntry(
                date: now,
                widgetData: cachedData,
                commuteData: commuteData,
                isRefreshing: true,
                directionFilter: directionFilter
            )

            // Fetch fresh data from MBTA API
            let freshData = await fetchWidgetData(
                stopId: fav.stopId,
                routeId: fav.routeId,
                stopName: fav.stopName,
                routeName: fav.routeName,
                directionFilter: directionFilter
            )
            
            // Use live data if available, otherwise fall back to cached data
            let resolvedData = freshData ?? cachedData

            // Entry 2: shown 1 second later with best available data, no spinner
            let freshEntry = MBTAWidgetEntry(
                date: now.addingTimeInterval(1),
                widgetData: resolvedData,
                commuteData: commuteData,
                isRefreshing: false,
                directionFilter: directionFilter
            )
            
            // Persist live data so other widgets and future fallbacks benefit
            if let freshData {
                SharedDataManager.shared.saveWidgetData(freshData)
            }
            
            // Auto-refresh every 2 minutes for fresh data
            let nextUpdate = Calendar.current.date(byAdding: .minute, value: 2, to: now)!
            return Timeline(entries: [spinningEntry, freshEntry], policy: .after(nextUpdate))
        }
        
        // No favorite configured — fall back to the main app’s last saved data
        let entry = MBTAWidgetEntry(
            date: Date(),
            widgetData: SharedDataManager.shared.getWidgetData(),
            commuteData: commuteData,
            isRefreshing: SharedDataManager.shared.isRefreshing(),
            directionFilter: nil
        )
        // Auto-refresh every 2 minutes even for non-configured widgets
        let nextUpdate = Calendar.current.date(byAdding: .minute, value: 2, to: now)!
        return Timeline(entries: [entry], policy: .after(nextUpdate))
    }
    
    // MARK: - Private Helpers
    
    /// Fetch arrivals from MBTA API, filter by direction, and package into WidgetData.
    /// Uses a direct URLSession call — the widget extension cannot access MBTAService
    /// which lives in the main app target.
    private func fetchWidgetData(
        stopId: String,
        routeId: String,
        stopName: String,
        routeName: String,
        directionFilter: String?
    ) async -> WidgetData? {
        do {
            var arrivals = try await fetchArrivalsForWidget(stopId: stopId, routeId: routeId)
            
            if let direction = directionFilter {
                arrivals = arrivals.filter { $0.destination == direction }
            }
            
            let widgetArrivals = arrivals.prefix(3).map { arrival in
                WidgetData.WidgetArrival(
                    destination: arrival.destination,
                    arrivalTime: arrival.arrivalTime,
                    minutesUntil: max(0, Int(arrival.arrivalTime.timeIntervalSinceNow / 60))
                )
            }
            
            return WidgetData(
                routeId: routeId,
                routeName: routeName,
                stopName: stopName,
                arrivals: Array(widgetArrivals),
                timestamp: Date()
            )
        } catch {
            print("❌ Widget fetch failed for \(stopName): \(error)")
            return nil
        }
    }
    
    private func placeholderData() -> WidgetData {
        WidgetData(
            routeId: "Red",
            routeName: "Red Line",
            stopName: "Downtown Crossing",
            arrivals: [
                WidgetData.WidgetArrival(
                    destination: "Ashmont",
                    arrivalTime: Date().addingTimeInterval(300),
                    minutesUntil: 5
                ),
                WidgetData.WidgetArrival(
                    destination: "Ashmont",
                    arrivalTime: Date().addingTimeInterval(600),
                    minutesUntil: 10
                ),
                WidgetData.WidgetArrival(
                    destination: "Alewife",
                    arrivalTime: Date().addingTimeInterval(780),
                    minutesUntil: 13
                )
            ],
            timestamp: Date()
        )
    }
}

// MARK: - Slim MBTA fetch (widget-only)

/// Minimal arrival model used only within the widget extension.
private struct WidgetArrivalItem {
    let destination: String
    let arrivalTime: Date
}

/// Fetch predictions directly via URLSession.
/// Keeps the widget extension independent of MBTAService in the main app target.
private func fetchArrivalsForWidget(stopId: String, routeId: String) async throws -> [WidgetArrivalItem] {
    // Talks to the platform's transit-api BFF (/v1), never MBTA directly - so
    // no MBTA key ships in the widget either. Base URL from Info.plist.
    let base = (Bundle.main.object(forInfoDictionaryKey: "TransitAPIBaseURL") as? String)
        .flatMap { $0.isEmpty ? nil : $0 } ?? "http://localhost:8082"
    var comps = URLComponents(string: base + "/v1/predictions")
    comps?.queryItems = [
        URLQueryItem(name: "stop_id", value: stopId),
        URLQueryItem(name: "route_id", value: routeId),
    ]
    guard let url = comps?.url else { return [] }

    let (data, _) = try await URLSession.shared.data(from: url)

    // transit-api /v1 arrival shape (see transit-api/openapi.yaml).
    struct V1Arrival: Decodable {
        let destination: String
        let arrivalTime: String?
        let departureTime: String?
        enum CodingKeys: String, CodingKey {
            case destination
            case arrivalTime   = "arrival_time"
            case departureTime = "departure_time"
        }
    }

    let arrivals = try JSONDecoder().decode([V1Arrival].self, from: data)
    let iso = ISO8601DateFormatter()
    let now = Date()

    return arrivals.compactMap { a -> WidgetArrivalItem? in
        let timeStr = a.arrivalTime ?? a.departureTime
        guard let timeStr, let date = iso.date(from: timeStr), date > now else { return nil }
        return WidgetArrivalItem(destination: a.destination, arrivalTime: date)
    }
}

// MARK: - Widget View

struct MBTAWidgetView: View {
    let entry: MBTAWidgetEntry
    @Environment(\.widgetFamily) var widgetFamily
    
    var body: some View {
        if let data = entry.widgetData {
            switch widgetFamily {
            case .systemSmall:
                SmallWidgetView(data: data, isRefreshing: entry.isRefreshing, directionFilter: entry.directionFilter)
            case .systemMedium:
                MediumWidgetView(data: data, commuteData: entry.commuteData, isRefreshing: entry.isRefreshing, directionFilter: entry.directionFilter)
            case .systemLarge:
                LargeWidgetView(data: data, commuteData: entry.commuteData, isRefreshing: entry.isRefreshing, directionFilter: entry.directionFilter)
            case .accessoryCircular:
                CircularWidgetView(data: data)
            case .accessoryRectangular:
                RectangularWidgetView(data: data)
            default:
                SmallWidgetView(data: data)
            }
        } else {
            NoDataView()
        }
    }
}

// MARK: - Small Widget View

struct SmallWidgetView: View {
    let data: WidgetData
    var isRefreshing: Bool = false
    var directionFilter: String? = nil
    
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    MBTAColors.color(for: data.routeId).opacity(0.2),
                    MBTAColors.color(for: data.routeId).opacity(0.05)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(data.routeId.uppercased())
                        .routeBadge(data.routeId, size: .small)
                    
                    Spacer()
                    
                    HStack(spacing: 4) {
                        Button(intent: NearMeIntent()) {
                            Image(systemName: "location.fill")
                                .font(.caption)
                                .foregroundStyle(MBTAColors.color(for: data.routeId))
                        }
                        .buttonStyle(.plain)
                        
                        Button(intent: RefreshArrivalsIntent()) {
                            Image(systemName: "arrow.clockwise")
                                .font(.caption)
                                .foregroundStyle(MBTAColors.color(for: data.routeId))
                                .symbolEffect(.rotate.byLayer, options: .repeating, isActive: isRefreshing)
                        }
                        .buttonStyle(.plain)
                    }
                }
                
                VStack(alignment: .leading, spacing: 2) {
                    Text(data.stopName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    
                    if let direction = directionFilter {
                        Text("→ \(direction)")
                            .font(.caption2)
                            .foregroundStyle(MBTAColors.color(for: data.routeId).opacity(0.8))
                            .lineLimit(1)
                    }
                    
                    Text("Updated \(data.timestamp.widgetTimeAgo())")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .contentTransition(.numericText())
                        .invalidatableContent()
                }
                
                Spacer()
                
                if let arrival = data.nextArrival {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            if arrival.minutesUntil == 0 {
                                Text("now")
                                    .font(.system(size: 32, weight: .bold, design: .rounded))
                                    .foregroundStyle(.green)
                            } else if arrival.minutesUntil > 59 {
                                Text(widgetFormattedMinutes(arrival.minutesUntil))
                                    .font(.system(size: 22, weight: .bold, design: .rounded))
                                    .foregroundStyle(.primary)
                                    .contentTransition(.numericText())
                            } else {
                                Text("\(arrival.minutesUntil)")
                                    .font(.system(size: 32, weight: .bold, design: .rounded))
                                    .foregroundStyle(.primary)
                                    .contentTransition(.numericText())
                                
                                Text("min")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(.top, 8)
                            }
                        }
                        
                        Text("→ \(arrival.destination)")
                            .font(.subheadline)
                            .fontWeight(.medium)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                } else {
                    Text("No upcoming trains")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding()
        }
    }
}

// MARK: - Medium Widget View

struct MediumWidgetView: View {
    let data: WidgetData
    let commuteData: CommuteWidgetData?
    var isRefreshing: Bool = false
    var directionFilter: String? = nil
    
    private var timeFormatter: DateFormatter {
        let f = DateFormatter()
        f.dateFormat = "h:mm a"
        return f
    }
    
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    MBTAColors.color(for: data.routeId).opacity(0.15),
                    MBTAColors.color(for: data.routeId).opacity(0.05)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            
            VStack(spacing: 0) {
                // Commute banner (shown when active commute exists)
                if let commute = commuteData, commute.minutesUntilLeave > -5 {
                    HStack(spacing: 8) {
                        Image(systemName: "clock.arrow.2.circlepath")
                            .font(.caption2)
                        
                        Text(commute.commuteName)
                            .font(.caption2)
                            .fontWeight(.semibold)
                        
                        Spacer()
                        
                        Text("Leave \(timeFormatter.string(from: commute.leaveByTime))")
                            .font(.caption2)
                            .fontWeight(.bold)
                        
                        Text("\(max(0, commute.minutesUntilLeave))m")
                            .font(.caption2)
                            .fontWeight(.bold)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.white.opacity(0.3))
                            .clipShape(Capsule())
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(MBTAColors.color(for: data.routeId))
                }
                
                // Main content
                HStack(spacing: 16) {
                    // Left side - Stop info and first arrival
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(data.routeId.uppercased())
                                .routeBadge(data.routeId, size: .small)
                            
                            Spacer()
                            
                            HStack(spacing: 4) {
                                Button(intent: NearMeIntent()) {
                                    Image(systemName: "location.fill")
                                        .font(.caption)
                                        .foregroundStyle(MBTAColors.color(for: data.routeId))
                                }
                                .buttonStyle(.plain)
                                
                                Button(intent: RefreshArrivalsIntent()) {
                                    Image(systemName: "arrow.clockwise")
                                        .font(.caption)
                                        .foregroundStyle(MBTAColors.color(for: data.routeId))
                                        .symbolEffect(.rotate.byLayer, options: .repeating, isActive: isRefreshing)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        
                        Text(data.stopName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        
                        if let direction = directionFilter {
                            Text("→ \(direction)")
                                .font(.caption2)
                                .foregroundStyle(MBTAColors.color(for: data.routeId).opacity(0.8))
                                .lineLimit(1)
                        }
                        
                        Spacer()
                        
                        if let arrival = data.nextArrival {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(alignment: .firstTextBaseline, spacing: 4) {
                                    if arrival.minutesUntil == 0 {
                                        Text("now")
                                            .font(.system(size: 32, weight: .bold, design: .rounded))
                                            .foregroundStyle(.green)
                                    } else if arrival.minutesUntil > 59 {
                                        Text(widgetFormattedMinutes(arrival.minutesUntil))
                                            .font(.system(size: 22, weight: .bold, design: .rounded))
                                            .foregroundStyle(.primary)
                                    } else {
                                        Text("\(arrival.minutesUntil)")
                                            .font(.system(size: 32, weight: .bold, design: .rounded))
                                            .foregroundStyle(.primary)
                                        
                                        Text("min")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                
                                Text("\u{2192} \(arrival.destination)")
                                    .font(.subheadline)
                                    .fontWeight(.medium)
                                    .lineLimit(1)
                            }
                        }
                    }
                    
                    Divider()
                    
                    // Right side - Next arrivals
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Coming Up")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fontWeight(.semibold)
                        
                        if data.arrivals.count > 1 {
                            ForEach(Array(data.arrivals.dropFirst().prefix(2)), id: \.arrivalTime) { arrival in
                                HStack(spacing: 6) {
                                    if arrival.minutesUntil == 0 {
                                        Text("now")
                                            .font(.system(size: 18, weight: .bold, design: .rounded))
                                            .foregroundStyle(.green)
                                            .frame(width: 50, alignment: .trailing)
                                    } else if arrival.minutesUntil > 59 {
                                        Text(widgetFormattedMinutes(arrival.minutesUntil))
                                            .font(.system(size: 14, weight: .bold, design: .rounded))
                                            .foregroundStyle(.primary)
                                            .frame(width: 50, alignment: .trailing)
                                    } else {
                                        Text("\(arrival.minutesUntil)")
                                            .font(.system(size: 18, weight: .bold, design: .rounded))
                                            .foregroundStyle(.primary)
                                            .frame(width: 30, alignment: .trailing)
                                        
                                        Text("min")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    
                                    Text("\u{2192} \(arrival.destination)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        } else {
                            Text("No more trains")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        
                        Spacer()
                    }
                }
                .padding(12)
            }
        }
    }
}

// MARK: - Large Widget View

struct LargeWidgetView: View {
    let data: WidgetData
    var commuteData: CommuteWidgetData? = nil
    var isRefreshing: Bool = false
    var directionFilter: String? = nil
    
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    MBTAColors.color(for: data.routeId).opacity(0.15),
                    MBTAColors.color(for: data.routeId).opacity(0.05)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            
            VStack(alignment: .leading, spacing: 16) {
                // Header
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(data.routeId.uppercased())
                            .routeBadge(data.routeId, size: .medium)
                        
                        Text(data.stopName)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        
                        if let direction = directionFilter {
                            Text("→ \(direction)")
                                .font(.caption)
                                .foregroundStyle(MBTAColors.color(for: data.routeId).opacity(0.8))
                        }
                    }
                    
                    Spacer()
                    
                    HStack(spacing: 6) {
                        // Near Me button
                        Button(intent: NearMeIntent()) {
                            Image(systemName: "location.fill")
                                .font(.title3)
                                .foregroundStyle(MBTAColors.color(for: data.routeId))
                        }
                        .buttonStyle(.plain)
                        
                        Button(intent: RefreshArrivalsIntent()) {
                            Image(systemName: "arrow.clockwise")
                                .font(.title3)
                                .foregroundStyle(MBTAColors.color(for: data.routeId))
                                .symbolEffect(.rotate.byLayer, options: .repeating, isActive: isRefreshing)
                        }
                        .buttonStyle(.plain)
                    }
                }
                
                HStack {
                    Text("Next Arrivals")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fontWeight(.semibold)
                    
                    Spacer()
                    
                    Text("Updated \(data.timestamp.widgetTimeAgo())")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                
                Divider()
                
                // Arrivals List
                if data.arrivals.isEmpty {
                    Spacer()
                    HStack {
                        Spacer()
                        Text("No upcoming trains")
                            .font(.headline)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    Spacer()
                } else {
                    VStack(spacing: 16) {
                        ForEach(Array(data.arrivals.enumerated()), id: \.element.arrivalTime) { index, arrival in
                            HStack(spacing: 16) {
                                // Time
                                VStack(spacing: 2) {
                                    if arrival.minutesUntil == 0 {
                                        Text("now")
                                            .font(.system(size: 28, weight: .bold, design: .rounded))
                                            .foregroundStyle(.green)
                                    } else if arrival.minutesUntil > 59 {
                                        Text(widgetFormattedMinutes(arrival.minutesUntil))
                                            .font(.system(size: 20, weight: .bold, design: .rounded))
                                            .foregroundStyle(.primary)
                                    } else {
                                        Text("\(arrival.minutesUntil)")
                                            .font(.system(size: 32, weight: .bold, design: .rounded))
                                            .foregroundStyle(.primary)
                                        
                                        Text("min")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .frame(width: 60)
                                
                                // Destination
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("→ \(arrival.destination)")
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                    
                                    Text(arrival.arrivalTime, style: .time)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                                
                                Spacer()
                            }
                            .padding(.vertical, 8)
                            .padding(.horizontal, 12)
                            .background(Color.primary.opacity(0.05))
                            .cornerRadius(12)
                        }
                    }
                    
                    Spacer()
                }
            }
            .padding()
        }
    }
}

// MARK: - Lock Screen Widgets

struct CircularWidgetView: View {
    let data: WidgetData
    
    var body: some View {
        if let arrival = data.nextArrival {
            ZStack {
                if arrival.minutesUntil == 0 {
                    VStack(spacing: 2) {
                        Image(systemName: "tram.fill")
                            .font(.title3)
                        Text("now")
                            .font(.caption2)
                            .fontWeight(.bold)
                    }
                } else if arrival.minutesUntil > 59 {
                    VStack(spacing: 0) {
                        Text(widgetFormattedMinutes(arrival.minutesUntil))
                            .font(.system(size: 14, weight: .bold, design: .rounded))
                    }
                } else {
                    VStack(spacing: 0) {
                        Text("\(arrival.minutesUntil)")
                            .font(.system(size: 24, weight: .bold, design: .rounded))
                        Text("min")
                            .font(.system(size: 10))
                    }
                }
            }
        } else {
            Image(systemName: "tram.fill")
                .font(.title2)
        }
    }
}

struct RectangularWidgetView: View {
    let data: WidgetData
    
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "tram.fill")
                .font(.title3)
            
            VStack(alignment: .leading, spacing: 2) {
                Text(data.stopName)
                    .font(.caption)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                
                if let arrival = data.nextArrival {
                    if arrival.minutesUntil == 0 {
                        Text("Arriving now")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else if arrival.minutesUntil > 59 {
                        Text("\(widgetFormattedMinutes(arrival.minutesUntil)) to \(arrival.destination)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        Text("\(arrival.minutesUntil) min to \(arrival.destination)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                } else {
                    Text("No trains")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - No Data View

struct NoDataView: View {
    var body: some View {
        ZStack {
            Color(.systemGroupedBackground)
            
            VStack(spacing: 8) {
                Image(systemName: "tram.fill")
                    .font(.title)
                    .foregroundStyle(.secondary)
                
                Text("Open app to\nview arrivals")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding()
        }
    }
}

// MARK: - Widget Configuration

struct MBTAWidget: Widget {
    let kind: String = "MBTAWidget"
    
    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: kind,
            intent: FavoriteStopIntent.self,
            provider: MBTAWidgetProvider()
        ) { entry in
            MBTAWidgetView(entry: entry)
                .containerBackground(for: .widget) {
                    Color(uiColor: .systemBackground)
                }
        }
        .configurationDisplayName("MBTA Live")
        .description("Show arrivals for a favorite stop in a specific direction.")
        .supportedFamilies([
            .systemSmall,
            .systemMedium,
            .systemLarge,
            .accessoryCircular,
            .accessoryRectangular
        ])
        .contentMarginsDisabled()
    }
}

// MARK: - Preview

#Preview(as: .systemSmall) {
    MBTAWidget()
} timeline: {
    MBTAWidgetEntry(
        date: .now,
        widgetData: WidgetData(
            routeId: "Red",
            routeName: "Red Line",
            stopName: "Downtown Crossing",
            arrivals: [
                WidgetData.WidgetArrival(
                    destination: "Ashmont",
                    arrivalTime: Date().addingTimeInterval(300),
                    minutesUntil: 5
                )
            ],
            timestamp: Date()
        ),
        commuteData: nil,
        isRefreshing: false,
        directionFilter: "Ashmont"
    )
}

#Preview("Medium", as: .systemMedium) {
    MBTAWidget()
} timeline: {
    MBTAWidgetEntry(
        date: .now,
        widgetData: WidgetData(
            routeId: "Orange",
            routeName: "Orange Line",
            stopName: "Back Bay",
            arrivals: [
                WidgetData.WidgetArrival(
                    destination: "Forest Hills",
                    arrivalTime: Date(),
                    minutesUntil: 0
                ),
                WidgetData.WidgetArrival(
                    destination: "Forest Hills",
                    arrivalTime: Date().addingTimeInterval(420),
                    minutesUntil: 7
                )
            ],
            timestamp: Date()
        ),
        commuteData: CommuteWidgetData(
            commuteName: "Morning Class",
            leaveByTime: Date().addingTimeInterval(600),
            stationName: "Back Bay",
            routeId: "Orange",
            trainTime: Date().addingTimeInterval(900),
            trainDestination: "Forest Hills",
            totalTravelMinutes: 60,
            minutesUntilLeave: 10,
            isRealTime: true,
            timestamp: Date()
        ),
        isRefreshing: false,
        directionFilter: "Forest Hills"
    )
}

#Preview("Large", as: .systemLarge) {
    MBTAWidget()
} timeline: {
    MBTAWidgetEntry(
        date: .now,
        widgetData: WidgetData(
            routeId: "Green",
            routeName: "Green Line C",
            stopName: "Cleveland Circle",
            arrivals: [
                WidgetData.WidgetArrival(
                    destination: "Government Center",
                    arrivalTime: Date().addingTimeInterval(120),
                    minutesUntil: 2
                ),
                WidgetData.WidgetArrival(
                    destination: "Government Center",
                    arrivalTime: Date().addingTimeInterval(540),
                    minutesUntil: 9
                ),
                WidgetData.WidgetArrival(
                    destination: "Government Center",
                    arrivalTime: Date().addingTimeInterval(900),
                    minutesUntil: 15
                )
            ],
            timestamp: Date()
        ),
        commuteData: nil,
        isRefreshing: false,
        directionFilter: "Government Center"
    )
}
