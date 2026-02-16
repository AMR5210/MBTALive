//
//  SettingsView.swift
//  MBTALive
//
//  Created by Akshay M R on 02/08/26.
//

import SwiftUI

struct SettingsView: View {
    @State private var userName: String = ""
    @State private var defaultTravelTime: Int = 60
    @State private var defaultNotifyBefore: Int = 10
    
    @State private var showingResetAlert = false
    @State private var showingSignIn = false
    @ObservedObject private var notificationManager = NotificationManager.shared
    @ObservedObject private var auth = AuthViewModel.shared
    @State private var pendingNotificationCount = 0

    var body: some View {
        NavigationStack {
            List {
                // MARK: - Account
                Section {
                    if auth.isSignedIn {
                        HStack {
                            Label("Commute sync", systemImage: "checkmark.icloud")
                            Spacer()
                            Text("On")
                                .foregroundStyle(MBTAColors.color(for: "green"))
                        }
                        Button(role: .destructive) {
                            Task { await auth.signOut() }
                        } label: {
                            Label("Sign out", systemImage: "arrow.right.circle")
                        }
                    } else {
                        Button {
                            showingSignIn = true
                        } label: {
                            Label("Sign in to sync commutes", systemImage: "icloud")
                        }
                    }
                } footer: {
                    Text("Signing in only syncs commute reminders across devices - everything else in the app works the same either way.")
                }

                // MARK: - Profile
                Section {
                    HStack(spacing: 14) {
                        ZStack {
                            Circle()
                                .fill(MBTAColors.color(for: "green"))
                                .frame(width: 48, height: 48)
                            
                            Text(userName.isEmpty ? "?" : String(userName.prefix(1)).uppercased())
                                .font(.title3)
                                .fontWeight(.bold)
                                .foregroundStyle(.white)
                        }
                        
                        VStack(alignment: .leading, spacing: 4) {
                            TextField("Your name", text: $userName)
                                .font(.headline)
                                .onChange(of: userName) { _, newValue in
                                    CommuteManager.shared.saveUserName(newValue)
                                }
                            
                            Text("Used for personalized notifications")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
                
                // MARK: - Notifications
                Section("Notifications") {
                    HStack {
                        Label("Permission", systemImage: "bell.badge")
                        Spacer()
                        switch notificationManager.authorizationStatus {
                        case .authorized:
                            Text("Enabled")
                                .foregroundStyle(MBTAColors.color(for: "green"))
                        case .denied:
                            Button("Open Settings") {
                                if let url = URL(string: UIApplication.openSettingsURLString) {
                                    UIApplication.shared.open(url)
                                }
                            }
                            .font(.subheadline)
                        case .notDetermined:
                            Button("Enable") {
                                Task {
                                    _ = await notificationManager.requestPermission()
                                }
                            }
                            .font(.subheadline)
                        default:
                            Text("Unavailable")
                                .foregroundStyle(.secondary)
                        }
                    }
                    
                    HStack {
                        Label("Scheduled alerts", systemImage: "clock")
                        Spacer()
                        Text("\(pendingNotificationCount)")
                            .foregroundStyle(.secondary)
                    }
                    
                    Button {
                        Task {
                            await notificationManager.scheduleAllCommuteNotifications()
                            pendingNotificationCount = await notificationManager.getPendingCount()
                        }
                    } label: {
                        Label("Refresh notifications", systemImage: "arrow.clockwise")
                    }
                }
                
                // MARK: - Defaults
                Section("Default Preferences") {
                    Stepper(value: $defaultTravelTime, in: 5...180, step: 5) {
                        HStack {
                            Label("Travel time", systemImage: "clock")
                            Spacer()
                            Text("\(defaultTravelTime) min")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .onChange(of: defaultTravelTime) { _, newValue in
                        CommuteManager.shared.saveDefaultTravelTime(newValue)
                    }
                    
                    Picker(selection: $defaultNotifyBefore) {
                        Text("5 min").tag(5)
                        Text("10 min").tag(10)
                        Text("15 min").tag(15)
                        Text("20 min").tag(20)
                    } label: {
                        Label("Notify before", systemImage: "bell")
                    }
                    .onChange(of: defaultNotifyBefore) { _, newValue in
                        CommuteManager.shared.saveDefaultNotifyBefore(newValue)
                    }
                }
                
                // MARK: - About
                Section("About") {
                    HStack {
                        Label("Version", systemImage: "info.circle")
                        Spacer()
                        Text("1.0")
                            .foregroundStyle(.secondary)
                    }
                }
                
                // MARK: - Data
                Section {
                    Button(role: .destructive) {
                        showingResetAlert = true
                    } label: {
                        Label("Reset All Commutes", systemImage: "trash")
                    }
                    
                    Button {
                        UserDefaults.standard.set(false, forKey: DefaultsKeys.hasCompletedOnboarding)
                    } label: {
                        Label("Show Onboarding Again", systemImage: "arrow.counterclockwise")
                    }
                }
            }
            .navigationTitle("Settings")
            .onAppear {
                loadSettings()
            }
            .sheet(isPresented: $showingSignIn) {
                SignInView()
            }
            .alert("Reset Commutes", isPresented: $showingResetAlert) {
                Button("Cancel", role: .cancel) {}
                Button("Reset", role: .destructive) {
                    resetCommutes()
                }
            } message: {
                Text("This will delete all your saved commutes. This action cannot be undone.")
            }
        }
    }
    
    // MARK: - Data Loading
    
    private func loadSettings() {
        userName = CommuteManager.shared.getUserName()
        defaultTravelTime = CommuteManager.shared.getDefaultTravelTime()
        defaultNotifyBefore = CommuteManager.shared.getDefaultNotifyBefore()
        
        Task {
            await notificationManager.refreshAuthorizationStatus()
            pendingNotificationCount = await notificationManager.getPendingCount()
        }
    }
    
    private func resetCommutes() {
        NotificationManager.shared.cancelAllNotifications()
        let commutes = CommuteManager.shared.getCommutes()
        for commute in commutes {
            CommuteManager.shared.removeCommute(id: commute.id)
        }
        pendingNotificationCount = 0
    }
}

#Preview {
    SettingsView()
}
