//
//  AccountModels.swift
//  MBTALive
//
//  Wire types for account-service, duplicated against
//  mbtalive-platform/services/account-service/internal/account.Commute
//  rather than shared - the same rule this platform follows between an
//  iOS app and a Go service (see InsightsModels.swift).
//

import Foundation

// MARK: - Session

struct SessionTokens: Codable {
    let accessToken: String
    let refreshToken: String
    let expiresIn: Int

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
    }
}

/// What's actually persisted in the Keychain - the tokens plus a locally
/// computed expiry, so AuthViewModel can tell "still fresh" from "needs a
/// refresh" without decoding the JWT itself.
struct StoredSession: Codable {
    var accessToken: String
    var refreshToken: String
    var accessTokenExpiresAt: Date

    init(tokens: SessionTokens, issuedAt: Date = Date()) {
        self.accessToken = tokens.accessToken
        self.refreshToken = tokens.refreshToken
        self.accessTokenExpiresAt = issuedAt.addingTimeInterval(TimeInterval(tokens.expiresIn))
    }

    /// A minute of slack so a request doesn't start with a token that
    /// expires mid-flight.
    var isAccessTokenFresh: Bool {
        Date().addingTimeInterval(60) < accessTokenExpiresAt
    }
}

// MARK: - Commute sync DTO

struct LiveActivityWindowSyncDTO: Codable {
    var startHour: Int
    var startMinute: Int
    var endHour: Int
    var endMinute: Int
    var activeDays: [Int]

    enum CodingKeys: String, CodingKey {
        case startHour = "start_hour"
        case startMinute = "start_minute"
        case endHour = "end_hour"
        case endMinute = "end_minute"
        case activeDays = "active_days"
    }
}

struct CommuteSyncDTO: Codable {
    var id: String
    var name: String
    var routeId: String
    var routeName: String
    var stopId: String
    var stopName: String
    var directionId: Int
    var directionName: String
    var arrivalHour: Int
    var arrivalMinute: Int
    var totalTravelMinutes: Int
    var notifyMinutesBefore: Int
    var activeDays: [Int]
    var isEnabled: Bool
    var liveActivityWindow: LiveActivityWindowSyncDTO?
    var createdAt: Date
    var updatedAt: Date

    enum CodingKeys: String, CodingKey {
        case id, name
        case routeId = "route_id"
        case routeName = "route_name"
        case stopId = "stop_id"
        case stopName = "stop_name"
        case directionId = "direction_id"
        case directionName = "direction_name"
        case arrivalHour = "arrival_hour"
        case arrivalMinute = "arrival_minute"
        case totalTravelMinutes = "total_travel_minutes"
        case notifyMinutesBefore = "notify_minutes_before"
        case activeDays = "active_days"
        case isEnabled = "is_enabled"
        case liveActivityWindow = "live_activity_window"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

// MARK: - Conversions between the app's Commute model and the sync wire shape

extension Commute {
    var syncDTO: CommuteSyncDTO {
        CommuteSyncDTO(
            id: id.uuidString,
            name: name,
            routeId: routeId,
            routeName: routeName,
            stopId: stopId,
            stopName: stopName,
            directionId: directionId,
            directionName: directionName,
            arrivalHour: arrivalTime.hour ?? 0,
            arrivalMinute: arrivalTime.minute ?? 0,
            totalTravelMinutes: totalTravelMinutes,
            notifyMinutesBefore: notifyMinutesBefore,
            activeDays: activeDays.map { $0.rawValue }.sorted(),
            isEnabled: isEnabled,
            liveActivityWindow: liveActivityWindow?.syncDTO,
            createdAt: dateCreated,
            updatedAt: Date()
        )
    }

    /// Builds a Commute from what the server returned - used to replace the
    /// local cache after a pull sync (see CommuteManager.syncFromServer).
    init(fromSync dto: CommuteSyncDTO) {
        self.init(
            id: UUID(uuidString: dto.id) ?? UUID(),
            name: dto.name,
            routeId: dto.routeId,
            routeName: dto.routeName,
            stopId: dto.stopId,
            stopName: dto.stopName,
            directionId: dto.directionId,
            directionName: dto.directionName,
            arrivalTime: DateComponents(hour: dto.arrivalHour, minute: dto.arrivalMinute),
            totalTravelMinutes: dto.totalTravelMinutes,
            notifyMinutesBefore: dto.notifyMinutesBefore,
            activeDays: Set(dto.activeDays.compactMap { Weekday(rawValue: $0) }),
            isEnabled: dto.isEnabled,
            liveActivityWindow: dto.liveActivityWindow?.toModel(),
            dateCreated: dto.createdAt
        )
    }
}

extension LiveActivityWindow {
    var syncDTO: LiveActivityWindowSyncDTO {
        LiveActivityWindowSyncDTO(
            startHour: startTime.hour ?? 0,
            startMinute: startTime.minute ?? 0,
            endHour: endTime.hour ?? 0,
            endMinute: endTime.minute ?? 0,
            activeDays: activeDays.map { $0.rawValue }.sorted()
        )
    }
}

extension LiveActivityWindowSyncDTO {
    func toModel() -> LiveActivityWindow {
        LiveActivityWindow(
            startTime: DateComponents(hour: startHour, minute: startMinute),
            endTime: DateComponents(hour: endHour, minute: endMinute),
            activeDays: Set(activeDays.compactMap { Weekday(rawValue: $0) })
        )
    }
}
