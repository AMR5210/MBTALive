//
//  MBTAFavoritesCarouselWidget.swift
//  MBTAWidget
//
//  Created by Akshay M R on 02/21/26.
//
//  A zero-configuration widget that automatically shows arrivals for your saved
//  favorites. Tap the cycle button (⇄) to advance to the next stop.
//  No widget configuration screen needed — just add the widget and it works.

import WidgetKit
import SwiftUI
import AppIntents

// MARK: - Timeline Provider

struct CarouselWidgetProvider: TimelineProvider {
    
    func placeholder(in context: Context) -> CarouselEntry {
        CarouselEntry(date: Date(), stopData: placeholderStop(), totalFavorites: 1, currentIndex: 0)
    }
    
    func getSnapshot(in context: Context, completion: @escaping (CarouselEntry) -> Void) {
        let entry = buildEntry()
        completion(entry)
    }
    
    func getTimeline(in context: Context, completion: @escaping (Timeline<CarouselEntry>) -> Void) {
        Task {
            // Fetch fresh arrivals for the active favorite
            let entry = await buildEntryWithFetch()
            
            // Refresh every 90 seconds — frequent enough for transit, not so much it drains battery
            let nextUpdate = Date().addingTimeInterval(90)
            let timeline = Timeline(entries: [entry], policy: .after(nextUpdate))
            completion(timeline)
        }
    }
    
    // MARK: - Entry Building
    
    private func buildEntry() -> CarouselEntry {
        let favorites = SharedDataManager.shared.getFavorites()
        let index = SharedDataManager.shared.getActiveFavoriteIndex()
        
        // Try to use pre-fetched carousel data from the main app
        if let cached = SharedDataManager.shared.getCarouselData(),
           let activeFav = SharedDataManager.shared.getActiveFavorite(),
           let stopData = cached.stops.first(where: { $0.favoriteId == activeFav.id.uuidString }),
           Date().timeIntervalSince(stopData.timestamp) < 180 {  // Use cache if < 3 min old
            return CarouselEntry(
                date: Date(),
                stopData: stopData,
                totalFavorites: favorites.count,
                currentIndex: index
            )
        }
        
        // No fresh cache — return a loading state
        return CarouselEntry(
            date: Date(),
            stopData: nil,
            totalFavorites: favorites.count,
            currentIndex: index
        )
    }
    
    private func buildEntryWithFetch() async -> CarouselEntry {
        let favorites = SharedDataManager.shared.getFavorites()
        let index = SharedDataManager.shared.getActiveFavoriteIndex()
        
        guard !favorites.isEmpty else {
            return CarouselEntry(date: Date(), stopData: nil, totalFavorites: 0, currentIndex: 0)
        }
        
        let activeFav = favorites[min(index, favorites.count - 1)]
        
        do {
            let stopData = try await fetchGroupedArrivals(for: activeFav)
            
            // Persist fresh data so future fallbacks have something recent
            if let existingCarousel = SharedDataManager.shared.getCarouselData() {
                var updatedStops = existingCarousel.stops.filter { $0.favoriteId != activeFav.id.uuidString }
                updatedStops.append(stopData)
                SharedDataManager.shared.saveCarouselData(
                    CarouselWidgetData(stops: updatedStops, fetchedAt: Date())
                )
            } else {
                SharedDataManager.shared.saveCarouselData(
                    CarouselWidgetData(stops: [stopData], fetchedAt: Date())
                )
            }
            
            return CarouselEntry(
                date: Date(),
                stopData: stopData,
                totalFavorites: favorites.count,
                currentIndex: index
            )
        } catch {
            print("⚠️ Carousel fetch failed for \(activeFav.stopName): \(error)")
            
            // Fall back to cached carousel data from SharedDataManager
            if let cached = SharedDataManager.shared.getCarouselData(),
               let cachedStop = cached.stops.first(where: { $0.favoriteId == activeFav.id.uuidString }) {
                print("ℹ️ Using cached carousel data for \(activeFav.stopName)")
                return CarouselEntry(
                    date: Date(),
                    stopData: cachedStop,
                    totalFavorites: favorites.count,
                    currentIndex: index
                )
            }
            
            return CarouselEntry(date: Date(), stopData: nil, totalFavorites: favorites.count, currentIndex: index)
        }
    }
    
