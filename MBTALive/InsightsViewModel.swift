//
//  InsightsViewModel.swift
//  MBTALive
//
//  Loads on-time-performance and recent-delay data from the platform's
//  insights-api, scoped to the user's own commute line(s).
//
//  The data is shared (same for every rider) and computed server-side, so the
//  phone treats it as a read-through cache: show the last saved result
//  instantly, then revalidate in the background. If the refresh fails we keep
//  showing the cache rather than blanking the tab (stale-while-revalidate).
//
//  The tab is commute-gated, and the view never surfaces raw errors or
//  internal/plumbing states.
//

import Combine
import Foundation

/// On-disk cache of the last successful insights fetch (all routes; filtered to
/// the user's lines at read time so changing commutes doesn't require a fetch).
struct CachedInsights: Codable {
    var performance: [RoutePerformance]
    var delays: [String: [PlatformDelayEvent]]
    var summaries: [String: String]
    var savedAt: Date
}

/// Small JSON cache in the Caches directory (purgeable, not backed up - correct
/// for derived data the server owns).
enum InsightsCache {
    private static var url: URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("insights_cache.json")
    }

    static func load() -> CachedInsights? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(CachedInsights.self, from: data)
    }

    static func save(_ cached: CachedInsights) {
        guard let data = try? JSONEncoder().encode(cached) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

@MainActor
class InsightsViewModel: ObservableObject {
    enum Phase {
        case loading
        case noCommute
        case ready
        case empty
        case unavailable
    }

    @Published var phase: Phase = .loading
    /// On-time performance for the user's commute line(s) only (derived).
    @Published var performance: [RoutePerformance] = []
    @Published var recentDelays: [String: [PlatformDelayEvent]] = [:]
    /// Bedrock-generated one-line summary per route (absent when Bedrock is off).
    @Published var summaries: [String: String] = [:]
    /// When the currently-shown data was last fetched from the server.
    @Published var lastUpdated: Date?

    private let service = InsightsService()
    /// Full set of routes from the last fetch/cache; `performance` is this
    /// filtered to the user's commute lines.
    private var allPerformance: [RoutePerformance] = []

    var commuteRouteIds: Set<String> {
        Set(CommuteManager.shared.getCommutes().map { $0.routeId })
    }

    func load() async {
        let routes = commuteRouteIds
        guard !routes.isEmpty else {
            phase = .noCommute
            return
        }

        // 1. Instant: seed from the on-disk cache so the tab shows immediately.
        if allPerformance.isEmpty, let cached = InsightsCache.load() {
            allPerformance = cached.performance
            recentDelays = cached.delays
            summaries = cached.summaries
            lastUpdated = cached.savedAt
        }
        applyFilter(routes)
        if performance.isEmpty && allPerformance.isEmpty {
            phase = .loading // nothing cached yet - show the spinner
        }

        // 2. Revalidate in the background.
        do {
            let all = try await service.fetchOnTimePerformance()
            var delays = recentDelays
            var sums = summaries
            for route in all where routes.contains(route.routeId) {
                if let fresh = try? await service.fetchRecentDelayEvents(routeId: route.routeId) {
                    delays[route.routeId] = fresh
                }
                // Bedrock summary is best-effort: absent (503) just means no card.
                if let summary = try? await service.fetchSummary(routeId: route.routeId) {
                    sums[route.routeId] = summary
                }
            }
            allPerformance = all
            recentDelays = delays
            summaries = sums
            lastUpdated = Date()
            InsightsCache.save(CachedInsights(performance: all, delays: delays, summaries: sums, savedAt: Date()))
            applyFilter(routes)
        } catch {
            // Keep showing the cache if we have it; only fall to the empty
            // "not ready" state when there's genuinely nothing to show.
            if performance.isEmpty {
                phase = .unavailable
            }
        }
    }

    func loadRecentDelays(for routeId: String) async {
        guard recentDelays[routeId] == nil else { return }
        recentDelays[routeId] = (try? await service.fetchRecentDelayEvents(routeId: routeId)) ?? []
    }

    /// Recompute the user-facing (commute-filtered) view from `allPerformance`.
    private func applyFilter(_ routes: Set<String>) {
        let mine = allPerformance
            .filter { routes.contains($0.routeId) }
            .sorted { $0.onTimePct < $1.onTimePct }
        performance = mine

        if !mine.isEmpty {
            phase = .ready
        } else if !allPerformance.isEmpty {
            phase = .empty // reachable/cached, but no rows for this line yet
        }
        // If allPerformance is empty, leave phase to the caller (loading/unavailable).
    }
}
