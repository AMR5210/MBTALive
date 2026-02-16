//
//  AddCommuteViewModel.swift
//  MBTALive
//
//  Networking and commute-construction for the add-commute flow. The view keeps
//  its multi-step form @State (legitimately view state) and calls these async
//  operations; MBTAService and the persistence/notification side effects live
//  here.
//

import Foundation
import Combine

@MainActor
final class AddCommuteViewModel: ObservableObject {
    private let service = MBTAService()

    /// All stops for the station picker. Best-effort: returns [] on failure.
    func loadAllStations() async -> [StopInfo] {
        do {
            return try await service.fetchAllStops()
        } catch {
            print("Error loading stations: \(error)")
            return []
        }
    }

    /// Unique direction options across all routes serving the station named
    /// `stopName` (stations span several platform stop IDs). [] on failure.
    func loadDirections(stopName: String, allStops: [StopInfo]) async -> [DirectionOption] {
        let siblingIds = allStops
            .filter { $0.attributes.name == stopName }
            .map { $0.id }
        do {
            let arrivals = try await service.fetchArrivals(
                stopId: siblingIds.joined(separator: ","),
                routeId: nil
            )
            return DirectionOption.options(from: arrivals)
        } catch {
            print("Error loading directions: \(error)")
            return []
        }
    }

    /// Build, persist, and schedule notifications for a new commute.
    func save(
        name: String,
        stop: StopInfo,
        direction: DirectionOption,
        arrivalTime: Date,
        totalTravelMinutes: Int,
        notifyMinutesBefore: Int,
        activeDays: Set<Weekday>
    ) {
        let calendar = Calendar.current
        let components = DateComponents(
            hour: calendar.component(.hour, from: arrivalTime),
            minute: calendar.component(.minute, from: arrivalTime)
        )

        let commute = Commute(
            name: name.trimmingCharacters(in: .whitespaces),
            routeId: direction.routeId,
            routeName: direction.routeName,
            stopId: stop.id,
            stopName: stop.attributes.name,
            directionId: direction.directionId,
            directionName: direction.name,
            arrivalTime: components,
            totalTravelMinutes: totalTravelMinutes,
            notifyMinutesBefore: notifyMinutesBefore,
            activeDays: activeDays
        )

        CommuteManager.shared.addCommute(commute)

        // Schedule notifications for the next 7 active days.
        Task {
            if !NotificationManager.shared.isAuthorized {
                _ = await NotificationManager.shared.requestPermission()
            }
            await NotificationManager.shared.scheduleForNextDays(commute: commute, days: 7)
        }
    }
}
