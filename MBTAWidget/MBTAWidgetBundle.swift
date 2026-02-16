//
//  MBTAWidgetBundle.swift
//  MBTAWidget
//
//  Created by Akshay M R on 11/21/25.
//

import WidgetKit
import SwiftUI

@main
struct MBTAWidgetBundle: WidgetBundle {
    var body: some Widget {
        MBTAWidget()
        MBTAFavoritesCarouselWidget()
        MBTAWidgetControl()
        MBTAWidgetLiveActivity()
    }
}
