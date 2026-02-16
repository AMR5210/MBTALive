//
//  ServiceConfig.swift
//  MBTALive
//
//  Single source of truth for the backend base URLs the app talks to. Each is
//  read from Info.plist with a localhost port-forward fallback for the
//  Simulator.
//
//  The port defaults line up with scripts/dev-up.sh and the Info.plist comments:
//  transit-api 8082, insights-api 8080, account-service 8081, pusher 8090.
//

import Foundation

enum ServiceConfig {
    /// transit-api BFF (arrivals, predictions, SSE stream, App Attest).
    static var transitAPI: String { url(key: "TransitAPIBaseURL", fallback: "http://localhost:8082") }

    /// insights-api (Insights tab charts + AI summary).
    static var insightsAPI: String { url(key: "InsightsAPIBaseURL", fallback: "http://localhost:8080") }

    /// account-service (identity + per-user commute sync).
    static var accountService: String { url(key: "AccountServiceBaseURL", fallback: "http://localhost:8081") }

    /// apns-pusher (Live Activity push-token registration + APNs alert delivery).
    static var apnsPusher: String { url(key: "ApnsPusherBaseURL", fallback: "http://localhost:8090") }

    private static func url(key: String, fallback: String) -> String {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String,
              !value.isEmpty else {
            return fallback
        }
        return value
    }
}
