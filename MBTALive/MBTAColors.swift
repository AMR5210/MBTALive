//
//  MBTAColors.swift
//  MBTALive
//
//  Created by Akshay M R on 11/19/25.
//

import SwiftUI

/// MBTA official route colors
struct MBTAColors {
    
    /// Get the color for a specific route ID
    static func color(for routeId: String) -> Color {
        switch routeId.lowercased() {
        case "red":
            return Color(red: 0.85, green: 0.11, blue: 0.14) // #DA1C24
        case "orange":
            return Color(red: 0.99, green: 0.58, blue: 0.20) // #FD8A33
        case "blue":
            return Color(red: 0.00, green: 0.34, blue: 0.61) // #00569C
        case "green", "green-b", "green-c", "green-d", "green-e":
            return Color(red: 0.00, green: 0.52, blue: 0.33) // #008554
        case "mattapan":
            return Color(red: 0.85, green: 0.11, blue: 0.14) // Same as Red
        case "silver":
            return Color(red: 0.55, green: 0.58, blue: 0.60) // #8C9496
        default:
            return Color.gray
        }
    }
    
    /// Get a display name for a route (handles Green Line branches)
    static func displayName(for routeId: String) -> String {
        switch routeId.lowercased() {
        case "green-b":
            return "Green Line B"
        case "green-c":
            return "Green Line C"
        case "green-d":
            return "Green Line D"
        case "green-e":
            return "Green Line E"
        default:
            return routeId
        }
    }
}

/// A view modifier to create a colored route badge
struct RouteBadge: ViewModifier {
    let routeId: String
    let size: BadgeSize
    
    enum BadgeSize {
        case small, medium, large
        
        var fontSize: CGFloat {
            switch self {
            case .small: return 10
            case .medium: return 12
            case .large: return 14
            }
        }
        
        var padding: CGFloat {
            switch self {
            case .small: return 4
            case .medium: return 6
            case .large: return 8
            }
        }
    }
    
    func body(content: Content) -> some View {
        content
            .font(.system(size: size.fontSize, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .padding(.horizontal, size.padding)
            .padding(.vertical, size.padding * 0.5)
            .background(MBTAColors.color(for: routeId))
            .clipShape(RoundedRectangle(cornerRadius: 4))
    }
}

extension View {
    func routeBadge(_ routeId: String, size: RouteBadge.BadgeSize = .medium) -> some View {
        modifier(RouteBadge(routeId: routeId, size: size))
    }
}
