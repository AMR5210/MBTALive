//
//  ArrivalMerger.swift
//  MBTALive
//
//  One place for the "combine live predictions with scheduled arrivals" logic,
//  shared by MBTAService.fetchArrivals, MBTAStreamingService.publish, and
//  TrainViewModel.mergeAndPublishArrivals.
//
//  The rule: a live prediction wins over a schedule for the same trip, so
//  schedules only fill gaps for trips with no real-time data, and the result is
//  sorted by arrival time. The callers differ only in their time filtering, so
//  that's parameterized.
//

import Foundation

enum ArrivalMerger {
    /// Merge `live` predictions with `schedules`, keeping a schedule only when
    /// no live prediction already covers its trip, then sort by arrival time.
    ///
    /// - Parameters:
    ///   - staleCutoff: when non-nil, arrivals at/before this instant are
    ///     dropped from the merged result (live views pass `now - 60s` so a
    ///     just-departed train lingers briefly; the plain fetch passes nil to
    ///     keep everything).
    ///   - scheduleFloor: when non-nil, supplemental schedules at/before this
    ///     instant are dropped before merging (the ViewModel passes `now` so
    ///     only strictly-future schedules fill gaps).
    static func merge(
        live: [TrainArrival],
        schedules: [TrainArrival],
        staleCutoff: Date? = nil,
        scheduleFloor: Date? = nil
    ) -> [TrainArrival] {
        let liveTripIds = Set(live.map { $0.tripId })
        var supplemental = schedules.filter { !liveTripIds.contains($0.tripId) }
        if let scheduleFloor {
            supplemental = supplemental.filter { $0.arrivalTime > scheduleFloor }
        }

        var merged = live + supplemental
        if let staleCutoff {
            merged = merged.filter { $0.arrivalTime > staleCutoff }
        }
        return merged.sorted { $0.arrivalTime < $1.arrivalTime }
    }
}
