//
//  WidgetSnapshotWriter.swift
//  MBTALive
//
//  Serializes the currently-viewed arrivals into the App Group so the widgets
//  (single-stop + carousel) can render them. A single `now` is captured once
//  per write (rather than each `minutesUntilArrival` read hitting a slightly
//  different Date()), so every serialized arrival shares one clock.
//

import Foundation

@MainActor
enum WidgetSnapshotWriter {

    /// Snapshot of one arrival, taken on the main actor before the background
    /// carousel build so no live model is touched off-actor.
    private struct ArrivalSnapshot {
        let destination: String
        let arrivalTime: Date
        let minutesUntil: Int
        let isRealTime: Bool
    }

    static func write(
        route: RouteInfo,
        stop: StopInfo,
        arrivals: [TrainArrival],
        filteredArrivals: [TrainArrival]
    ) {
        let now = Date()

        let widgetArrivals = filteredArrivals.prefix(3).map { arrival in
            WidgetData.WidgetArrival(
                destination: arrival.destination,
                arrivalTime: arrival.arrivalTime,
                minutesUntil: arrival.minutesUntilArrival(from: now)
            )
        }

        let widgetData = WidgetData(
            routeId: route.id,
            routeName: route.attributes.longName,
            stopName: stop.attributes.name,
            arrivals: Array(widgetArrivals),
            timestamp: now
        )
        SharedDataManager.shared.saveWidgetData(widgetData)

        // Cache all observed destinations for the widget direction picker.
        // Uses ALL arrivals (not just filtered) so every direction is available.
        let allDestinations = Array(Set(arrivals.map(\.destination))).sorted()
        if !allDestinations.isEmpty {
            SharedDataManager.shared.saveDestinations(allDestinations, forRouteId: route.id, stopId: stop.id)
        }

        // Pre-populate carousel data for the currently-viewed stop. Snapshot all
        // values on the main actor before leaving the context.
        let snapshots = arrivals.map {
            ArrivalSnapshot(
                destination: $0.destination,
                arrivalTime: $0.arrivalTime,
                minutesUntil: $0.minutesUntilArrival(from: now),
                isRealTime: $0.isRealTime
            )
        }
        let routeId = route.id
        let routeLongName = route.attributes.longName
        let stopName = stop.attributes.name

        Task.detached(priority: .background) {
            var groupMap: [String: [ArrivalSnapshot]] = [:]
            for s in snapshots {
                groupMap[s.destination, default: []].append(s)
            }

            let groups: [CarouselWidgetData.StopData.DestinationGroup] = groupMap
                .sorted { ($0.value.first?.arrivalTime ?? .distantFuture) < ($1.value.first?.arrivalTime ?? .distantFuture) }
                .prefix(4)
                .map { destination, snaps in
                    let times = snaps.prefix(3).map { s in
                        CarouselWidgetData.StopData.DestinationGroup.ArrivalTime(
                            arrivalDate: s.arrivalTime,
                            minutesUntil: s.minutesUntil,
                            isRealTime: s.isRealTime
                        )
                    }
                    return CarouselWidgetData.StopData.DestinationGroup(destination: destination, upcomingTimes: Array(times))
                }

            let stopData = CarouselWidgetData.StopData(
                favoriteId: "",
                routeId: routeId,
                routeName: routeLongName,
                stopName: stopName,
                timestamp: Date(),
                groups: groups
            )
            let carouselData = CarouselWidgetData(stops: [stopData], fetchedAt: Date())
            Task { @MainActor in
                SharedDataManager.shared.saveCarouselData(carouselData)
            }
        }
    }
}
