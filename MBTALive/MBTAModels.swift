//
//  MBTAModels.swift
//  MBTALive
//
//  Created by Akshay M R on 11/10/25.
//

import Foundation
import CoreLocation

// MARK: - Our simplified model for UI
struct TrainArrival: Identifiable {
    let id: String
    let arrivalTime: Date
    let routeId: String
    let destination: String
    let directionId: Int
    let tripId: String
    
    /// Whether this arrival is from real-time predictions (true) or the published schedule (false)
    let isRealTime: Bool
    
    /// Stop sequence at the user’s station for this trip.
    /// Used to calculate how many stops away the vehicle is.
    /// Only populated for real-time predictions — nil for scheduled arrivals.
    let stopSequence: Int?
    
    /// Whole minutes until arrival, measured from `now`. Prefer this when the
    /// result gets captured/serialized (widget + Live Activity snapshots) so a
    /// batch of arrivals share one consistent clock instead of each read seeing
    /// a slightly different `Date()`.
    func minutesUntilArrival(from now: Date) -> Int {
        let seconds = arrivalTime.timeIntervalSince(now)
        return max(0, Int(seconds / 60))
    }

    /// Live convenience for view code that recomputes on every render.
    var minutesUntilArrival: Int { minutesUntilArrival(from: Date()) }
    
    /// Formatted time string: "5 min" for under an hour, "1h 18m" for over an hour
    var formattedTime: String {
        let total = minutesUntilArrival
        if total > 59 {
            let hours = total / 60
            let mins = total % 60
            return mins > 0 ? "\(hours)h \(mins)m" : "\(hours)h"
        } else {
            return "\(total) min"
        }
    }
}

// MARK: - Route
struct RouteInfo: Codable, Identifiable, Hashable {
    let id: String
    let attributes: RouteAttributes
}

struct RouteAttributes: Codable, Hashable {
    let longName: String
    let shortName: String?
    let type: Int
    
    enum CodingKeys: String, CodingKey {
        case longName = "long_name"
        case shortName = "short_name"
        case type
    }
}

// MARK: - Stop
struct StopInfo: Codable, Identifiable, Hashable {
    let id: String
    let attributes: StopAttributes
    
    var coordinate: CLLocationCoordinate2D? {
        guard let lat = attributes.latitude,
              let lon = attributes.longitude else {
            return nil
        }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }
}

struct StopAttributes: Codable, Hashable {
    let name: String
    let latitude: Double?
    let longitude: Double?
}

// MARK: - Service Alerts

/// Severity level derived from the alert's `effect` field.
/// Drives banner colour and icon in the UI.
enum AlertSeverity: Int, Comparable {
    case minor    = 0  // Elevator/escalator outage, minor advisory
    case moderate = 1  // Delay, detour, shuttle replacement
    case severe   = 2  // Service suspended, cancellation
    
    static func < (lhs: AlertSeverity, rhs: AlertSeverity) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
    
    var color: String {
        switch self {
        case .minor:    return "yellow"
        case .moderate: return "orange"
        case .severe:   return "red"
        }
    }
    
    var iconName: String {
        switch self {
        case .minor:    return "info.circle.fill"
        case .moderate: return "exclamationmark.triangle.fill"
        case .severe:   return "xmark.octagon.fill"
        }
    }
}

/// A simplified service alert for display in the UI.
struct ServiceAlert: Identifiable {
    let id: String
    let header: String          // Short summary — always shown
    let description: String?    // Full text — shown when expanded
    let severity: AlertSeverity
    let affectedRouteIds: [String]
    let affectedStopIds: [String]
}

