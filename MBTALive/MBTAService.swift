//
//  MBTAService.swift
//  MBTALive
//
//  Created by Akshay M R on 11/10/25.
//
//  Client for the platform's transit-api Backend-for-Frontend. The app talks
//  ONLY to our own /v1 contract here - never to MBTA's v3 API directly. The
//  MBTA API key lives server-side in transit-api (not in the app), and every
//  device shares transit-api's cache + one rate-limit budget.
//
//  Base URL comes from Info.plist (`TransitAPIBaseURL`), falling back to a
//  localhost port-forward target - same pattern as InsightsService. For a real
//  device this needs transit-api reachable (port-forward on the same machine
//  as the Simulator, or an Ingress for a physical device).
//

import Foundation
import CoreLocation

class MBTAService {
    /// transit-api base URL (our BFF). See ServiceConfig.
    private var baseURL: String { ServiceConfig.transitAPI }

    // MARK: - Networking

    /// GET a /v1 path and decode the JSON body into `T`.
    private func get<T: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> T {
        guard var components = URLComponents(string: baseURL + path) else {
            throw MBTAError.invalidURL
        }
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw MBTAError.invalidURL }

        var request = URLRequest(url: url)
        // App Attest assertion when enabled; a no-op (nil) in the Simulator or
        // when the feature is off, so the request goes out unchanged.
        if let headers = await AppAttestManager.shared.attestHeaders() {
            for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        }

