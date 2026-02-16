//
//  CommutePlanService.swift
//  MBTALive
//
//  Commute-plan business logic: picking the next commute, running it through
//  CommuteEngine against the current train data, serializing the result for the
//  widget, and nudging today's notification. ContentView holds the resulting
//  plan as view state and calls into here; it doesn't compute or persist.
//

import Foundation

@MainActor
enum CommutePlanService {

    /// Recompute the smart commute card from the next upcoming commute and the
    /// current train data, persisting widget data as a side effect. Returns nil
    /// (and clears the widget's commute data) when there's no upcoming commute.
    static func recompute(arrivals: [TrainArrival]) -> CommuteEngine.CommutePlan? {
        guard let nextCommute = CommuteManager.shared.getNextCommute() else {
            SharedDataManager.shared.clearCommuteData()
            return nil
        }

        let plan = arrivals.isEmpty
            ? CommuteEngine.calculateEstimatedPlan(for: nextCommute)
            : CommuteEngine.calculatePlan(for: nextCommute, trains: arrivals)

        if let plan { saveForWidget(plan) }
        return plan
    }

    /// Update today's notification with live train times, when the plan has
    /// nearby trains. No-op otherwise.
    static func updateNotificationsIfNeeded(for plan: CommuteEngine.CommutePlan?) {
        guard let plan, !plan.nearbyTrains.isEmpty else { return }
        Task { await NotificationManager.shared.updateTodayIfNeeded(for: plan) }
    }

    private static func saveForWidget(_ plan: CommuteEngine.CommutePlan) {
        let data = CommuteWidgetData(
            commuteName: plan.commute.name,
            leaveByTime: plan.leaveByTime,
            stationName: plan.commute.stopName,
            routeId: plan.commute.routeId,
            trainTime: plan.recommendedTrain?.arrivalTime,
            trainDestination: plan.recommendedTrain?.destination,
            totalTravelMinutes: plan.commute.totalTravelMinutes,
            minutesUntilLeave: plan.minutesUntilLeave,
            isRealTime: plan.recommendedTrain?.isRealTime ?? false,
            timestamp: Date()
        )
        SharedDataManager.shared.saveCommuteData(data)
    }
}
