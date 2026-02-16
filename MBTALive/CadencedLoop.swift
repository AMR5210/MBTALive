//
//  CadencedLoop.swift
//  MBTALive
//
//  Drives a periodic task whose interval is re-read every iteration (so it
//  adapts to the current RefreshCadence tier as the user goes active/idle).
//  Backs the schedule-refresh and polling-fallback loops.
//

import Foundation

@MainActor
enum CadencedLoop {
    /// Runs `step` repeatedly, sleeping `interval()` seconds before each call,
    /// until the returned task is cancelled or `step` returns false.
    ///
    /// - interval: seconds to wait before the next `step`, re-read each pass.
    /// - step: the work; return false to end the loop (e.g. the owner is gone,
    ///   or the condition that required the loop has cleared).
    static func start(
        interval: @escaping @MainActor () -> TimeInterval,
        step: @escaping @MainActor () async -> Bool
    ) -> Task<Void, Never> {
        Task {
            while !Task.isCancelled {
                let nanoseconds = UInt64(interval() * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanoseconds)
                guard !Task.isCancelled else { break }
                let keepGoing = await step()
                if !keepGoing { break }
            }
        }
    }
}
