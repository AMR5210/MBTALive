//
//  CommuteManager.swift
//  MBTALive
//
//  Created by Akshay M R on 02/08/26.
//

import Foundation

/// Manages commute persistence and user profile settings using UserDefaults
class CommuteManager {
    
    // MARK: - Singleton
    static let shared = CommuteManager()
    
    private let defaults = UserDefaults.standard
    
    // MARK: - Keys
    private enum Keys {
        static let commutes = "savedCommutes"
        static let userName = "userName"
        static let defaultTravelTime = "defaultTravelTime"
        static let defaultNotifyBefore = "defaultNotifyBefore"
    }
    
    // MARK: - Initialization
    private init() {}
    
    // MARK: - Commute CRUD
    
    func getCommutes() -> [Commute] {
        guard let data = defaults.data(forKey: Keys.commutes) else {
            return []
        }
        
        do {
            let commutes = try JSONDecoder().decode([Commute].self, from: data)
            return commutes.sorted { $0.dateCreated < $1.dateCreated }
        } catch {
            print("Error decoding commutes: \(error)")
            return []
        }
    }
    
    func addCommute(_ commute: Commute) {
        var commutes = getCommutes()
        commutes.append(commute)
        saveCommutes(commutes)
        pushToServerIfSignedIn(commute, isUpdate: false)
    }

    func updateCommute(_ commute: Commute) {
        var commutes = getCommutes()
        if let index = commutes.firstIndex(where: { $0.id == commute.id }) {
            commutes[index] = commute
            saveCommutes(commutes)
            pushToServerIfSignedIn(commute, isUpdate: true)
        }
    }

    func removeCommute(id: UUID) {
        var commutes = getCommutes()
        commutes.removeAll { $0.id == id }
        saveCommutes(commutes)
        deleteFromServerIfSignedIn(id: id)
    }

    func toggleCommute(id: UUID) {
        var commutes = getCommutes()
        if let index = commutes.firstIndex(where: { $0.id == id }) {
            commutes[index].isEnabled.toggle()
            saveCommutes(commutes)
            pushToServerIfSignedIn(commutes[index], isUpdate: true)
        }
    }
    
    /// Get commutes that are active today, sorted by arrival time
    func getActiveCommutesToday() -> [Commute] {
        return getCommutes().filter { $0.isActiveToday }
            .sorted {
                let hour0 = $0.arrivalTime.hour ?? 0
                let min0 = $0.arrivalTime.minute ?? 0
                let hour1 = $1.arrivalTime.hour ?? 0
                let min1 = $1.arrivalTime.minute ?? 0
                return (hour0 * 60 + min0) < (hour1 * 60 + min1)
            }
    }
    
    /// Get the next upcoming commute for today (leave-by time hasn't passed yet)
    func getNextCommute() -> Commute? {
        let now = Date()
        
        return getActiveCommutesToday().first { commute in
            guard let leaveByDate = commute.leaveByDate(on: now) else { return false }
            // 5 min grace period after leave-by time
            return leaveByDate.addingTimeInterval(5 * 60) > now
        }
    }
    
    // MARK: - Private Helpers
    
    private func saveCommutes(_ commutes: [Commute]) {
        do {
            let data = try JSONEncoder().encode(commutes)
            defaults.set(data, forKey: Keys.commutes)
        } catch {
            print("Error encoding commutes: \(error)")
        }
    }
    
    // MARK: - User Profile
    
    func getUserName() -> String {
        return defaults.string(forKey: Keys.userName) ?? ""
    }
    
    func saveUserName(_ name: String) {
        defaults.set(name, forKey: Keys.userName)
    }
    
    // MARK: - Default Preferences
    
    func getDefaultTravelTime() -> Int {
        let value = defaults.integer(forKey: Keys.defaultTravelTime)
        return value > 0 ? value : 60
    }
    
    func saveDefaultTravelTime(_ minutes: Int) {
        defaults.set(minutes, forKey: Keys.defaultTravelTime)
    }
    
    func getDefaultNotifyBefore() -> Int {
        let value = defaults.integer(forKey: Keys.defaultNotifyBefore)
        return value > 0 ? value : 10
    }
    
    func saveDefaultNotifyBefore(_ minutes: Int) {
        defaults.set(minutes, forKey: Keys.defaultNotifyBefore)
    }

    // MARK: - Server sync
    //
    // When signed in (see AuthViewModel), every local mutation is pushed to
    // account-service immediately: write-through, not an offline queue with
    // merge logic (see
    // mbtalive-platform/services/account-service/README.md's "Commute sync
    // model"). If a push fails (no network), the local change still stands;
    // it's simply not yet reflected on the server or other devices.

    private let syncService = AccountService()

    private func pushToServerIfSignedIn(_ commute: Commute, isUpdate: Bool) {
        Task {
            guard AuthViewModel.shared.isSignedIn else { return }
            do {
                let token = try await AuthViewModel.shared.validAccessToken()
                if isUpdate {
                    _ = try await syncService.updateCommute(commute.syncDTO, accessToken: token)
                } else {
                    _ = try await syncService.createCommute(commute.syncDTO, accessToken: token)
                }
            } catch {
                print("⚡ Commute sync push failed (local copy is still correct): \(error)")
            }
        }
    }

    private func deleteFromServerIfSignedIn(id: UUID) {
        Task {
            guard AuthViewModel.shared.isSignedIn else { return }
            do {
                let token = try await AuthViewModel.shared.validAccessToken()
                try await syncService.deleteCommute(id: id.uuidString, accessToken: token)
            } catch {
                print("⚡ Commute delete sync failed: \(error)")
            }
        }
    }

    /// Pulls the authoritative commute list from account-service and
    /// replaces the local cache - called right after sign-in
    /// (AuthViewModel) and whenever the app becomes active while already
    /// signed in (MBTALiveApp), so changes made on another device show up
    /// here too. No-op while signed out.
    func syncFromServer() async {
        guard AuthViewModel.shared.isSignedIn else { return }
        do {
            let token = try await AuthViewModel.shared.validAccessToken()
            let dtos = try await syncService.listCommutes(accessToken: token)
            saveCommutes(dtos.map { Commute(fromSync: $0) })
            NotificationCenter.default.post(name: .commutesSyncedFromServer, object: nil)
        } catch {
            print("⚡ Commute pull sync failed: \(error)")
        }
    }
}
