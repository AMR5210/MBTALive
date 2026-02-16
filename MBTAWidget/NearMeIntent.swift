//
//  NearMeIntent.swift
//  MBTAWidget
//
//  Created by Akshay M R on 11/25/25.
//

import AppIntents
import WidgetKit

/// App Intent to find and display nearest station
struct NearMeIntent: AppIntent {
    static var title: LocalizedStringResource = "Find Nearest Station"
    static var description = IntentDescription("Find and display arrivals at your nearest MBTA station")
    
    func perform() async throws -> some IntentResult {
        // Open the app with a near me request
        // The app will get location, find nearest stop, and fetch arrivals
        if let url = URL(string: "mbtalive://nearme") {
            _ = try? await OpenURLIntent(url).perform()
        }
        
        // Give the app time to process
        try? await Task.sleep(nanoseconds: 2_000_000_000) // 2 seconds
        
        // Reload widget to show the nearest station data
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}
