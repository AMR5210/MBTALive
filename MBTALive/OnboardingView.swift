//
//  OnboardingView.swift
//  MBTALive
//
//  Created by Akshay M R on 02/08/26.
//

import SwiftUI

struct OnboardingView: View {
    @Binding var isOnboardingComplete: Bool
    
    @State private var currentPage = 0
    @State private var userName = ""
    @State private var notificationsEnabled = false
    
    private let accentColor = MBTAColors.color(for: "green")
    
    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $currentPage) {
                welcomePage.tag(0)
                namePage.tag(1)
                notificationPage.tag(2)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .animation(.easeInOut, value: currentPage)
            
            // Bottom controls
            VStack(spacing: 16) {
                // Page indicators
                HStack(spacing: 8) {
                    ForEach(0..<3, id: \.self) { index in
                        Circle()
                            .fill(index == currentPage ? accentColor : Color(.systemGray4))
                            .frame(width: 8, height: 8)
                    }
                }
                
                Button(action: handleNext) {
                    Text(currentPage == 2 ? "Get Started" : "Continue")
                        .frame(maxWidth: .infinity)
                        .fontWeight(.semibold)
                }
                .buttonStyle(.borderedProminent)
                .tint(accentColor)
                .controlSize(.large)
                .disabled(currentPage == 1 && userName.trimmingCharacters(in: .whitespaces).isEmpty)
                
                if currentPage == 0 {
                    Button("Skip") {
                        completeOnboarding()
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
            }
            .padding(24)
        }
        .background(Color(.systemBackground))
    }
    
    // MARK: - Welcome Page
    
    private var welcomePage: some View {
        VStack(spacing: 24) {
            Spacer()
            
            Image(systemName: "tram.fill")
                .font(.system(size: 64))
                .foregroundStyle(accentColor)
            
            VStack(spacing: 12) {
                Text("MBTA Live")
                    .font(.largeTitle)
                    .fontWeight(.bold)
                
                Text("Real-time arrivals, smart commute planning, and notifications so you never miss your train.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
            
            Spacer()
            Spacer()
        }
    }
    
    // MARK: - Name Page
    
    private var namePage: some View {
        VStack(spacing: 24) {
            Spacer()
            
            Image(systemName: "person.crop.circle")
                .font(.system(size: 56))
                .foregroundStyle(accentColor)
            
            VStack(spacing: 12) {
                Text("What's your name?")
                    .font(.title2)
                    .fontWeight(.bold)
                
                Text("For personalized notifications and greetings.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            
            TextField("Your name", text: $userName)
                .textFieldStyle(.roundedBorder)
                .font(.title3)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 48)
                .autocorrectionDisabled()
            
            Spacer()
            Spacer()
        }
    }
    
    // MARK: - Notification Page
    
    private var notificationPage: some View {
        VStack(spacing: 24) {
            Spacer()
            
            Image(systemName: "bell.badge")
                .font(.system(size: 56))
                .foregroundStyle(accentColor)
            
            VStack(spacing: 12) {
                Text("Stay on time")
                    .font(.title2)
                    .fontWeight(.bold)
                
                Text("Your train times and when to leave each morning, plus live delay alerts on your line.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
            
            // Notification preview cards
            VStack(spacing: 10) {
                notificationPreview(
                    title: "Good morning\(userName.isEmpty ? "" : ", \(userName)")!",
                    body: "Trains to Medford/Tufts from Brigham Circle: 8:41 · 8:48 · 8:55. Leave by 8:50 to arrive on time.",
                    time: "8:40 AM"
                )

                notificationPreview(
                    title: "Delay heads-up",
                    body: "Expect moderate delays on the Green-E Line toward Medford/Tufts, averaging 6.5 minutes.",
                    time: "8:52 AM"
                )
            }
            .padding(.horizontal, 24)
            
            if notificationsEnabled {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(accentColor)
                    Text("Notifications enabled")
                        .font(.subheadline)
                        .foregroundStyle(accentColor)
                }
            }
            
            Spacer()
        }
    }
    
    private func notificationPreview(title: String, body: String, time: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "tram.fill")
                .font(.caption)
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(accentColor)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text("MBTA Live")
                        .font(.caption)
                        .fontWeight(.semibold)
                    Spacer()
                    Text(time)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                
                Text(title)
                    .font(.caption)
                    .fontWeight(.semibold)
                
                Text(body)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }
    
    // MARK: - Actions
    
    private func handleNext() {
        switch currentPage {
        case 0:
            withAnimation { currentPage = 1 }
        case 1:
            CommuteManager.shared.saveUserName(userName.trimmingCharacters(in: .whitespaces))
            withAnimation { currentPage = 2 }
        case 2:
            Task {
                notificationsEnabled = await NotificationManager.shared.requestPermission()
                completeOnboarding()
            }
        default:
            break
        }
    }
    
    private func completeOnboarding() {
        // isOnboardingComplete is an @AppStorage binding, so assigning it both
        // persists to UserDefaults and flips the root view to the main app.
        withAnimation { isOnboardingComplete = true }
    }
}

#Preview {
    OnboardingView(isOnboardingComplete: .constant(false))
}
