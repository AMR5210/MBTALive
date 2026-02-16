//
//  AppConstants.swift
//  MBTALive
//
//  Single source of truth for cross-cutting string keys, rather than raw
//  literals scattered across call sites: in-process NotificationCenter names
//  and shared UserDefaults keys.
//

import Foundation

extension Notification.Name {
    /// Posted from a widget "refresh" deep link; the app re-pushes current data.
    static let widgetRefreshRequest = Notification.Name("WidgetRefreshRequest")
    /// Posted from a widget "near me" deep link; the app loads the nearest stop.
    static let widgetNearMeRequest = Notification.Name("WidgetNearMeRequest")
    /// Posted after commutes are pulled from account-service so views reload.
    static let commutesSyncedFromServer = Notification.Name("CommutesSyncedFromServer")
}

enum DefaultsKeys {
    static let hasCompletedOnboarding = "hasCompletedOnboarding"
}
