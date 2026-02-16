//
//  SignInView.swift
//  MBTALive
//
//  Presented from Settings. Signing in unlocks exactly one thing - commute
//  reminders synced across devices - nothing else in the app changes.
//

import AuthenticationServices
import SwiftUI

struct SignInView: View {
    @ObservedObject private var auth = AuthViewModel.shared
    @Environment(\.dismiss) private var dismiss
    @State private var isSigningIn = false

    var body: some View {
        VStack(spacing: 24) {
            Spacer()

            VStack(spacing: 8) {
                Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                    .font(.system(size: 48))
                    .foregroundStyle(MBTAColors.color(for: "green"))

                Text("Sync your commutes")
                    .font(.title2)
                    .fontWeight(.bold)

                Text("Everything else in MBTALive works without signing in. This just keeps your saved commute reminders the same across every device you use.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }

            VStack(spacing: 12) {
                SignInWithAppleButton(.signIn) { request in
                    request.requestedScopes = [.email]
                } onCompletion: { result in
                    switch result {
                    case .success(let authorization):
                        isSigningIn = true
                        Task {
                            await auth.handleAppleSignIn(authorization)
                            isSigningIn = false
                            dismiss()
                        }
                    case .failure(let error):
                        print("⚡ Sign in with Apple failed: \(error)")
                    }
                }
                .signInWithAppleButtonStyle(.black)
                .frame(height: 48)

                if googleConfigured {
                    Button {
                        isSigningIn = true
                        Task {
                            await auth.signInWithGoogle()
                            isSigningIn = false
                            if auth.isSignedIn { dismiss() }
                        }
                    } label: {
                        Label("Sign in with Google", systemImage: "globe")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .frame(height: 48)
                }
            }
            .padding(.horizontal, 32)
            .disabled(isSigningIn)

            if isSigningIn {
                ProgressView()
            }

            Spacer()

            Button("Not now") { dismiss() }
                .font(.subheadline)
                .padding(.bottom, 16)
        }
    }

    /// Google sign-in only shows once GoogleIOSClientID is actually set -
    /// otherwise the PKCE redirect scheme in Info.plist is still the
    /// unfilled placeholder, so presenting the button would fail rather
    /// than silently not offering it (see Info.plist's comment on
    /// GoogleIOSClientID).
    private var googleConfigured: Bool {
        guard let clientID = Bundle.main.object(forInfoDictionaryKey: "GoogleIOSClientID") as? String else {
            return false
        }
        return !clientID.isEmpty
    }
}

#Preview {
    SignInView()
}
