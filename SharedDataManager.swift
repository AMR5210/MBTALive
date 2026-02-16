//
//  SharedDataManager.swift
//  MBTALive
//
//  Created by Akshay M R on 11/21/25.
//

import Foundation
import ActivityKit

/// Manages data shared between the main app and widget via App Groups
class SharedDataManager {
    
    // MARK: - Singleton
    static let shared = SharedDataManager()
    
    // IMPORTANT: Replace with YOUR App Group identifier
    private let appGroupIdentifier = "group.com.akshay.mbtalive"
    
    private var sharedDefaults: UserDefaults? {
        UserDefaults(suiteName: appGroupIdentifier)
    }
    
    // MARK: - Keys
    private enum Keys {
        static let widgetData = "widgetData"
        static let lastWidgetUpdate = "lastWidgetUpdate"
        static let commuteWidgetData = "commuteWidgetData"
        static let isRefreshing = "isRefreshing"
        static let favorites = "sharedFavorites"
        static let cachedDestinations = "cachedDestinationsV1"
        static let activeFavoriteIndex = "activeFavoriteIndex"       // Carousel widget current index
        static let carouselWidgetData = "carouselWidgetData"         // Pre-fetched data for carousel
    }
    
    // MARK: - Initialization
    private init() {
        // Clean up stale key from previous builds (was "cachedDestinations",
        // now "cachedDestinationsV1"). Runs once and is a no-op if the old key
        // doesn't exist.
        sharedDefaults?.removeObject(forKey: "cachedDestinations")
    }
    
    // MARK: - Widget Data
    
    /// Save widget data for display
    func saveWidgetData(_ data: WidgetData) {
        guard let sharedDefaults = sharedDefaults else {
            print("❌ Failed to access shared UserDefaults")
            return
        }
        
        do {
            let encoder = JSONEncoder()
            let encodedData = try encoder.encode(data)
            sharedDefaults.set(encodedData, forKey: Keys.widgetData)
            sharedDefaults.set(Date(), forKey: Keys.lastWidgetUpdate)
            print("✅ Saved widget data successfully")
        } catch {
            print("❌ Error encoding widget data: \(error)")
        }
    }
    
    /// Get widget data for display
    func getWidgetData() -> WidgetData? {
        guard let sharedDefaults = sharedDefaults,
              let data = sharedDefaults.data(forKey: Keys.widgetData) else {
            print("❌ No widget data found")
            return nil
        }
        
        do {
            let decoder = JSONDecoder()
            let widgetData = try decoder.decode(WidgetData.self, from: data)
            print("✅ Retrieved widget data successfully")
            return widgetData
        } catch {
            print("❌ Error decoding widget data: \(error)")
            return nil
        }
    }
    
    /// Get last update time
    func getLastUpdateTime() -> Date? {
        return sharedDefaults?.object(forKey: Keys.lastWidgetUpdate) as? Date
    }
    
    // MARK: - Refresh State
    
    /// Set whether a refresh is in progress (for widget UI feedback)
    func setRefreshing(_ refreshing: Bool) {
        sharedDefaults?.set(refreshing, forKey: Keys.isRefreshing)
    }
    
    /// Check if a refresh is currently in progress
    func isRefreshing() -> Bool {
        return sharedDefaults?.bool(forKey: Keys.isRefreshing) ?? false
    }
    
    /// Update last refresh time (for rate limiting)
    func updateLastRefreshTime() {
        guard let sharedDefaults = sharedDefaults else {
            print("\u{274C} Failed to access shared UserDefaults")
            return
        }
        sharedDefaults.set(Date(), forKey: Keys.lastWidgetUpdate)
    }
    
    // MARK: - Commute Widget Data
    
    /// Save commute plan data for widget display
    func saveCommuteData(_ data: CommuteWidgetData) {
        guard let sharedDefaults = sharedDefaults else { return }
        
        do {
            let encoded = try JSONEncoder().encode(data)
            sharedDefaults.set(encoded, forKey: Keys.commuteWidgetData)
        } catch {
            print("Error encoding commute widget data: \(error)")
        }
    }
    
    /// Get commute plan data for widget display
    func getCommuteData() -> CommuteWidgetData? {
        guard let sharedDefaults = sharedDefaults,
              let data = sharedDefaults.data(forKey: Keys.commuteWidgetData) else {
            return nil
        }
        
        do {
            return try JSONDecoder().decode(CommuteWidgetData.self, from: data)
        } catch {
            return nil
        }
    }
    
    /// Clear commute data (when no active commute)
    func clearCommuteData() {
        sharedDefaults?.removeObject(forKey: Keys.commuteWidgetData)
    }
    
    // MARK: - Cached Destinations (for widget direction picker)
    