        let data = try await HTTPClient.data(for: request, mapTransportError: handleNetworkError)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw MBTAError.decodingError(String(describing: error))
        }
    }

    private func handleNetworkError(_ error: Error) -> MBTAError {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .dataNotAllowed:
                return .noInternetConnection
            case .timedOut:
                return .timeout
            default:
                return .unknown(error)
            }
        }
        return .unknown(error)
    }

    // MARK: - /v1 wire shapes (owned contract - see transit-api/openapi.yaml)

    private struct V1Arrival: Decodable {
        let id: String
        let routeId: String
        let tripId: String
        let stopId: String
        let directionId: Int
        let destination: String
        let arrivalTime: String?
        let departureTime: String?
        let realTime: Bool

        enum CodingKeys: String, CodingKey {
            case id, destination
            case routeId = "route_id"
            case tripId = "trip_id"
            case stopId = "stop_id"
            case directionId = "direction_id"
            case arrivalTime = "arrival_time"
            case departureTime = "departure_time"
            case realTime = "real_time"
        }
    }

    private struct V1Route: Decodable {
        let id: String
        let longName: String
        let shortName: String
        let type: Int

        enum CodingKeys: String, CodingKey {
            case id, type
            case longName = "long_name"
            case shortName = "short_name"
        }
    }

    private struct V1Stop: Decodable {
        let id: String
        let name: String
        let latitude: Double?
        let longitude: Double?
    }

    private struct V1Alert: Decodable {
        let id: String
        let header: String
        let description: String?
        let effect: String
        let routeIds: [String]
        let stopIds: [String]

        enum CodingKeys: String, CodingKey {
            case id, header, description, effect
            case routeIds = "route_ids"
            case stopIds = "stop_ids"
        }
    }

    private func parseDate(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        return RFC3339.date(from: raw)
    }

    // MARK: - Mapping (/v1 shapes -> app domain models)

    private func toArrival(_ v: V1Arrival) -> TrainArrival? {
        guard let date = parseDate(v.arrivalTime) ?? parseDate(v.departureTime) else { return nil }
        return TrainArrival(
            id: v.id,
            arrivalTime: date,
            routeId: v.routeId,
            destination: v.destination,
            directionId: v.directionId,
            tripId: v.tripId,
            isRealTime: v.realTime,
            stopSequence: nil
        )
    }

    private func toRouteInfo(_ v: V1Route) -> RouteInfo {
        RouteInfo(id: v.id, attributes: RouteAttributes(
            longName: v.longName,
            shortName: v.shortName.isEmpty ? nil : v.shortName,
            type: v.type
        ))
    }

    private func toStopInfo(_ v: V1Stop) -> StopInfo {
        StopInfo(id: v.id, attributes: StopAttributes(
            name: v.name,
            latitude: v.latitude,
            longitude: v.longitude
        ))
    }

    private func toServiceAlert(_ v: V1Alert) -> ServiceAlert? {
        let header = v.header.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !header.isEmpty else { return nil }
        return ServiceAlert(
            id: v.id,
            header: header,
            description: v.description?.trimmingCharacters(in: .whitespacesAndNewlines),
            severity: alertSeverity(for: v.effect),
            affectedRouteIds: v.routeIds,
            affectedStopIds: v.stopIds
        )
    }

    private func alertSeverity(for effect: String?) -> AlertSeverity {
        switch effect?.uppercased() {
        case "NO_SERVICE", "SUSPENSION", "CANCELLATION":
            return .severe
        case "DELAY", "SIGNIFICANT_DELAYS", "DETOUR",
             "SHUTTLE", "STOP_MOVED", "SERVICE_CHANGE":
            return .moderate
        default:
            return .minor
        }
    }

    // MARK: - Routes & Stops

    func fetchRoutes() async throws -> [RouteInfo] {
        let routes: [V1Route] = try await get("/v1/routes")
        return routes.map(toRouteInfo)
    }

    func fetchStops(routeId: String) async throws -> [StopInfo] {
        let stops: [V1Stop] = try await get("/v1/stops", query: [URLQueryItem(name: "route_id", value: routeId)])
        return stops.map(toStopInfo)
    }

    // MARK: - Arrivals (predictions + schedule fallback)

    /// Live predictions for a stop, with scheduled arrivals filling in any
    /// trips that have no live prediction yet. The server owns destination
    /// resolution and the MBTA integration; this just merges + sorts.
    func fetchArrivals(stopId: String, routeId: String? = nil) async throws -> [TrainArrival] {
        let predictions = try await fetchPredictions(stopId: stopId, routeId: routeId)

        // Schedule fallback is best-effort - a broken schedule fetch must never
        // block the (more important) live predictions from showing.
        let schedules = (try? await fetchSchedules(stopId: stopId, routeId: routeId)) ?? []

        return ArrivalMerger.merge(live: predictions, schedules: schedules)
    }

    private func fetchPredictions(stopId: String, routeId: String?) async throws -> [TrainArrival] {
        var query = [URLQueryItem(name: "stop_id", value: stopId)]
        if let routeId { query.append(URLQueryItem(name: "route_id", value: routeId)) }
        let arrivals: [V1Arrival] = try await get("/v1/predictions", query: query)
        return arrivals.compactMap(toArrival)
    }

    func fetchSchedules(stopId: String, routeId: String? = nil) async throws -> [TrainArrival] {
        var query = [URLQueryItem(name: "stop_id", value: stopId)]
        if let routeId { query.append(URLQueryItem(name: "route_id", value: routeId)) }
        let arrivals: [V1Arrival] = try await get("/v1/schedules", query: query)
        return arrivals.compactMap(toArrival)
    }

    // MARK: - All Stops (24h disk cache for nearest-stop / search)

    private var allStopsCacheURL: URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("mbta_all_stops.json")
    }
    let allStopsCacheDateKey = "allStopsCacheDate"
    private let allStopsCacheMaxAge: TimeInterval = 24 * 60 * 60  // 24 hours

    func fetchAllStops() async throws -> [StopInfo] {
        if let cacheDate = UserDefaults.standard.object(forKey: allStopsCacheDateKey) as? Date,
           Date().timeIntervalSince(cacheDate) < allStopsCacheMaxAge,
           let cachedStops = loadStopsFromCache() {
            // Warm the cache in the background for the next launch.
            Task.detached(priority: .background) { [weak self] in
                _ = try? await self?.fetchAndCacheAllStops()
            }
            return cachedStops
        }
        return try await fetchAndCacheAllStops()
    }

    private func fetchAndCacheAllStops() async throws -> [StopInfo] {
        let stops: [V1Stop] = try await get("/v1/stops")
        let mapped = stops.map(toStopInfo)
        writeStopsCache(mapped)
        return mapped
    }

    private func loadStopsFromCache() -> [StopInfo]? {
        guard let data = try? Data(contentsOf: allStopsCacheURL) else { return nil }
        return try? JSONDecoder().decode([StopInfo].self, from: data)
    }

    private func writeStopsCache(_ stops: [StopInfo]) {
        guard let data = try? JSONEncoder().encode(stops) else { return }
        do {
            try data.write(to: allStopsCacheURL, options: .atomic)
            UserDefaults.standard.set(Date(), forKey: allStopsCacheDateKey)
        } catch {
            print("🗂️ Failed to write stops cache: \(error.localizedDescription)")
        }
    }

    func invalidateStopsCache() {
        UserDefaults.standard.removeObject(forKey: allStopsCacheDateKey)
        try? FileManager.default.removeItem(at: allStopsCacheURL)
    }

    // MARK: - Service Alerts

    /// Active alerts for the given stop IDs (comma-separated) and routes.
    /// transit-api forwards these to MBTA's list-accepting filters.
    func fetchAlerts(stopIds: String, routeIds: [String]) async throws -> [ServiceAlert] {
        var query = [URLQueryItem(name: "stop_id", value: stopIds)]
        if !routeIds.isEmpty {
            query.append(URLQueryItem(name: "route_id", value: routeIds.joined(separator: ",")))
        }
        let alerts: [V1Alert] = try await get("/v1/alerts", query: query)
        return alerts.compactMap(toServiceAlert)
    }

    // MARK: - Nearest Stop

    func findNearestStop(to location: CLLocation) async throws -> (stop: StopInfo, distance: Double)? {
        let allStops = try await fetchAllStops()

        var nearestStop: StopInfo?
        var shortestDistance: Double = .infinity

        for stop in allStops {
            guard let coordinate = stop.coordinate else { continue }
            let stopLocation = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
            let distance = location.distance(from: stopLocation)
            if distance < shortestDistance {
                shortestDistance = distance
                nearestStop = stop
            }
        }

        guard let stop = nearestStop else { return nil }
        return (stop, shortestDistance)
    }
}

