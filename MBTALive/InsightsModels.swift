//
//  InsightsModels.swift
//  MBTALive
//
//  Models for the platform's insights-api (mbtalive-platform/services/insights-api) —
//  a small read-only HTTP API over the Postgres tables the backend's sink-writer
//  service populates from the Kafka pipeline. Not part of the MBTA V3 API models
//  in MBTAModels.swift.
//

import Foundation

struct RoutePerformance: Codable, Identifiable {
    let routeId: String
    let onTimePct: Double

    var id: String { routeId }

    enum CodingKeys: String, CodingKey {
        case routeId = "route_id"
        case onTimePct = "on_time_pct"
    }
}

/// A recorded delay from the backend's delay-detector service. Named
/// `PlatformDelayEvent` (not `DelayEvent`) to make clear this comes from the
/// platform's own Postgres store, not a live MBTA API response.
struct PlatformDelayEvent: Codable, Identifiable {
    let routeId: String
    let tripId: String
    let stopId: String
    let directionId: Int
    let delaySeconds: Int
    let severity: String
    let time: Date

    var id: String { "\(tripId)-\(stopId)-\(time.timeIntervalSince1970)" }

    enum CodingKeys: String, CodingKey {
        case routeId = "route_id"
        case tripId = "trip_id"
        case stopId = "stop_id"
        case directionId = "direction_id"
        case delaySeconds = "delay_seconds"
        case severity
        case time
    }

    var delayMinutes: Int {
        delaySeconds / 60
    }
}
