//
//  LiveActivityManager.swift
//  MBTALive
//
//  Created by Akshay M R on 02/21/26.
//
//  Manages the lifecycle of MBTA Live Activities on the lock screen and Dynamic Island.
//
//  USAGE FLOW:
//    1. User taps "Start Live Arrivals" OR a scheduled window fires via BackgroundTaskManager
//    2. LiveActivityManager.start() opens an ActivityKit Live Activity with route/stop context
//    3. LiveActivityManager subscribes to MBTAStreamingService.predictionsPublisher
//    4. Every time predictions update, LiveActivityManager.pushUpdate() is called
//    5. User dismisses, or the window end time passes → LiveActivityManager.stop()
//
//  SCHEDULED WINDOWS:
//    Each Commute can have an optional LiveActivityWindow (startTime, endTime, activeDays).
//    BackgroundTaskManager fires a task near startTime → calls LiveActivityManager.startForCommute().
//    At endTime (or after a maximum duration cap), the activity is ended automatically.

import Foundation
import ActivityKit
import Combine

@MainActor
final class LiveActivityManager: ObservableObject {
    
    // MARK: - Singleton
    
    static let shared = LiveActivityManager()
    
    // MARK: - Published State
    
    /// Whether a Live Activity is currently running
    @Published private(set) var isActive = false
    
    /// The commute this activity was started for (nil = manually started)
    @Published private(set) var activeCommuteId: UUID?
    
    // MARK: - Private State
    
    private var currentActivity: Activity<MBTALiveActivityAttributes>?
    private var streamSubscription: AnyCancellable?
    private var windowEndTask: Task<Void, Never>?

    /// Observes ActivityKit push-token updates and forwards them to the
    /// pusher backend. A Live Activity's token can rotate over its lifetime,
    /// so this runs for the whole activity, not just once at start.
    private var pushTokenTask: Task<Void, Never>?

    private let pushService = LiveActivityPushService()

    /// How long iOS should wait for a push before dimming the activity as
    /// stale. Matches the staleDate used for local foreground updates.
    private let staleAfter: TimeInterval = 5 * 60
    
    /// Maximum runtime cap — iOS will end activities after 8 hours regardless,
    /// but we end sooner to avoid draining battery if the user forgets.
    private let maximumDuration: TimeInterval = 2 * 60 * 60  // 2 hours
    
    private init() {
        // Adopt any activity that survived an app restart (e.g. crash recovery)
        Task { await adoptExistingActivities() }
    }
    
    // MARK: - Public API: Manual Start
    
    /// Start a Live Activity for the given stop/route combination.
    /// Called when the user manually taps "Start Live Arrivals" in the app.
    ///
    /// - Parameters:
    ///   - routeId: Route ID (e.g. "Green-E")
    ///   - routeName: Display name (e.g. "Green Line E Branch")
    ///   - stopId: Stop ID used for streaming
    ///   - stopName: Display name (e.g. "Northeastern University")
    ///   - filteredDestination: Optional direction filter (e.g. "Medford/Tufts"), nil = all
    ///   - endAfter: Optional duration in seconds. Defaults to maximumDuration.
    func start(
        routeId: String,
        routeName: String,
        stopId: String,
        stopName: String,
        filteredDestination: String? = nil,
        endAfter duration: TimeInterval? = nil
    ) async {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            print("⚡ Live Activities not authorized")
            return
        }
        
        // End any existing activity before starting a new one
        await stop()
        
        let attributes = MBTALiveActivityAttributes(
            routeId: routeId,
            routeName: routeName,
            stopName: stopName,
            filteredDestination: filteredDestination
        )
        
