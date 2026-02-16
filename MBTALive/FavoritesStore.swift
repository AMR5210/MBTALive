//
//  FavoritesStore.swift
//  MBTALive
//
//  Owns favorite-stop persistence and the "is this stop favorited" matching
//  rule. The ViewModel keeps the @Published `favorites`/`currentIsFavorited`
//  that views bind to and delegates the CRUD here, so the persistence +
//  matching logic lives in one testable place instead of being interleaved
//  with view state.
//

import Foundation

@MainActor
final class FavoritesStore {
    private(set) var favorites: [Favorite] = []

    init() {
        reload()
    }

    func reload() {
        favorites = UserSettingsManager.shared.getFavorites()
    }

    /// Favorites are matched by station name (a station can span several
    /// platform stop IDs), so this is the single definition of "favorited".
    func isFavorited(stopName: String) -> Bool {
        favorites.contains { $0.stopName == stopName }
    }

    func add(routeId: String, routeName: String, stop: StopInfo, nickname: String?) {
        let favorite = Favorite(
            routeId: routeId,
            routeName: routeName,
            stopId: stop.id,
            stopName: stop.attributes.name,
            nickname: nickname
        )
        UserSettingsManager.shared.addFavorite(favorite)
        reload()
    }

    func remove(stopName: String) {
        guard let favorite = favorites.first(where: { $0.stopName == stopName }) else { return }
        UserSettingsManager.shared.removeFavorite(id: favorite.id)
        reload()
    }
}
