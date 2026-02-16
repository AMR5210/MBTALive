//
//  CommuteModel.swift
//  MBTALive
//
//  Created by Akshay M R on 02/08/26.
//

import Foundation

/// Represents a saved daily commute with station, schedule, and notification preferences
struct Commute: Identifiable, Codable, Hashable {
    let id: UUID
    var name: String
    var routeId: String
    var routeName: String
    var stopId: String
    var stopName: String
    var directionId: Int                 // 0 or 1 — which platform/direction
    var directionName: String            // e.g., "Government Center" or "Cleveland Circle"
    var arrivalTime: DateComponents      // Hour + Minute the user needs to arrive at destination
    var totalTravelMinutes: Int          // Total door-to-destination time (walk + train + everything)
    var notifyMinutesBefore: Int         // How many minutes before leave-by time to send notification
    var activeDays: Set<Weekday>         // Which days this commute is active
    var isEnabled: Bool                  // Toggle commute on/off without deleting
    var liveActivityWindow: LiveActivityWindow?  // Optional scheduled Live Activity window
    var dateCreated: Date
    
    init(
        id: UUID = UUID(),
        name: String,
        routeId: String,
        routeName: String,
        stopId: String,
        stopName: String,
        directionId: Int,
        directionName: String,
        arrivalTime: DateComponents,
        totalTravelMinutes: Int = 60,
        notifyMinutesBefore: Int = 10,
        activeDays: Set<Weekday> = Set(Weekday.weekdays),
        isEnabled: Bool = true,
        liveActivityWindow: LiveActivityWindow? = nil,
        dateCreated: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.routeId = routeId
        self.routeName = routeName
        self.stopId = stopId
        self.stopName = stopName
        self.directionId = directionId
        self.directionName = directionName
        self.arrivalTime = arrivalTime
        self.totalTravelMinutes = totalTravelMinutes
        self.notifyMinutesBefore = notifyMinutesBefore
        self.activeDays = activeDays
        self.isEnabled = isEnabled
        self.liveActivityWindow = liveActivityWindow
        self.dateCreated = dateCreated
    }
    
    /// The time the user needs to leave home (arrivalTime - totalTravelMinutes)
    var leaveByTime: DateComponents? {
        guard let hour = arrivalTime.hour, let minute = arrivalTime.minute else { return nil }
        let totalMinutes = hour * 60 + minute - totalTravelMinutes
        let adjustedHour = ((totalMinutes % 1440) + 1440) % 1440 / 60  // Handle wrap-around midnight
        let adjustedMinute = ((totalMinutes % 1440) + 1440) % 1440 % 60
        return DateComponents(hour: adjustedHour, minute: adjustedMinute)
    }
    
    /// Formatted arrival time string (e.g., "11:45 AM")
    var arrivalTimeFormatted: String {
        formatTime(from: arrivalTime)
    }
    
    /// Formatted leave-by time string (e.g., "10:45 AM")
    var leaveByFormatted: String {
        guard let leaveBy = leaveByTime else { return "--:--" }
        return formatTime(from: leaveBy)
    }
    
    /// Formatted active days (e.g., "Mon–Fri" or "Sat, Sun")
    var activeDaysFormatted: String {
        let sorted = activeDays.sorted { $0.rawValue < $1.rawValue }
        
        if activeDays == Set(Weekday.weekdays) {
            return "Mon–Fri"
        } else if activeDays == Set(Weekday.weekends) {
            return "Sat, Sun"
        } else if activeDays == Set(Weekday.allCases) {
            return "Every day"
        } else {
            return sorted.map { $0.shortName }.joined(separator: ", ")
        }
    }
    
    /// Whether this commute is active today
    var isActiveToday: Bool {
        let weekdayIndex = Calendar.current.component(.weekday, from: Date())
        guard let today = Weekday.from(calendarWeekday: weekdayIndex) else { return false }
        return activeDays.contains(today) && isEnabled
    }
    
    /// Build a Date for the leave-by time on a given day
    func leaveByDate(on date: Date) -> Date? {
        guard let leaveBy = leaveByTime else { return nil }
        return Calendar.current.date(
            bySettingHour: leaveBy.hour ?? 0,
            minute: leaveBy.minute ?? 0,
            second: 0,
            of: date
        )
    }
    
    /// Build a Date for the notify time on a given day
    func notifyDate(on date: Date) -> Date? {
        guard let leaveDate = leaveByDate(on: date) else { return nil }
        return leaveDate.addingTimeInterval(-Double(notifyMinutesBefore * 60))
    }
    
    private func formatTime(from components: DateComponents) -> String {
        let formatter = DateFormatter.mbtaClock
        guard let date = Calendar.current.date(from: components) else { return "--:--" }
        return formatter.string(from: date)
    }
}

// MARK: - Weekday

enum Weekday: Int, Codable, CaseIterable, Hashable {
    case monday = 1
    case tuesday = 2
    case wednesday = 3
    case thursday = 4
    case friday = 5
    case saturday = 6
    case sunday = 7
    