    // MARK: - MBTA Fetch
    
    private func fetchGroupedArrivals(for favorite: Favorite) async throws -> CarouselWidgetData.StopData {
        // Talks to the platform's transit-api BFF (/v1), never MBTA directly.
        let base = (Bundle.main.object(forInfoDictionaryKey: "TransitAPIBaseURL") as? String)
            .flatMap { $0.isEmpty ? nil : $0 } ?? "http://localhost:8082"
        var comps = URLComponents(string: base + "/v1/predictions")
        comps?.queryItems = [
            URLQueryItem(name: "stop_id", value: favorite.stopId),
            URLQueryItem(name: "route_id", value: favorite.routeId),
        ]
        guard let url = comps?.url else {
            throw URLError(.badURL)
        }

        let (data, _) = try await URLSession.shared.data(from: url)

        // transit-api /v1 arrival shape - destination already resolved server-side.
        struct V1Arrival: Decodable {
            let destination: String
            let arrivalTime: String?; let departureTime: String?
            enum CodingKeys: String, CodingKey {
                case destination
                case arrivalTime = "arrival_time"; case departureTime = "departure_time"
            }
        }

        let response = try JSONDecoder().decode([V1Arrival].self, from: data)

        let iso = ISO8601DateFormatter()
        let now = Date()

        // Build flat arrivals (destination resolved server-side)
        struct RawArrival { let destination: String; let date: Date }
        let rawArrivals: [RawArrival] = response.compactMap { a in
            let timeStr = a.arrivalTime ?? a.departureTime
            guard let timeStr, let date = iso.date(from: timeStr), date > now else { return nil }
            return RawArrival(destination: a.destination, date: date)
        }
        
        // Group by destination, keep up to 3 per group, up to 4 groups total
        var groupMap: [String: [Date]] = [:]
        for arrival in rawArrivals {
            groupMap[arrival.destination, default: []].append(arrival.date)
        }
        
        let groups: [CarouselWidgetData.StopData.DestinationGroup] = groupMap
            .sorted { $0.value.first ?? .distantFuture < $1.value.first ?? .distantFuture }
            .prefix(4)
            .map { destination, dates in
                let times = dates.prefix(3).map { date in
                    CarouselWidgetData.StopData.DestinationGroup.ArrivalTime(
                        arrivalDate: date,
                        minutesUntil: max(0, Int(date.timeIntervalSinceNow / 60)),
                        isRealTime: true
                    )
                }
                return CarouselWidgetData.StopData.DestinationGroup(
                    destination: destination,
                    upcomingTimes: Array(times)
                )
            }
        
        return CarouselWidgetData.StopData(
            favoriteId: favorite.id.uuidString,
            routeId: favorite.routeId,
            routeName: favorite.routeName,
            stopName: favorite.stopName,
            timestamp: Date(),
            groups: groups
        )
    }
    
    // MARK: - Placeholder
    
    private func placeholderStop() -> CarouselWidgetData.StopData {
        CarouselWidgetData.StopData(
            favoriteId: "placeholder",
            routeId: "green-c",
            routeName: "Green Line C",
            stopName: "Coolidge Corner",
            timestamp: Date(),
            groups: [
                .init(destination: "Cleveland Circle", upcomingTimes: [
                    .init(arrivalDate: Date().addingTimeInterval(180), minutesUntil: 3, isRealTime: true),
                    .init(arrivalDate: Date().addingTimeInterval(720), minutesUntil: 12, isRealTime: false),
                    .init(arrivalDate: Date().addingTimeInterval(1500), minutesUntil: 25, isRealTime: false)
                ]),
                .init(destination: "Government Center", upcomingTimes: [
                    .init(arrivalDate: Date().addingTimeInterval(180), minutesUntil: 3, isRealTime: true),
                    .init(arrivalDate: Date().addingTimeInterval(660), minutesUntil: 11, isRealTime: false),
                    .init(arrivalDate: Date().addingTimeInterval(1140), minutesUntil: 19, isRealTime: false)
                ])
            ]
        )
    }
}