enum MBTAError: Error, Equatable {
    case invalidURL
    case noInternetConnection
    case serverError(statusCode: Int)
    case decodingError(String)
    case timeout
    case unauthorized
    case unknown(Error)

    static func == (lhs: MBTAError, rhs: MBTAError) -> Bool {
        switch (lhs, rhs) {
        case (.invalidURL, .invalidURL): return true
        case (.noInternetConnection, .noInternetConnection): return true
        case (.timeout, .timeout): return true
        case (.unauthorized, .unauthorized): return true
        case (.serverError(let a), .serverError(let b)): return a == b
        case (.decodingError(let a), .decodingError(let b)): return a == b
        case (.unknown, .unknown): return true
        default: return false
        }
    }

    var userMessage: String {
        switch self {
        case .invalidURL:
            return "Invalid request. Please try again."
        case .unauthorized:
            return "Please sign in again to sync your commutes."
        case .noInternetConnection:
            return "No internet connection. Please check your network settings."
        case .serverError(let code):
            if code == 429 {
                return "Too many requests. Please wait a moment and try again."
            } else if code >= 500 {
                return "The transit service is experiencing issues. Please try again later."
            } else {
                return "Server error (\(code)). Please try again."
            }
        case .decodingError:
            return "Unable to process data. Please try again."
        case .timeout:
            return "Request timed out. Please check your connection and try again."
        case .unknown:
            return "An unexpected error occurred. Please try again."
        }
    }
}
