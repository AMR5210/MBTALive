//
//  CycleFavoriteIntent.swift
//  MBTAWidget
//
//  Created by Akshay M R on 02/21/26.
//

import AppIntents
import WidgetKit

/// Advances the "active favorite" index in the Favorites Carousel widget.
/// Stored in the App Group so the widget extension and main app both see it.
struct CycleFavoriteIntent: AppIntent {
    
    static var title: LocalizedStringResource = "Next Favorite Stop"
    static var description = IntentDescription("Cycle to the next saved favorite stop in the widget")
    
    func perform() async throws -> some IntentResult {
        SharedDataManager.shared.advanceActiveFavoriteIndex()
        WidgetCenter.shared.reloadTimelines(ofKind: "MBTAFavoritesCarousel")
        return .result()
    }
}
