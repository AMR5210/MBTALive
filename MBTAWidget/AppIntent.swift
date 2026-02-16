//
//  AppIntent.swift
//  MBTAWidget
//
//  Created by Akshay M R on 11/21/25.
//

import WidgetKit
import AppIntents

// MARK: - Favorite Entity

/// Represents one saved favorite stop — used as a widget configuration parameter.
struct FavoriteEntity: AppEntity {
    let id: String
    let displayName: String
    let stopId: String
    let stopName: String
    let routeId: String
    let routeName: String

    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Favorite Stop")
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(displayName)")
    }

    static var defaultQuery = FavoriteEntityQuery()
}

struct FavoriteEntityQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [FavoriteEntity] {
        SharedDataManager.shared.getFavorites()
            .filter { identifiers.contains($0.id.uuidString) }
            .map { FavoriteEntity(from: $0) }
    }

    func suggestedEntities() async throws -> [FavoriteEntity] {
        SharedDataManager.shared.getFavorites().map { FavoriteEntity(from: $0) }
    }
}

extension FavoriteEntity {
    init(from favorite: Favorite) {
        self.id          = favorite.id.uuidString
        self.displayName = favorite.displayName
        self.stopId      = favorite.stopId
        self.stopName    = favorite.stopName
        self.routeId     = favorite.routeId
        self.routeName   = favorite.routeName
    }
}

// MARK: - Widget Configuration Intent

struct FavoriteStopIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource { "Favorite Stop" }
    static var description: IntentDescription {
        IntentDescription("Show arrivals for a favorite stop in a specific direction.")
    }

    /// Which saved favorite to display
    @Parameter(title: "Favorite Stop")
    var favorite: FavoriteEntity?

    /// Direction filter — a plain String (destination name like "Alewife").
    /// Using String instead of AppEntity avoids the @IntentParameterDependency
    /// issues that cause the picker to close immediately in widget config UI.
    @Parameter(title: "Direction", optionsProvider: DirectionOptionsProvider())
    var direction: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Show \(\.$favorite) → \(\.$direction)")
    }
}

// MARK: - Direction Options Provider

/// Provides destination choices for the widget direction picker by reading
/// cached destinations from the App Group.
///
/// **Why cached instead of live API?**
/// `DynamicOptionsProvider` runs in the widget extension process during
/// configuration. iOS gives it a very short time budget (~2s). A network
/// call to the MBTA API often exceeds this, causing the picker to appear
/// empty or immediately close. Reading from UserDefaults is instant.
///
/// The main app populates this cache every time it fetches arrivals
/// (via `SharedDataManager.saveDestinations`).
struct DirectionOptionsProvider: DynamicOptionsProvider {

    @IntentParameterDependency<FavoriteStopIntent>(\.$favorite)
    var intentFavorite

    func results() async throws -> [String] {
        guard let fav = intentFavorite?.favorite else { return [] }
        
        let cached = SharedDataManager.shared.getDestinations(
            forRouteId: fav.routeId,
            stopId: fav.stopId
        )
        
        // Return cached destinations. If the cache is empty (user never
        // viewed this stop in the main app), return an empty list — the
        // widget will show all directions by default.
        return cached
    }
}
