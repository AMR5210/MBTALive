//
//  AuthViewModel.swift
//  MBTALive
//
//  Owns sign-in state and the session lifecycle (login, silent refresh,
//  logout). This is the one thing login unlocks in this app: nothing here
//  gates Arrivals/Insights/Ask MBTALive - see
//  mbtalive-platform/services/account-service/README.md.
//

import AuthenticationServices
import Foundation
import UIKit
import Combine

@MainActor
final class AuthViewModel: NSObject, ObservableObject {
    static let shared = AuthViewModel()

    @Published private(set) var isSignedIn: Bool = false

    private let service = AccountService()
    private let sessionKey = "session"
    private var session: StoredSession? {
        didSet { isSignedIn = session != nil }
    }

    private override init() {
        super.init()
        if let data = KeychainStore.load(forKey: sessionKey),
           let stored = try? JSONDecoder().decode(StoredSession.self, from: data) {
            session = stored
        }
    }

    // MARK: - Sign in with Apple

    /// Called from SignInView's SignInWithAppleButton onCompletion handler.
    func handleAppleSignIn(_ authorization: ASAuthorization) async {
        guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
              let tokenData = credential.identityToken,
              let identityToken = String(data: tokenData, encoding: .utf8)
        else {
            print("⚡ Sign in with Apple returned no identity token")
            return
        }
        await completeLogin { try await self.service.loginWithApple(identityToken: identityToken) }
    }

    // MARK: - Google Sign-In (PKCE, no SDK - see GoogleOAuthPKCE.swift)

    func signInWithGoogle() async {
        guard let clientID = Bundle.main.object(forInfoDictionaryKey: "GoogleIOSClientID") as? String,
              !clientID.isEmpty
        else {
            print("⚡ GoogleIOSClientID not configured - see Info.plist")
            return
        }
        do {
            let idToken = try await GoogleOAuthPKCE.signIn(clientID: clientID, presentationContextProvider: self)
            await completeLogin { try await self.service.loginWithGoogle(idToken: idToken) }
        } catch {
            print("⚡ Google sign-in failed: \(error)")
        }
    }

    private func completeLogin(_ login: () async throws -> SessionTokens) async {
        do {
            let tokens = try await login()
            persist(StoredSession(tokens: tokens))
            await CommuteManager.shared.syncFromServer()
        } catch {
            print("⚡ Sign-in failed: \(error)")
        }
    }

    // MARK: - Sign out

    func signOut() async {
        if let refreshToken = session?.refreshToken {
            try? await service.logout(refreshToken: refreshToken)
        }
        session = nil
        KeychainStore.delete(forKey: sessionKey)
    }

    // MARK: - Access token for other callers (CommuteManager's sync push/pull)

    enum AuthError: Error {
        case notSignedIn
    }

    /// Returns a fresh access token, silently refreshing first if the
    /// current one is at or past its slack window. Throws `.notSignedIn` if
    /// there's no session, or whatever the refresh call throws if the
    /// refresh token itself is no longer valid - either way, the caller
    /// should treat failure as "this write doesn't get synced right now,"
    /// never as a reason to fail the local operation that triggered it.
    func validAccessToken() async throws -> String {
        guard let current = session else {
            throw AuthError.notSignedIn
        }
        if current.isAccessTokenFresh {
            return current.accessToken
        }
        let tokens = try await service.refresh(refreshToken: current.refreshToken)
        let refreshed = StoredSession(tokens: tokens)
        persist(refreshed)
        return refreshed.accessToken
    }

    private func persist(_ stored: StoredSession) {
        session = stored
        if let data = try? JSONEncoder().encode(stored) {
            KeychainStore.save(data, forKey: sessionKey)
        }
    }
}

extension AuthViewModel: ASWebAuthenticationPresentationContextProviding {
    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        for scene in UIApplication.shared.connectedScenes {
            if let windowScene = scene as? UIWindowScene,
               let window = windowScene.windows.first(where: { $0.isKeyWindow }) {
                return window
            }
        }
        return ASPresentationAnchor()
    }
}
