//
//  CommuteEngine.swift
//  MBTALive
//
//  Created by Akshay M R on 02/08/26.
//

import Foundation

/// Calculates commute plans by finding trains around the user's leave-by time.
///
/// Core logic:
///   arrivalTime = when user must arrive at destination (e.g., 12:00 PM)
///   totalTravelMinutes = door-to-destination time (e.g., 60 min)
///   leaveByTime = arrivalTime - totalTravelMinutes (e.g., 11:00 AM)
///   notifyTime = leaveByTime - notifyMinutesBefore (e.g., 10:50 AM)
///
/// Then find 3 trains at the user's station in their direction:
///   - 2 trains departing BEFORE the leave-by time (earlier options)
///   - 1 train departing AFTER the leave-by time (fallback option)
struct CommuteEngine {
    
    /// The result of a commute calculation
    struct CommutePlan {
        let commute: Commute
        let leaveByTime: Date
        let notifyTime: Date
        let minutesUntilLeave: Int
        
        /// 3 trains around the leave-by time: 2 before deadline + 1 after
        let nearbyTrains: [TrainArrival]
        
        /// The recommended train (latest one before the leave-by deadline)
        var recommendedTrain: TrainArrival? {
            nearbyTrains.last(where: { $0.arrivalTime <= leaveByTime })
        }
        
        /// Whether this commute has already passed
        var hasPassed: Bool {
            minutesUntilLeave < -10
        }
        
        /// Time-of-day greeting
        var greeting: String {
            let hour = Calendar.current.component(.hour, from: Date())
            switch hour {
            case 5..<12:  return "Good morning"
            case 12..<17: return "Good afternoon"
            default:       return "Good evening"
            }
        }
        
        /// Formatted leave-by time (e.g., "11:00 AM")
        var leaveByFormatted: String {
            Self.timeFormatter.string(from: leaveByTime)
        }
        
        /// Formatted notify time
        var notifyFormatted: String {
            Self.timeFormatter.string(from: notifyTime)
        }
        
        /// Build the notification body with the 3 train times
        func notificationBody() -> String {
            let commute = self.commute
            
            if nearbyTrains.isEmpty {
                return "Leave by \(leaveByFormatted) to arrive on time. Check the app for train times."
            }
            
            let trainTimes = nearbyTrains.map { Self.timeFormatter.string(from: $0.arrivalTime) }
            let trainList = trainTimes.joined(separator: " · ")
            
            return "Trains to \(commute.directionName) from \(commute.stopName): \(trainList). Leave by \(leaveByFormatted) to arrive on time."
        }
        
        private static let timeFormatter = DateFormatter.mbtaClock
    }
    
    // MARK: - Core Calculation
    
    /// Calculate a commute plan with real train data.
    /// Finds 2 trains before and 1 train after the leave-by deadline.
    static func calculatePlan(for commute: Commute, trains: [TrainArrival]) -> CommutePlan? {
        let now = Date()
        
        guard let leaveByDate = commute.leaveByDate(on: now),
              let notifyDate = commute.notifyDate(on: now) else { return nil }
        
        let minutesUntilLeave = Int(leaveByDate.timeIntervalSince(now) / 60)
        
        // Filter trains to the user's direction only, and only future trains
        let directionTrains = trains
            .filter { $0.directionId == commute.directionId && $0.arrivalTime > now.addingTimeInterval(-60) }
            .sorted { $0.arrivalTime < $1.arrivalTime }
        
        // Find trains around the leave-by time:
        // - Up to 2 trains that depart BEFORE or AT the leave-by time
        // - 1 train that departs AFTER the leave-by time (fallback)
        let trainsBefore = directionTrains.filter { $0.arrivalTime <= leaveByDate }.suffix(2)
        let trainAfter = directionTrains.first(where: { $0.arrivalTime > leaveByDate })
        
        var nearbyTrains = Array(trainsBefore)
        if let after = trainAfter {
            nearbyTrains.append(after)
        }
        
        return CommutePlan(
            commute: commute,
            leaveByTime: leaveByDate,
            notifyTime: notifyDate,
            minutesUntilLeave: minutesUntilLeave,
            nearbyTrains: nearbyTrains
        )
    }
    
    /// Calculate a plan without train data (uses commute settings only).
    /// Used for the UI card when no trains are loaded yet.
    static func calculateEstimatedPlan(for commute: Commute) -> CommutePlan? {
        let now = Date()
        
        guard let leaveByDate = commute.leaveByDate(on: now),
              let notifyDate = commute.notifyDate(on: now) else { return nil }
        
        let minutesUntilLeave = Int(leaveByDate.timeIntervalSince(now) / 60)
        
        return CommutePlan(
            commute: commute,
            leaveByTime: leaveByDate,
            notifyTime: notifyDate,
            minutesUntilLeave: minutesUntilLeave,
            nearbyTrains: []
        )
    }
    
    /// Calculate plan for a specific future date (used for scheduling notifications days ahead).
    /// Uses schedule data, not live predictions.
    static func calculatePlanForDate(_ date: Date, commute: Commute, trains: [TrainArrival]) -> CommutePlan? {
        guard let leaveByDate = commute.leaveByDate(on: date),
              let notifyDate = commute.notifyDate(on: date) else { return nil }
        
        let minutesUntilLeave = Int(leaveByDate.timeIntervalSince(Date()) / 60)
        
        // Filter to direction and trains around the leave-by time on that day
        let directionTrains = trains
            .filter { $0.directionId == commute.directionId }
            .sorted { $0.arrivalTime < $1.arrivalTime }
        
        let trainsBefore = directionTrains.filter { $0.arrivalTime <= leaveByDate }.suffix(2)
        let trainAfter = directionTrains.first(where: { $0.arrivalTime > leaveByDate })
        
        var nearbyTrains = Array(trainsBefore)
        if let after = trainAfter {
            nearbyTrains.append(after)
        }
        
        return CommutePlan(
            commute: commute,
            leaveByTime: leaveByDate,
            notifyTime: notifyDate,
            minutesUntilLeave: minutesUntilLeave,
            nearbyTrains: nearbyTrains
        )
    }
}