// MARK: - Timeline Entry

struct CarouselEntry: TimelineEntry {
    let date: Date
    let stopData: CarouselWidgetData.StopData?
    let totalFavorites: Int
    let currentIndex: Int
}

// MARK: - Widget View

struct CarouselWidgetView: View {
    let entry: CarouselEntry
    @Environment(\.widgetFamily) var widgetFamily
    
    var body: some View {
        if let stop = entry.stopData {
            switch widgetFamily {
            case .systemMedium:
                CarouselMediumView(stop: stop, entry: entry)
            case .systemLarge:
                CarouselLargeView(stop: stop, entry: entry)
            default:
                CarouselMediumView(stop: stop, entry: entry)
            }
        } else if entry.totalFavorites == 0 {
            CarouselEmptyView()
        } else {
            CarouselLoadingView(routeId: "gray")
        }
    }
}

// MARK: - Medium Carousel View

struct CarouselMediumView: View {
    let stop: CarouselWidgetData.StopData
    let entry: CarouselEntry
    
    private let routeColor: Color
    
    init(stop: CarouselWidgetData.StopData, entry: CarouselEntry) {
        self.stop = stop
        self.entry = entry
        self.routeColor = MBTAColors.color(for: stop.routeId)
    }
    
    var body: some View {
        ZStack(alignment: .topLeading) {
            // Background
            Color(uiColor: .systemBackground)
            
            VStack(spacing: 0) {
                // ── Header bar ──────────────────────────────────────────
                HStack(spacing: 10) {
                    // Route badge
                    Text(stop.routeId.uppercased())
                        .routeBadge(stop.routeId, size: .medium)
                    
                    VStack(alignment: .leading, spacing: 1) {
                        Text(stop.stopName)
                            .font(.subheadline)
                            .fontWeight(.semibold)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        
                        Text("Updated \(stop.timestamp, style: .time)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    
                    Spacer()
                    
                    // Cycle button — tap to show next favorite
                    if entry.totalFavorites > 1 {
                        Button(intent: CycleFavoriteIntent()) {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.left.arrow.right")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("\(entry.currentIndex + 1)/\(entry.totalFavorites)")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundStyle(routeColor)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(routeColor.opacity(0.12))
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(routeColor.opacity(0.08))
                
                // ── Arrival rows ────────────────────────────────────────
                VStack(spacing: 0) {
                    ForEach(Array(stop.groups.prefix(2).enumerated()), id: \.element.destination) { index, group in
                        ArrivalGroupRow(group: group, routeId: stop.routeId, isLast: index == min(stop.groups.count, 2) - 1)
                    }
                }
                
                Spacer(minLength: 0)
            }
        }
    }
}

// MARK: - Large Carousel View

struct CarouselLargeView: View {
    let stop: CarouselWidgetData.StopData
    let entry: CarouselEntry
    
    private let routeColor: Color
    
    init(stop: CarouselWidgetData.StopData, entry: CarouselEntry) {
        self.stop = stop
        self.entry = entry
        self.routeColor = MBTAColors.color(for: stop.routeId)
    }
    
    var body: some View {
        ZStack(alignment: .topLeading) {
            Color(uiColor: .systemBackground)
            
            VStack(spacing: 0) {
                // ── Header ──────────────────────────────────────────────
                HStack(spacing: 10) {
                    Text(stop.routeId.uppercased())
                        .routeBadge(stop.routeId, size: .large)
                    
                    VStack(alignment: .leading, spacing: 2) {
                        Text(stop.stopName)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text("Updated \(stop.timestamp, style: .time)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    
                    Spacer()
                    
                    if entry.totalFavorites > 1 {
                        Button(intent: CycleFavoriteIntent()) {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.left.arrow.right")
                                    .font(.system(size: 12, weight: .semibold))
                                Text("\(entry.currentIndex + 1) of \(entry.totalFavorites)")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .foregroundStyle(routeColor)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(routeColor.opacity(0.12))
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(routeColor.opacity(0.08))
                
                // ── Arrival rows — up to 4 for large ───────────────────
                VStack(spacing: 0) {
                    ForEach(Array(stop.groups.prefix(4).enumerated()), id: \.element.destination) { index, group in
                        ArrivalGroupRow(
                            group: group,
                            routeId: stop.routeId,
                            isLast: index == min(stop.groups.count, 4) - 1,
                            isLargeWidget: true
                        )
                    }
                }
                
                if stop.groups.isEmpty {
                    Spacer()
                    Text("No upcoming trains")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                    Spacer()
                }
                
                Spacer(minLength: 0)
            }
        }
    }
}

// MARK: - Arrival Group Row

/// One row per destination headsign, showing up to 3 upcoming times inline.
/// Mirrors the information density of the screenshot without copying the exact visual style.
struct ArrivalGroupRow: View {
    let group: CarouselWidgetData.StopData.DestinationGroup
    let routeId: String
    var isLast: Bool = false
    var isLargeWidget: Bool = false
    
    private var routeColor: Color { MBTAColors.color(for: routeId) }
    
    var body: some View {
        HStack(spacing: 12) {
            // ── Left: route color accent bar + badge ──────────────────
            HStack(spacing: 10) {
                // Color accent strip (vertical bar)
                RoundedRectangle(cornerRadius: 2)
                    .fill(routeColor)
                    .frame(width: 4)
                    .frame(maxHeight: .infinity)
                
                // Route letter badge (square)
                ZStack {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(routeColor)
                    Text(routeId.prefix(1).uppercased())
                        .font(.system(size: isLargeWidget ? 16 : 14, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                }
                .frame(width: isLargeWidget ? 38 : 32, height: isLargeWidget ? 38 : 32)
            }
            
            // ── Middle: destination name ──────────────────────────────
            Text(group.destination)
                .font(.system(size: isLargeWidget ? 17 : 15, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            
            // ── Right: "3, 12, 25 min" arrival times ─────────────────
            HStack(alignment: .lastTextBaseline, spacing: 0) {
                ForEach(Array(group.upcomingTimes.prefix(3).enumerated()), id: \.offset) { index, time in
                    HStack(alignment: .lastTextBaseline, spacing: 1) {
                        // Live indicator arc on first real-time arrival
                        if index == 0 && time.isRealTime {
                            Image(systemName: "antenna.radiowaves.left.and.right")
                                .font(.system(size: 8, weight: .medium))
                                .foregroundStyle(routeColor)
                                .offset(y: -1)
                        }
                        
                        Group {
                            if time.minutesUntil == 0 {
                                Text("Now")
                                    .foregroundStyle(.green)
                            } else {
                                Text("\(time.minutesUntil)")
                                    .foregroundStyle(index == 0 ? .primary : .secondary)
                                    .fontWeight(index == 0 ? .bold : .regular)
                            }
                        }
                        .font(.system(
                            size: index == 0 ? (isLargeWidget ? 22 : 20) : (isLargeWidget ? 16 : 14),
                            weight: index == 0 ? .bold : .regular,
                            design: .rounded
                        ))
                        .monospacedDigit()
                    }
                    
                    // Comma separator between times
                    if index < group.upcomingTimes.prefix(3).count - 1 {
                        Text(", ")
                            .font(.system(size: isLargeWidget ? 14 : 12))
                            .foregroundStyle(.secondary)
                    }
                }
                
                Text(" min")
                    .font(.system(size: isLargeWidget ? 12 : 11))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, isLargeWidget ? 14 : 12)
        .background(Color(uiColor: .systemBackground))
        .overlay(alignment: .bottom) {
            if !isLast {
                Divider()
                    .padding(.leading, 60)
            }
        }
    }
}

// MARK: - Empty / Loading Views

struct CarouselEmptyView: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "star.slash")
                .font(.system(size: 32))
                .foregroundStyle(.secondary)
            Text("No favorites yet")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text("Save a stop in the app to see it here")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct CarouselLoadingView: View {
    let routeId: String
    var body: some View {
        VStack(spacing: 8) {
            ProgressView()
            Text("Loading arrivals…")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Widget Declaration

struct MBTAFavoritesCarouselWidget: Widget {
    let kind = "MBTAFavoritesCarousel"
    
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: CarouselWidgetProvider()) { entry in
            CarouselWidgetView(entry: entry)
                .containerBackground(Color(uiColor: .systemBackground), for: .widget)
        }
        .configurationDisplayName("MBTA Favorites")
        .description("Shows arrivals for your saved favorite stops. Tap ⇄ to cycle through them.")
        .supportedFamilies([.systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}

// MARK: - Previews

#Preview("Medium", as: .systemMedium) {
    MBTAFavoritesCarouselWidget()
} timeline: {
    CarouselEntry(
        date: .now,
        stopData: CarouselWidgetData.StopData(
            favoriteId: "1",
            routeId: "green-c",
            routeName: "Green Line C",
            stopName: "Coolidge Corner",
            timestamp: Date(),
            groups: [
                .init(destination: "Cleveland Circle", upcomingTimes: [
                    .init(arrivalDate: Date().addingTimeInterval(180), minutesUntil: 3, isRealTime: true),
                    .init(arrivalDate: Date().addingTimeInterval(720), minutesUntil: 12, isRealTime: false),
                    .init(arrivalDate: Date().addingTimeInterval(1500), minutesUntil: 25, isRealTime: false)
                ]),
                .init(destination: "Government Center", upcomingTimes: [
                    .init(arrivalDate: Date().addingTimeInterval(180), minutesUntil: 3, isRealTime: true),
                    .init(arrivalDate: Date().addingTimeInterval(660), minutesUntil: 11, isRealTime: false),
                    .init(arrivalDate: Date().addingTimeInterval(1140), minutesUntil: 19, isRealTime: false)
                ])
            ]
        ),
        totalFavorites: 3,
        currentIndex: 0
    )
}

#Preview("Large", as: .systemLarge) {
    MBTAFavoritesCarouselWidget()
} timeline: {
    CarouselEntry(
        date: .now,
        stopData: CarouselWidgetData.StopData(
            favoriteId: "2",
            routeId: "Red",
            routeName: "Red Line",
            stopName: "Downtown Crossing",
            timestamp: Date(),
            groups: [
                .init(destination: "Ashmont", upcomingTimes: [
                    .init(arrivalDate: Date().addingTimeInterval(120), minutesUntil: 2, isRealTime: true),
                    .init(arrivalDate: Date().addingTimeInterval(480), minutesUntil: 8, isRealTime: false),
                    .init(arrivalDate: Date().addingTimeInterval(960), minutesUntil: 16, isRealTime: false)
                ]),
                .init(destination: "Braintree", upcomingTimes: [
                    .init(arrivalDate: Date().addingTimeInterval(300), minutesUntil: 5, isRealTime: true),
                    .init(arrivalDate: Date().addingTimeInterval(780), minutesUntil: 13, isRealTime: false)
                ]),
                .init(destination: "Alewife", upcomingTimes: [
                    .init(arrivalDate: Date().addingTimeInterval(240), minutesUntil: 4, isRealTime: true),
                    .init(arrivalDate: Date().addingTimeInterval(720), minutesUntil: 12, isRealTime: false),
                    .init(arrivalDate: Date().addingTimeInterval(1140), minutesUntil: 19, isRealTime: false)
                ]),
                .init(destination: "Alewife via Ashmont", upcomingTimes: [
                    .init(arrivalDate: Date().addingTimeInterval(1860), minutesUntil: 31, isRealTime: false)
                ])
            ]
        ),
        totalFavorites: 3,
        currentIndex: 1
    )
}