    /// Save observed destinations for a route+stop pair so the widget config
    /// picker can display them instantly without a network call.
    func saveDestinations(_ destinations: [String], forRouteId routeId: String, stopId: String) {
        guard let sharedDefaults else { return }
        
        // Read existing map, merge new data, write back
        var map = getAllCachedDestinations()
        let key = "\(routeId)|\(stopId)"
        
        // Merge: keep any previously-seen destinations and add new ones
        var existing = Set(map[key] ?? [])
        existing.formUnion(destinations)
        map[key] = existing.sorted()
        
        do {
            let data = try JSONEncoder().encode(map)
            sharedDefaults.set(data, forKey: Keys.cachedDestinations)
        } catch {
            print("❌ Error saving cached destinations: \(error)")
        }
    }
    
    /// Read cached destinations for a specific route+stop.
    func getDestinations(forRouteId routeId: String, stopId: String) -> [String] {
        let map = getAllCachedDestinations()
        return map["\(routeId)|\(stopId)"] ?? []
    }
    
    /// Read the full destination cache (internal helper).
    private func getAllCachedDestinations() -> [String: [String]] {
        guard let sharedDefaults,
              let data = sharedDefaults.data(forKey: Keys.cachedDestinations) else {
            return [:]
        }
        return (try? JSONDecoder().decode([String: [String]].self, from: data)) ?? [:]
    }
    
    // MARK: - Favorites (mirrored to App Group for widget access)
    
    /// Mirror the favorites list into the App Group so the widget can read them.
    /// Called by UserSettingsManager whenever favorites change.
    func saveFavorites(_ favorites: [Favorite]) {
        guard let sharedDefaults else { return }
        do {
            let data = try JSONEncoder().encode(favorites)
            sharedDefaults.set(data, forKey: Keys.favorites)
        } catch {
            print("❌ Error mirroring favorites to App Group: \(error)")
        }
    }
    
    /// Read the mirrored favorites list. Used by the widget extension.
    func getFavorites() -> [Favorite] {
        guard let sharedDefaults,
              let data = sharedDefaults.data(forKey: Keys.favorites) else {
            return []
        }
        return (try? JSONDecoder().decode([Favorite].self, from: data)) ?? []
    }
    
    // MARK: - Carousel Widget Active Index
    
    /// The index into the favorites array currently displayed by the carousel widget.
    func getActiveFavoriteIndex() -> Int {
        sharedDefaults?.integer(forKey: Keys.activeFavoriteIndex) ?? 0
    }
    
    /// Advance to the next favorite, wrapping around at the end.
    func advanceActiveFavoriteIndex() {
        let favorites = getFavorites()
        guard !favorites.isEmpty else { return }
        let current = getActiveFavoriteIndex()
        let next = (current + 1) % favorites.count
        sharedDefaults?.set(next, forKey: Keys.activeFavoriteIndex)
        print("🔄 Carousel advanced to favorite index \(next) of \(favorites.count)")
    }
    
    /// Get the currently-active favorite for the carousel widget.
    func getActiveFavorite() -> Favorite? {
        let favorites = getFavorites()
        guard !favorites.isEmpty else { return nil }
        let index = min(getActiveFavoriteIndex(), favorites.count - 1)
        return favorites[index]
    }
    
    // MARK: - Carousel Widget Pre-fetched Data
    
    /// Save grouped arrival data for the carousel widget (keyed by favorite ID).
    func saveCarouselData(_ data: CarouselWidgetData) {
        guard let sharedDefaults else { return }
        do {
            let encoded = try JSONEncoder().encode(data)
            sharedDefaults.set(encoded, forKey: Keys.carouselWidgetData)
        } catch {
            print("❌ Error saving carousel data: \(error)")
        }
    }
    
    func getCarouselData() -> CarouselWidgetData? {
        guard let sharedDefaults,
              let data = sharedDefaults.data(forKey: Keys.carouselWidgetData) else { return nil }
        return try? JSONDecoder().decode(CarouselWidgetData.self, from: data)
    }
    
} // <-- Closing the SharedDataManager class here

// MARK: - Live Activity Attributes
// Defined here (in the shared file compiled into both targets) so LiveActivityManager
// in the main app and MBTAWidgetLiveActivity in the widget extension can both use it.

import ActivityKit

/// Fixed data attached to a Live Activity at creation — cannot change while it runs.
struct MBTALiveActivityAttributes: ActivityAttributes {
    
    let routeId: String
    let routeName: String
    let stopName: String
    /// Optional destination filter (e.g. "Medford/Tufts"). nil = show all directions.
    let filteredDestination: String?
    
    struct ContentState: Codable, Hashable {
        
        struct LiveArrival: Codable, Hashable {
            let destination: String
            let minutesUntil: Int
            let arrivalTime: Date
            let isRealTime: Bool
        }
        
        /// Up to 3 upcoming arrivals, sorted by time
        let arrivals: [LiveArrival]
        
        /// When the state was last pushed
        let updatedAt: Date

        var nextArrival: LiveArrival? { arrivals.first }
    }
}

