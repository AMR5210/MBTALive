//
//  RefreshCadence.swift
//  MBTALive
//
//  Three-tier refresh cadence that backs off as the user goes idle. SSE
//  streaming is push-based and unaffected by this; the tier only paces the
//  polling-fallback and schedule-refresh loops.
//

import Foundation

struct RefreshCadence {
    enum Tier: CustomStringConvertible {
        case active   // interacted within the last 2 minutes
        case idle     // 2-10 minutes since last interaction
        case dormant  // 10+ minutes since last interaction

        var description: String {
            switch self {
            case .active:  return "active"
            case .idle:    return "idle"
            case .dormant: return "dormant"
            }
        }

        /// Polling interval for the fallback loop when SSE is unavailable.
        var pollingInterval: TimeInterval {
            switch self {
            case .active:  return 30
            case .idle:    return 60
            case .dormant: return 120
            }
        }

        /// Schedule refresh interval (timetables change rarely, so back off further).
        var scheduleInterval: TimeInterval {
            switch self {
            case .active:  return 60
            case .idle:    return 90
            case .dormant: return 120
            }
        }
    }

    private var lastInteraction = Date()

    /// Reset to the active tier. Call on any deliberate user action.
    mutating func recordInteraction() {
        lastInteraction = Date()
    }

    /// The current tier based on time elapsed since the last interaction.
    var tier: Tier {
        switch Date().timeIntervalSince(lastInteraction) {
        case ..<120:  return .active
        case ..<600:  return .idle
        default:      return .dormant
        }
    }
}