        // Seed the activity with a one-shot fetch of the current predictions so
        // it appears already populated with real minutes - rather than an empty
        // shell that stays blank until the first stream update (foreground) or
        // remote push (locked) lands. Best-effort: an empty result just falls
        // back to the header-only state.
        let seededArrivals: [MBTALiveActivityAttributes.ContentState.LiveArrival]
        // Resolve the MBTA direction_id for the chosen destination so the remote
        // pusher filters predictions to the same bound the foreground shows.
        // -1 = all directions (no destination filter, or couldn't resolve one).
        var resolvedDirectionId = -1
        if let fetched = try? await MBTAService().fetchArrivals(stopId: stopId, routeId: routeId) {
            seededArrivals = makeLiveArrivals(from: fetched, filteredDestination: filteredDestination)
            if let destination = filteredDestination {
                resolvedDirectionId = fetched.first { $0.destination == destination }?.directionId ?? -1
            }
        } else {
            seededArrivals = []
        }

        let initialState = MBTALiveActivityAttributes.ContentState(
            arrivals: seededArrivals,
            updatedAt: Date()
        )
        
        do {
            let content = ActivityContent(state: initialState, staleDate: Date().addingTimeInterval(staleAfter))
            let activity = try Activity<MBTALiveActivityAttributes>.request(
                attributes: attributes,
                content: content,
                // .token: iOS vends an APNs push token we hand to the
                // apns-pusher backend, which pushes ContentState
                // updates while the app is suspended/locked. The in-app stream
                // below stays as a foreground fast-path only.
                pushType: .token
            )

            currentActivity = activity
            isActive = true
            activeCommuteId = nil

            print("⚡ Live Activity started: \(activity.id)")

            // Forward the activity's push token (and rotations) to the backend
            observePushToken(
                for: activity,
                routeId: routeId,
                routeName: routeName,
                stopId: stopId,
                stopName: stopName,
                filteredDestination: filteredDestination,
                directionId: resolvedDirectionId
            )

            // Subscribe to streaming predictions (foreground fast-path)
            subscribeToStream(stopId: stopId, filteredDestination: filteredDestination)
            
            // Schedule auto-end
            scheduleEnd(after: duration ?? maximumDuration)
            
        } catch {
            print("⚡ Failed to start Live Activity: \(error)")
        }
    }
    
    // MARK: - Public API: Commute-Scheduled Start
    
    /// Start a Live Activity for a specific commute's configured window.
    /// Called by BackgroundTaskManager when a commute window begins.
    func startForCommute(_ commute: Commute) async {
        // Verify the commute is still active today and the window is valid
        guard commute.isEnabled, commute.isActiveToday else { return }
        guard let window = commute.liveActivityWindow else { return }
        
        let now = Date()
        guard let windowEnd = window.endDate(on: now), windowEnd > now else { return }
        
        let duration = windowEnd.timeIntervalSince(now)
        activeCommuteId = commute.id
        
        await start(
            routeId: commute.routeId,
            routeName: commute.routeName,
            stopId: commute.stopId,
            stopName: commute.stopName,
            filteredDestination: commute.directionName,
            endAfter: duration
        )
    }
    
    // MARK: - Public API: Stop
    
    /// End the current Live Activity and clean up subscriptions.
    func stop() async {
        windowEndTask?.cancel()
        windowEndTask = nil
        streamSubscription?.cancel()
        streamSubscription = nil
        pushTokenTask?.cancel()
        pushTokenTask = nil
        MBTAStreamingService.shared.stopStreaming()

        if let activity = currentActivity {
            let activityId = activity.id
            let finalState = MBTALiveActivityAttributes.ContentState(
                arrivals: [],
                updatedAt: Date()
            )
            await activity.end(
                ActivityContent(state: finalState, staleDate: Date()),
                dismissalPolicy: .immediate
            )
            print("⚡ Live Activity ended: \(activityId)")

            // Tell the backend to stop pushing and free the token slot.
            await pushService.deregister(activityId: activityId)
        }

        currentActivity = nil
        isActive = false
        activeCommuteId = nil
    }
    
    // MARK: - Private: Push Token Registration

    /// Stream the activity's APNs push token to the pusher backend. The token
    /// can change during the activity's lifetime (ActivityKit re-issues it),
    /// so we keep consuming updates until the activity ends. Each emission
    /// re-registers with the current context.
    private func observePushToken(
        for activity: Activity<MBTALiveActivityAttributes>,
        routeId: String,
        routeName: String,
        stopId: String,
        stopName: String,
        filteredDestination: String?,
        directionId: Int
    ) {
        pushTokenTask?.cancel()
        pushTokenTask = Task { [weak self] in
            for await tokenData in activity.pushTokenUpdates {
                guard let self else { return }
                let token = tokenData.map { String(format: "%02x", $0) }.joined()
                let registration = LiveActivityPushService.Registration(
                    activityId: activity.id,
                    pushToken: token,
                    routeId: routeId,
                    routeName: routeName,
                    stopId: stopId,
                    stopName: stopName,
                    destinationLabel: filteredDestination,
                    directionId: directionId,  // real MBTA direction_id, or -1 for all directions
                    staleAfterSeconds: Int(self.staleAfter)
                )
                await self.pushService.register(registration)
            }
        }
    }

    // MARK: - Private: Streaming Subscription

    private func subscribeToStream(stopId: String, filteredDestination: String?) {
        // Start the SSE stream
        MBTAStreamingService.shared.startStreaming(stopId: stopId)
        
        // Subscribe to predictions and push updates to the Live Activity
        streamSubscription = MBTAStreamingService.shared.predictionsPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] predictions in
                Task { [weak self] in
                    await self?.pushUpdate(from: predictions, filteredDestination: filteredDestination)
                }
            }
    }
    
    // MARK: - Private: Push Update
    
    private func pushUpdate(from arrivals: [TrainArrival], filteredDestination: String?) async {
        guard let activity = currentActivity,
              activity.activityState == .active else { return }
        
        let liveArrivals = makeLiveArrivals(from: arrivals, filteredDestination: filteredDestination)

        let newState = MBTALiveActivityAttributes.ContentState(
            arrivals: liveArrivals,
            updatedAt: Date()
        )
        
        // Stale date: if no update arrives within 5 minutes, iOS dims the activity
        let staleDate = Date().addingTimeInterval(5 * 60)
        let content = ActivityContent(state: newState, staleDate: staleDate)
        
        await activity.update(content)
        print("⚡ Live Activity updated: \(liveArrivals.count) arrivals")
    }

    /// Map the app's TrainArrival predictions into the Live Activity's
    /// ContentState arrivals: apply the optional destination filter and keep
    /// the next three. Shared by the initial seed and every stream update.
    private func makeLiveArrivals(
        from arrivals: [TrainArrival],
        filteredDestination: String?
    ) -> [MBTALiveActivityAttributes.ContentState.LiveArrival] {
        let filtered: [TrainArrival]
        if let destination = filteredDestination {
            filtered = arrivals.filter { $0.destination == destination }
        } else {
            filtered = arrivals
        }
        let now = Date()
        return filtered.prefix(3).map { arrival in
            .init(
                destination: arrival.destination,
                minutesUntil: arrival.minutesUntilArrival(from: now),
                arrivalTime: arrival.arrivalTime,
                isRealTime: arrival.isRealTime
            )
        }
    }
    
    // MARK: - Private: Auto-End
    
    private func scheduleEnd(after duration: TimeInterval) {
        windowEndTask?.cancel()
        windowEndTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.stop()
            print("⚡ Live Activity ended: window duration elapsed")
        }
    }
    
    // MARK: - Private: Crash Recovery
    
    /// Re-attach to any Live Activity that survived an app restart.
    private func adoptExistingActivities() async {
        let existing = Activity<MBTALiveActivityAttributes>.activities
        guard let activity = existing.first else { return }
        
        // Only adopt if the activity is still running
        guard activity.activityState == .active else { return }
        
        currentActivity = activity
        isActive = true
        print("⚡ Adopted existing Live Activity: \(activity.id)")
        
        // Streaming isn't resumed on adoption: stopId isn't available here (it
        // could be derived from a persisted activeCommuteId), so the user
        // restarts manually.
    }
    
    // MARK: - Authorization Check
    
    /// Returns true if Live Activities are enabled for this app.
    var areActivitiesAuthorized: Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled
    }
}
