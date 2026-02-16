//
//  BackgroundTaskManager.swift
//  MBTALive
//
//  Created by Akshay M R on 02/08/26.
//

import Foundation
import BackgroundTasks

/// Manages background app refresh to keep commute notifications updated with fresh train data,
/// and to auto-start Live Activities at their configured window start times.
///
/// How it works:
///   1. Registered in AppDelegate on launch
///   2. Scheduled when the app goes to background
///   3. iOS decides when to run it (typically within a few hours, prioritizing apps used daily)
///   4. When it runs, it fetches schedule data and reschedules notifications for the next 7 days
///
/// This ensures that even if you don't open the app for days, your commute
/// notifications stay fresh with accurate train times.
class BackgroundTaskManager {
    
    static let shared = BackgroundTaskManager()
    
    /// Must match the identifiers in Info.plist under BGTaskSchedulerPermittedIdentifiers
    private let refreshIdentifier    = "com.akshay.mbtalive.commuteRefresh"
    private let liveActivityIdentifier = "com.akshay.mbtalive.liveActivityStart"
    
    private init() {}
    
    // MARK: - Register
    
    /// Register all background task handlers. Call ONCE in AppDelegate didFinishLaunching.
    func registerTask() {
        // Commute notification refresh
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: refreshIdentifier,
            using: nil
        ) { task in
            self.handleRefresh(task: task as! BGAppRefreshTask)
        }
        
        // Live Activity auto-start
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: liveActivityIdentifier,
            using: nil
        ) { task in
            self.handleLiveActivityStart(task: task as! BGAppRefreshTask)
        }
        
        print("✅ Background tasks registered")
    }
    
    // MARK: - Schedule: Notification Refresh
    
    /// Schedule the next background refresh. Call when the app enters background.
    func scheduleNextRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: refreshIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        
        do {
            try BGTaskScheduler.shared.submit(request)
            print("📅 Background refresh scheduled for ~30 min from now")
        } catch {
            print("❌ Could not schedule background refresh: \(error)")
        }
    }
    
    /// Schedule a refresh targeted at a specific time.
    func scheduleRefreshBefore(date: Date) {
        let request = BGAppRefreshTaskRequest(identifier: refreshIdentifier)
        let targetDate = date.addingTimeInterval(-30 * 60)
        guard targetDate > Date() else { scheduleNextRefresh(); return }
        request.earliestBeginDate = targetDate
        
        do {
            try BGTaskScheduler.shared.submit(request)
            let formatter = DateFormatter.mbtaClock
            print("📅 Background refresh scheduled for ~\(formatter.string(from: targetDate))")
        } catch {
            print("❌ Could not schedule targeted background refresh: \(error)")
        }
    }
    
    // MARK: - Schedule: Live Activity Start
    
    /// Schedule a background task to auto-start a Live Activity for a commute window.
    /// Call this whenever a commute's liveActivityWindow is saved or updated.
    func scheduleLiveActivityStart(for commute: Commute) {
        guard let window = commute.liveActivityWindow,
              let nextStart = window.nextStartDate() else { return }
        
        let request = BGAppRefreshTaskRequest(identifier: liveActivityIdentifier)
        // Fire slightly before the window opens so the activity is ready on time
        request.earliestBeginDate = nextStart.addingTimeInterval(-60)
        
        do {
            try BGTaskScheduler.shared.submit(request)
            let formatter = DateFormatter.mbtaClock
            print("⚡ Live Activity start scheduled for \(formatter.string(from: nextStart))")
        } catch {
            print("❌ Could not schedule Live Activity start: \(error)")
        }
    }
    
    // MARK: - Handle: Notification Refresh
    
    private func handleRefresh(task: BGAppRefreshTask) {
        scheduleNextRefresh()
        
        let refreshTask = Task {
            await NotificationManager.shared.scheduleAllCommuteNotifications()
            // Also reschedule Live Activity starts in case commutes changed
            scheduleAllLiveActivityStarts()
        }
        
        task.expirationHandler = { refreshTask.cancel() }
        
        Task {
            await refreshTask.value
            task.setTaskCompleted(success: true)
            print("✅ Background refresh completed")
        }
    }
    
    // MARK: - Handle: Live Activity Start
    
    private func handleLiveActivityStart(task: BGAppRefreshTask) {
        let startTask = Task {
            // Find the commute whose window is starting now
            let commutes = CommuteManager.shared.getCommutes()
            let now = Date()
            
            for commute in commutes {
                guard commute.isEnabled,
                      commute.isActiveToday,
                      let window = commute.liveActivityWindow,
                      window.isActiveToday,
                      let windowStart = window.startDate(on: now),
                      let windowEnd = window.endDate(on: now) else { continue }
                
                // Start the activity if we're within 2 minutes of the window start
                let secondsUntilStart = windowStart.timeIntervalSince(now)
                if secondsUntilStart <= 120 && windowEnd > now {
                    await LiveActivityManager.shared.startForCommute(commute)
                    
                    // Schedule the next occurrence
                    self.scheduleLiveActivityStart(for: commute)
                    break
                }
            }
        }
        
        task.expirationHandler = { startTask.cancel() }
        
        Task {
            await startTask.value
            task.setTaskCompleted(success: true)
        }
    }
    
    // MARK: - Helpers
    
    /// Reschedule Live Activity starts for all commutes that have windows configured.
    func scheduleAllLiveActivityStarts() {
        let commutes = CommuteManager.shared.getCommutes()
        for commute in commutes where commute.liveActivityWindow != nil {
            scheduleLiveActivityStart(for: commute)
        }
    }
}
