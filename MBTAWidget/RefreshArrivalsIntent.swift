//
//  RefreshArrivalsIntent.swift
//  MBTAWidget
//
//  Created by Akshay M R on 11/25/25.
//

import AppIntents
import WidgetKit

/// App Intent to refresh widget data when button is tapped
struct RefreshArrivalsIntent: AppIntent {
    static var title: LocalizedStringResource = "Refresh Arrivals"
    static var description = IntentDescription("Refresh train arrival times")
    
    // Rate limiting - 30 seconds minimum between refreshes
    private static let minimumRefreshInterval: TimeInterval = 30
    
    func perform() async throws -> some IntentResult {
        // Block if a refresh is already in progress
        guard !SharedDataManager.shared.isRefreshing() else {
            return .result()
        }
        
        // Rate limit: 30 seconds between refreshes
        if let lastUpdate = SharedDataManager.shared.getLastUpdateTime() {
            guard Date().timeIntervalSince(lastUpdate) >= Self.minimumRefreshInterval else {
                return .result()
            }
        }
        
        // Mark as refreshing and reload immediately so the spinning arrow is visible
        SharedDataManager.shared.setRefreshing(true)
        WidgetCenter.shared.reloadAllTimelines()
        
        // Give the spinning snapshot enough time to actually render on screen
        // before we kick off the real fetch. Without this pause the two reloads
        // happen so close together that the spinning state is never seen.
        try? await Task.sleep(nanoseconds: 500_000_000) // 0.5s — visible spin starts
        
        // For widgets configured with a favorite stop, the timeline provider
        // fetches its own data when reloadAllTimelines is called below.
        // For widgets using the main app’s data, open the app to fetch.
        if let url = URL(string: "mbtalive://refresh") {
            _ = try? await OpenURLIntent(url).perform()
        }
        
        // Wait for the fetch to complete (app fetch ~1s, widget fetch happens on reload)
        try? await Task.sleep(nanoseconds: 2_000_000_000) // 2s
        
        // Mark done, update rate limit timestamp, and show fresh data
        SharedDataManager.shared.updateLastRefreshTime()
        SharedDataManager.shared.setRefreshing(false)
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}
