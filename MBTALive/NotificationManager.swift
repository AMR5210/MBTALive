//
//  NotificationManager.swift
//  MBTALive
//
//  Created by Akshay M R on 02/08/26.
//

import Foundation
import UserNotifications
import Combine

/// Manages local push notifications for commute reminders.
///
/// Strategy:
///   - Schedules ONE notification per commute per active day, up to 7 days ahead.
///   - Each notification includes the 3 nearest train times (2 before + 1 after deadline).
///   - Train times come from the MBTA /schedules endpoint (stable, always available).
///   - Notifications are scheduled at save time and on app launch — they fire even if the app is closed.
///   - If the app is open, live predictions can upgrade the notification with more accurate times.
///
/// iOS delivers local notifications whether the app is foreground, background, or terminated.
@MainActor
class NotificationManager: ObservableObject {
    
    // MARK: - Singleton
    static let shared = NotificationManager()
    
    @Published var isAuthorized = false
    @Published var authorizationStatus: UNAuthorizationStatus = .notDetermined
    
    private let center = UNUserNotificationCenter.current()
    private let service = MBTAService()
    
    // MARK: - Initialization
    
    private init() {
        Task { await refreshAuthorizationStatus() }
    }
    
    // MARK: - Permissions
    
    func requestPermission() async -> Bool {
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
            isAuthorized = granted
            await refreshAuthorizationStatus()
            return granted
        } catch {
            print("Notification permission error: \(error)")
            return false
        }
    }
    
    func refreshAuthorizationStatus() async {
        let settings = await center.notificationSettings()
        authorizationStatus = settings.authorizationStatus
        isAuthorized = settings.authorizationStatus == .authorized
    }
    
    // MARK: - Schedule All Commute Notifications (7 days ahead)
    
    /// Main entry point. Call on app launch, foreground, and after saving/editing a commute.
    /// Cancels all existing notifications and reschedules for the next 7 active days.
    func scheduleAllCommuteNotifications() async {
        guard isAuthorized else { return }
        
        // Clear everything and start fresh
        center.removeAllPendingNotificationRequests()
        
        let commutes = CommuteManager.shared.getCommutes().filter { $0.isEnabled }

        for commute in commutes {
            await scheduleForNextDays(commute: commute, days: 7)
        }
        
        let count = await getPendingCount()
        print("📅 Scheduled \(count) total notifications for \(commutes.count) commutes")
        
        // Schedule background refresh targeting the next commute's notify time
        if let nextCommute = CommuteManager.shared.getNextCommute(),
           let notifyDate = nextCommute.notifyDate(on: Date()),
           notifyDate > Date() {
            BackgroundTaskManager.shared.scheduleRefreshBefore(date: notifyDate)
        }
    }
    
    /// Schedule a single commute's notifications for the next N active days.
    func scheduleForNextDays(commute: Commute, days: Int) async {
        let calendar = Calendar.current
        let today = Date()
        
        var scheduledCount = 0
        
        for dayOffset in 0..<14 { // Look up to 14 days to find N active days
            guard scheduledCount < days else { break }
            
            guard let targetDate = calendar.date(byAdding: .day, value: dayOffset, to: today) else { continue }
            
            let weekdayIndex = calendar.component(.weekday, from: targetDate)
            guard let weekday = Weekday.from(calendarWeekday: weekdayIndex),
                  commute.activeDays.contains(weekday) else { continue }
            
            // Check if the notify time hasn't already passed (for today)
            if dayOffset == 0 {
                guard let notifyDate = commute.notifyDate(on: targetDate),
                      notifyDate > today else { continue }
            }
            
            await scheduleForDate(targetDate, commute: commute)
            scheduledCount += 1
        }
    }
    
    /// Schedule a notification for a specific date. Fetches schedule data for real train times.
    private func scheduleForDate(_ date: Date, commute: Commute) async {
        guard let notifyDate = commute.notifyDate(on: date),
              let leaveByDate = commute.leaveByDate(on: date),
              notifyDate > Date() else { return }
        
        let userName = CommuteManager.shared.getUserName()
        let name = userName.isEmpty ? "" : ", \(userName)"
        
        // Build greeting based on the notify time
        let notifyHour = Calendar.current.component(.hour, from: notifyDate)
        let greeting: String
        switch notifyHour {
        case 5..<12:  greeting = "Good morning"
        case 12..<17: greeting = "Good afternoon"
        default:       greeting = "Good evening"
        }
        
        // Try to fetch schedule data for real train times
        var body: String
        do {
            let trains = try await service.fetchArrivals(
                stopId: commute.stopId,
                routeId: commute.routeId
            )
            
            // For future dates, we need to adjust the schedule times.
            // The /schedules endpoint returns today's times, but the timetable is the same
            // for the same day of week. Filter by direction and find trains around leave-by.
            let directionTrains = trains
                .filter { $0.directionId == commute.directionId }
                .sorted { $0.arrivalTime < $1.arrivalTime }
            
            // For today, use times directly. For future dates, offset.
            let dayOffset = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: Date()), to: Calendar.current.startOfDay(for: date)).day ?? 0
            
            let adjustedTrains: [Date]
            if dayOffset == 0 {
                // Today — find trains around the actual leave-by time
                let trainsBefore = directionTrains.filter { $0.arrivalTime <= leaveByDate }.suffix(2)
                let trainAfter = directionTrains.first(where: { $0.arrivalTime > leaveByDate })
                
                var times = trainsBefore.map { $0.arrivalTime }
                if let after = trainAfter {
                    times.append(after.arrivalTime)
                }
                adjustedTrains = times
            } else {
                // Future date — offset today's schedule times by the day difference
                let offset = TimeInterval(dayOffset * 86400)
                
                // Use today's schedule times but map them to the future day
                let todayLeaveBy = commute.leaveByDate(on: Date()) ?? Date()
                let trainsBefore = directionTrains.filter { $0.arrivalTime <= todayLeaveBy }.suffix(2)
                let trainAfter = directionTrains.first(where: { $0.arrivalTime > todayLeaveBy })
                
                var times = trainsBefore.map { $0.arrivalTime.addingTimeInterval(offset) }
                if let after = trainAfter {
                    times.append(after.arrivalTime.addingTimeInterval(offset))
                }
                adjustedTrains = times
            }
            
            if adjustedTrains.isEmpty {
                body = "Leave by \(formatTime(leaveByDate)) to arrive on time. Check the app for train times."
            } else {
                let timeFormatter = DateFormatter.mbtaClock
                let trainList = adjustedTrains.map { timeFormatter.string(from: $0) }.joined(separator: " · ")
                body = "Trains to \(commute.directionName) from \(commute.stopName): \(trainList). Leave by \(formatTime(leaveByDate)) to arrive on time."
            }
        } catch {
            // Fallback — no train data, still send the notification
            body = "Leave by \(formatTime(leaveByDate)) to make it on time. Open the app for live train times."
            print("⚠️ Could not fetch trains for notification: \(error)")
        }
        
        // Build the notification
        let content = UNMutableNotificationContent()
        content.title = "\(greeting)\(name)!"
        content.subtitle = "\(commute.name) \u{2192} \(commute.directionName)"
        content.body = body
        content.sound = .default
        
        // Deep link: tapping this notification starts a Live Activity for this commute
        content.userInfo = ["commuteId": commute.id.uuidString]
        
        let components = Calendar.current.dateComponents(
            [.year, .month, .day, .hour, .minute],
            from: notifyDate
        )
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        
        let dateString = formatDateId(date)
        let id = "commute-\(commute.id.uuidString)-\(dateString)"
        let request = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        
        do {
            try await center.add(request)
            print("🔔 Scheduled: \(commute.name) on \(dateString) at \(formatTime(notifyDate))")
        } catch {
            print("❌ Failed to schedule notification: \(error)")
        }
    }
    
    // MARK: - Live Update (when app is open)
    
    /// If the app is open and fresh live data arrives, update TODAY's notification
    /// only if it hasn't fired yet and train times have changed.
    func updateTodayIfNeeded(for plan: CommuteEngine.CommutePlan) async {
        guard isAuthorized, !plan.hasPassed, plan.notifyTime > Date() else { return }
        
        let commute = plan.commute
        let dateString = formatDateId(Date())
        let existingId = "commute-\(commute.id.uuidString)-\(dateString)"
        
        // Remove only today's notification and reschedule with fresh data
        center.removePendingNotificationRequests(withIdentifiers: [existingId])
        
        let userName = CommuteManager.shared.getUserName()
        let name = userName.isEmpty ? "" : ", \(userName)"
        
        let body = plan.notificationBody()
        
        let content = UNMutableNotificationContent()
        content.title = "\(plan.greeting)\(name)!"
        content.subtitle = "\(commute.name) \u{2192} \(commute.directionName)"
        content.body = body
        content.sound = .default
        content.userInfo = ["commuteId": commute.id.uuidString]
        
        let components = Calendar.current.dateComponents(
            [.year, .month, .day, .hour, .minute],
            from: plan.notifyTime
        )
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        
        let request = UNNotificationRequest(identifier: existingId, content: content, trigger: trigger)
        try? await center.add(request)
        
        print("🔄 Updated today's notification for \(commute.name) with live data")
    }
    
    // MARK: - Cancel
    
    /// Cancel all notifications for a specific commute (all scheduled days)
    func cancelNotifications(for commuteId: UUID) async {
        let requests = await center.pendingNotificationRequests()
        let idsToRemove = requests
            .filter { $0.identifier.contains(commuteId.uuidString) }
            .map { $0.identifier }
        center.removePendingNotificationRequests(withIdentifiers: idsToRemove)
    }
    
    func cancelAllNotifications() {
        center.removeAllPendingNotificationRequests()
    }
    
    // MARK: - Helpers
    
    func getPendingCount() async -> Int {
        let pending = await center.pendingNotificationRequests()
        return pending.count
    }
    
    private func formatTime(_ date: Date) -> String {
        let f = DateFormatter.mbtaClock
        return f.string(from: date)
    }
    
    private func formatDateId(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }
}