// MARK: - Live Activity Codable (epoch-seconds dates)
//
// The Live Activity is updated over ActivityKit remote push (see
// LiveActivityManager: pushType: .token). Apple decodes the APNs
// `content-state` into ContentState with a plain JSONDecoder, and Swift's
// default `Date` strategy (`.deferredToDate`) expects seconds-since-2001 — an
// awkward, error-prone number for the Go pusher to emit. These explicit
// implementations pin both dates to Unix epoch seconds so the server (Go's
// time.Unix) and the client agree exactly, whether the state arrives via
// remote push or the app's own foreground `activity.update(...)`. Declared in
// extensions so the memberwise initializers (used by previews and the
// foreground path) are still synthesized.

extension MBTALiveActivityAttributes.ContentState.LiveArrival {
    enum CodingKeys: String, CodingKey {
        case destination, minutesUntil, arrivalTime, isRealTime
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.destination = try c.decode(String.self, forKey: .destination)
        self.minutesUntil = try c.decode(Int.self, forKey: .minutesUntil)
        self.arrivalTime = Date(timeIntervalSince1970: try c.decode(Double.self, forKey: .arrivalTime))
        self.isRealTime = try c.decode(Bool.self, forKey: .isRealTime)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(destination, forKey: .destination)
        try c.encode(minutesUntil, forKey: .minutesUntil)
        try c.encode(arrivalTime.timeIntervalSince1970, forKey: .arrivalTime)
        try c.encode(isRealTime, forKey: .isRealTime)
    }
}

extension MBTALiveActivityAttributes.ContentState {
    enum CodingKeys: String, CodingKey {
        case arrivals, updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.arrivals = try c.decode([LiveArrival].self, forKey: .arrivals)
        self.updatedAt = Date(timeIntervalSince1970: try c.decode(Double.self, forKey: .updatedAt))
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(arrivals, forKey: .arrivals)
        try c.encode(updatedAt.timeIntervalSince1970, forKey: .updatedAt)
    }
}

// MARK: - Favorite Model
// Defined here (in the shared file) so both the main app and widget extension
// can use it without duplication. Favorite.swift in the main app target imports
// this definition via the shared compilation.

/// Represents a saved favorite route/stop combination
struct Favorite: Identifiable, Codable, Hashable {
    let id: UUID
    let routeId: String
    let routeName: String
    let stopId: String
    let stopName: String
    let nickname: String?
    let dateCreated: Date
    
    init(
        id: UUID = UUID(),
        routeId: String,
        routeName: String,
        stopId: String,
        stopName: String,
        nickname: String? = nil,
        dateCreated: Date = Date()
    ) {
        self.id = id
        self.routeId = routeId
        self.routeName = routeName
        self.stopId = stopId
        self.stopName = stopName
        self.nickname = nickname
        self.dateCreated = dateCreated
    }
    
    /// Display name for the favorite (nickname or default)
    var displayName: String {
        nickname ?? "\(routeName) - \(stopName)"
    }
}

// MARK: - Widget Data Model

/// Data structure for widget display
struct WidgetData: Codable {
    let routeId: String
    let routeName: String
    let stopName: String
    let arrivals: [WidgetArrival]  // Changed from nextArrival to arrivals array
    let timestamp: Date
    
    struct WidgetArrival: Codable {
        let destination: String
        let arrivalTime: Date
        let minutesUntil: Int
    }
    
    // Convenience property for backward compatibility
    var nextArrival: WidgetArrival? {
        arrivals.first
    }
}

// MARK: - Commute Widget Data Model

/// Data structure for commute info displayed in widgets
struct CommuteWidgetData: Codable {
    let commuteName: String
    let leaveByTime: Date
    let stationName: String
    let routeId: String
    let trainTime: Date?
    let trainDestination: String?
    let totalTravelMinutes: Int
    let minutesUntilLeave: Int
    let isRealTime: Bool       // Whether the train time is from live prediction
    let timestamp: Date
}

// MARK: - Carousel Widget Data Model

/// Pre-fetched arrival data for the Favorites Carousel widget.
/// Keyed by favorite ID so a single cache entry covers all stops.
struct CarouselWidgetData: Codable {
    
    /// One stop's grouped arrival data
    struct StopData: Codable {
        let favoriteId: String       // UUID string of the Favorite
        let routeId: String
        let routeName: String
        let stopName: String
        let timestamp: Date
        
        /// Arrivals grouped by destination (headsign).
        /// Each group contains up to 3 upcoming times for that destination.
        let groups: [DestinationGroup]
        
        struct DestinationGroup: Codable {
            let destination: String
            /// Up to 3 arrival times for this destination, sorted ascending
            let upcomingTimes: [ArrivalTime]
            
            struct ArrivalTime: Codable {
                let arrivalDate: Date
                let minutesUntil: Int
                let isRealTime: Bool
            }
        }
    }
    
    /// All pre-fetched stops, in the same order as the favorites list
    let stops: [StopData]
    let fetchedAt: Date
}
