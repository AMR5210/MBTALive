//
//  UserSettingsManager.swift
//  MBTALive
//
//  Created by Akshay M R on 11/16/25.
//

import Foundation

/// Manages user preferences and settings using UserDefaults
class UserSettingsManager {
    
    // MARK: - Singleton
    static let shared = UserSettingsManager()
    
    private let defaults = UserDefaults.standard
    
    // MARK: - Keys
    private enum Keys {
        static let lastRouteId = "lastSelectedRouteId"
        static let lastStopId = "lastSelectedStopId"
        static let favorites = "savedFavorites"
    }
    
    // MARK: - Initialization
    private init() {}
    
    // MARK: - Route Selection
    
    /// Save the last selected route ID
    func saveLastRoute(id: String) {
        defaults.set(id, forKey: Keys.lastRouteId)
    }
    
    /// Get the last selected route ID
    func getLastRouteId() -> String? {
        return defaults.string(forKey: Keys.lastRouteId)
    }
    
    // MARK: - Stop Selection
    
    /// Save the last selected stop ID
    func saveLastStop(id: String) {
        defaults.set(id, forKey: Keys.lastStopId)
    }
    
    /// Get the last selected stop ID
    func getLastStopId() -> String? {
        return defaults.string(forKey: Keys.lastStopId)
    }
    
    // MARK: - Favorites Management
    
    /// Get all saved favorites
    func getFavorites() -> [Favorite] {
        guard let data = defaults.data(forKey: Keys.favorites) else {
            return []
        }
        
        do {
            let decoder = JSONDecoder()
            let favorites = try decoder.decode([Favorite].self, from: data)
            return favorites.sorted { $0.dateCreated > $1.dateCreated }
        } catch {
            print("Error decoding favorites: \(error)")
            return []
        }
    }
    
    /// Save a new favorite
    func addFavorite(_ favorite: Favorite) {
        var favorites = getFavorites()
        
        // Check if this route/stop combo already exists
        if favorites.contains(where: { $0.routeId == favorite.routeId && $0.stopId == favorite.stopId }) {
            return // Already exists, don't add duplicate
        }
        
        favorites.append(favorite)
        saveFavorites(favorites)
    }
    
    /// Remove a favorite by ID
    func removeFavorite(id: UUID) {
        var favorites = getFavorites()
        favorites.removeAll { $0.id == id }
        saveFavorites(favorites)
    }
    
    /// Update a favorite's nickname
    func updateFavoriteNickname(id: UUID, nickname: String) {
        var favorites = getFavorites()
        
        if let index = favorites.firstIndex(where: { $0.id == id }) {
            let updatedFavorite = favorites[index]
            favorites[index] = Favorite(
                id: updatedFavorite.id,
                routeId: updatedFavorite.routeId,
                routeName: updatedFavorite.routeName,
                stopId: updatedFavorite.stopId,
                stopName: updatedFavorite.stopName,
                nickname: nickname.isEmpty ? nil : nickname,
                dateCreated: updatedFavorite.dateCreated
            )
            saveFavorites(favorites)
        }
    }
    
    /// Check if current selection is favorited
    func isFavorited(routeId: String, stopId: String) -> Bool {
        let favorites = getFavorites()
        return favorites.contains { $0.routeId == routeId && $0.stopId == stopId }
    }
    
    /// Private helper to save favorites array.
    /// Also mirrors to the App Group so the widget extension can read them.
    private func saveFavorites(_ favorites: [Favorite]) {
        do {
            let encoder = JSONEncoder()
            let data = try encoder.encode(favorites)
            defaults.set(data, forKey: Keys.favorites)
            // Keep App Group in sync so the widget configuration picker stays current
            SharedDataManager.shared.saveFavorites(favorites)
        } catch {
            print("Error encoding favorites: \(error)")
        }
    }
    
    // MARK: - Clear Data
    
    /// Clear all saved settings (useful for testing or reset feature)
    func clearAll() {
        defaults.removeObject(forKey: Keys.lastRouteId)
        defaults.removeObject(forKey: Keys.lastStopId)
        defaults.removeObject(forKey: Keys.favorites)
    }
}
