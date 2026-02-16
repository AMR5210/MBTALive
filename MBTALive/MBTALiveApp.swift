//
//  MBTALiveApp.swift
//  MBTALive
//
//  Created by Akshay M R on 11/10/25.
//

import SwiftUI
import UserNotifications
import BackgroundTasks

@main
struct MBTALiveApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(DefaultsKeys.hasCompletedOnboarding) private var isOnboardingComplete = false
    
    var body: some Scene {
        WindowGroup {
            Group {
                if isOnboardingComplete {
                    MainTabView()
                        .onOpenURL { url in
                            handleDeepLink(url)
                        }
                } else {
                    OnboardingView(isOnboardingComplete: $isOnboardingComplete)
                }
            }
            .onChange(of: scenePhase) { _, newPhase in
                switch newPhase {
                case .active:
                    Task {
                        await NotificationManager.shared.refreshAuthorizationStatus()
                        await NotificationManager.shared.scheduleAllCommuteNotifications()
                        // No-op while signed out - see CommuteManager.syncFromServer.
                        await CommuteManager.shared.syncFromServer()
                    }
                case .background:
                    BackgroundTaskManager.shared.scheduleNextRefresh()
                    BackgroundTaskManager.shared.scheduleAllLiveActivityStarts()
                default:
                    break
                }
            }
        }
    }
    
    private func handleDeepLink(_ url: URL) {
        guard url.scheme == "mbtalive" else { return }
        
        if url.host == "refresh" {
            NotificationCenter.default.post(name: .widgetRefreshRequest, object: nil)
        } else if url.host == "nearme" {
            NotificationCenter.default.post(name: .widgetNearMeRequest, object: nil)
        }
    }
}

// MARK: - App Delegate

class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        
        // Register background task
        BackgroundTaskManager.shared.registerTask()
        
        return true
    }
    
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
    
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        
        // If this notification has a commuteId, start a Live Activity for it
        if let commuteIdString = userInfo["commuteId"] as? String,
           let commuteId = UUID(uuidString: commuteIdString) {
            Task { @MainActor in
                await Self.startLiveActivityForCommute(id: commuteId)
            }
        }
        
        completionHandler()
    }
    
    /// Look up the commute by ID and start a Live Activity for it
    @MainActor
    static func startLiveActivityForCommute(id commuteId: UUID) async {
        let commutes = CommuteManager.shared.getCommutes()
        guard let commute = commutes.first(where: { $0.id == commuteId }) else {
            print("\u{26A1} Could not find commute \(commuteId) for Live Activity")
            return
        }
        
        await LiveActivityManager.shared.start(
            routeId: commute.routeId,
            routeName: commute.routeName,
            stopId: commute.stopId,
            stopName: commute.stopName,
            filteredDestination: commute.directionName
        )
        
        print("\u{26A1} Started Live Activity from notification tap: \(commute.name) \u{2192} \(commute.directionName)")
    }
}
