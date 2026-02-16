//
//  LiveActivityPushService.swift
//  MBTALive
//
//  Registers a running Live Activity's ActivityKit push token (and the
//  route/stop context needed to build updates) with the platform's
//  apns-pusher service, and deregisters it when the activity ends.
//
//  WHY THIS EXISTS: a Live Activity started with `pushType: .token` can only
//  be updated while the app is suspended/locked by a *remote* APNs push from a
//  server — the app's own `activity.update(...)` stops firing the moment the
//  app leaves the foreground. The pusher
//  service consumes MBTA predictions and pushes ContentState updates to APNs
//  for every token registered here.
//
//  Reachability mirrors InsightsService exactly: cluster-internal service,
//  reached via `kubectl -n mbtalive port-forward
//  svc/apns-pusher 8090:8080`. Base URL overridable via the
//  `ApnsPusherBaseURL` Info.plist key.
//

import Foundation

struct LiveActivityPushService {

    /// Context the pusher needs to build ContentState for this activity.
    /// Mirrors the Go service's registerRequest JSON (snake_case).
    struct Registration: Encodable {
        let activityId: String
        let pushToken: String
        let routeId: String
        let routeName: String
        let stopId: String
        let stopName: String
        /// Display label applied to each arrival (e.g. the branch/headsign).
        /// nil when the activity shows all directions.
        let destinationLabel: String?
        /// MBTA direction_id to filter predictions by, or -1 for all directions.
        let directionId: Int
        /// Seconds after which iOS should dim the activity if no push arrives.
        let staleAfterSeconds: Int

        enum CodingKeys: String, CodingKey {
            case activityId = "activity_id"
            case pushToken = "push_token"
            case routeId = "route_id"
            case routeName = "route_name"
            case stopId = "stop_id"
            case stopName = "stop_name"
            case destinationLabel = "destination_label"
            case directionId = "direction_id"
            case staleAfterSeconds = "stale_after_seconds"
        }
    }

    private var baseURL: String { ServiceConfig.apnsPusher }

    /// Register (or re-register, on token rotation) an activity's push token.
    /// Best-effort: a failure here just means the activity won't receive remote
    /// updates — it is logged, not surfaced, so it never blocks the UI.
    func register(_ registration: Registration) async {
        guard let url = URL(string: baseURL + "/v1/live-activity/registrations") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        do {
            request.httpBody = try JSONEncoder().encode(registration)
            let (_, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                print("⚡ push register got HTTP \(http.statusCode)")
            } else {
                print("⚡ push token registered for activity \(registration.activityId)")
            }
        } catch {
            print("⚡ push register failed: \(error)")
        }
    }

    /// Deregister an activity so the pusher stops sending it updates and frees
    /// its token slot. Called when the activity ends.
    func deregister(activityId: String) async {
        guard let encoded = activityId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: baseURL + "/v1/live-activity/registrations/" + encoded) else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        do {
            _ = try await URLSession.shared.data(for: request)
            print("⚡ push token deregistered for activity \(activityId)")
        } catch {
            print("⚡ push deregister failed: \(error)")
        }
    }
}