    var shortName: String {
        switch self {
        case .monday:    return "Mon"
        case .tuesday:   return "Tue"
        case .wednesday: return "Wed"
        case .thursday:  return "Thu"
        case .friday:    return "Fri"
        case .saturday:  return "Sat"
        case .sunday:    return "Sun"
        }
    }
    
    var initial: String {
        switch self {
        case .monday:    return "M"
        case .tuesday:   return "T"
        case .wednesday: return "W"
        case .thursday:  return "T"
        case .friday:    return "F"
        case .saturday:  return "S"
        case .sunday:    return "S"
        }
    }
    
    /// Calendar weekday int (1=Sunday for Calendar)
    var calendarWeekday: Int {
        switch self {
        case .sunday:    return 1
        case .monday:    return 2
        case .tuesday:   return 3
        case .wednesday: return 4
        case .thursday:  return 5
        case .friday:    return 6
        case .saturday:  return 7
        }
    }
    
    static var weekdays: [Weekday] {
        [.monday, .tuesday, .wednesday, .thursday, .friday]
    }
    
    static var weekends: [Weekday] {
        [.saturday, .sunday]
    }
    
    static func from(calendarWeekday: Int) -> Weekday? {
        switch calendarWeekday {
        case 1: return .sunday
        case 2: return .monday
        case 3: return .tuesday
        case 4: return .wednesday
        case 5: return .thursday
        case 6: return .friday
        case 7: return .saturday
        default: return nil
        }
    }
}

// MARK: - Live Activity Window

/// Defines a scheduled time window during which a Live Activity should auto-start.
///
/// Example: "Mon–Fri, 8:00 AM – 9:00 AM" will automatically show live train arrivals
/// on the lock screen during that window every active day.
struct LiveActivityWindow: Codable, Hashable {
    
    /// Hour + minute the Live Activity should start (e.g. 8:00 AM)
    var startTime: DateComponents
    
    /// Hour + minute the Live Activity should end (e.g. 9:00 AM)
    var endTime: DateComponents
    
    /// Which days this window is active (defaults to the parent commute's days)
    var activeDays: Set<Weekday>
    
    init(startTime: DateComponents, endTime: DateComponents, activeDays: Set<Weekday> = Set(Weekday.weekdays)) {
        self.startTime = startTime
        self.endTime = endTime
        self.activeDays = activeDays
    }
    
    /// Formatted start time string (e.g. "8:00 AM")
    var startFormatted: String { formatTime(from: startTime) }
    
    /// Formatted end time string (e.g. "9:00 AM")
    var endFormatted: String { formatTime(from: endTime) }
    
    /// Duration in minutes between start and end
    var durationMinutes: Int {
        let startMins = (startTime.hour ?? 0) * 60 + (startTime.minute ?? 0)
        let endMins   = (endTime.hour   ?? 0) * 60 + (endTime.minute   ?? 0)
        return max(0, endMins - startMins)
    }
    
    /// Whether this window is active today
    var isActiveToday: Bool {
        let weekdayIndex = Calendar.current.component(.weekday, from: Date())
        guard let today = Weekday.from(calendarWeekday: weekdayIndex) else { return false }
        return activeDays.contains(today)
    }
    
    /// Build the start Date on a given day. Returns nil if startTime components are incomplete.
    func startDate(on date: Date) -> Date? {
        Calendar.current.date(
            bySettingHour: startTime.hour ?? 0,
            minute: startTime.minute ?? 0,
            second: 0,
            of: date
        )
    }
    
    /// Build the end Date on a given day. Returns nil if endTime components are incomplete.
    func endDate(on date: Date) -> Date? {
        Calendar.current.date(
            bySettingHour: endTime.hour ?? 0,
            minute: endTime.minute ?? 0,
            second: 0,
            of: date
        )
    }
    
    /// The next Date this window will start (today if not yet passed, tomorrow if already passed).
    func nextStartDate() -> Date? {
        let now = Date()
        let calendar = Calendar.current
        let weekdayIndex = calendar.component(.weekday, from: now)
        
        // Check if today is an active day and window hasn't started yet
        if let today = Weekday.from(calendarWeekday: weekdayIndex),
           activeDays.contains(today),
           let todayStart = startDate(on: now),
           todayStart > now {
            return todayStart
        }
        
        // Find the next active day
        for daysAhead in 1...7 {
            let futureDate = calendar.date(byAdding: .day, value: daysAhead, to: now)!
            let futureWeekday = calendar.component(.weekday, from: futureDate)
            if let weekday = Weekday.from(calendarWeekday: futureWeekday),
               activeDays.contains(weekday),
               let startDate = startDate(on: futureDate) {
                return startDate
            }
        }
        
        return nil
    }
    
    private func formatTime(from components: DateComponents) -> String {
        let formatter = DateFormatter.mbtaClock
        guard let date = Calendar.current.date(from: components) else { return "--:--" }
        return formatter.string(from: date)
    }
}
