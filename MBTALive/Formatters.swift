//
//  Formatters.swift
//  MBTALive
//
//  Shared, cached formatters. DateFormatter creation is expensive, so the
//  "h:mm a" clock format used across models, engine, managers, and views is a
//  single shared instance.
//

import Foundation

extension DateFormatter {
    /// Wall-clock time, e.g. "8:05 AM".
    static let mbtaClock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "h:mm a"
        return f
    }()
}
