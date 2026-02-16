//
//  GoogleOAuthPKCE.swift
//  MBTALive
//
//  Google Sign-In without the GoogleSignIn SDK: this is Google's own
//  documented "manual" OAuth2 flow for native apps that don't want the extra
//  dependency - Authorization Code + PKCE via ASWebAuthenticationSession (a
//  system-provided secure browser sheet, not an embedded web view), then a
//  direct code-for-token exchange from the device. Chosen specifically
//  because this repo's dev environment has no Xcode to safely add and
//  verify a new SPM package dependency by hand; ASWebAuthenticationSession
//  and CryptoKit are both built into iOS, so this needs nothing beyond
//  Apple's own frameworks - the same reasoning Sign in with Apple already
//  gets for free via AuthenticationServices.
//

import AuthenticationServices
import CryptoKit
import Foundation

enum GoogleOAuthPKCE {
    struct SignInError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    @MainActor
    static func signIn(
        clientID: String,
        presentationContextProvider: ASWebAuthenticationPresentationContextProviding
    ) async throws -> String {
        let scheme = reversedClientIDScheme(from: clientID)
        let redirectURI = "\(scheme):/oauth2redirect"
        let verifier = randomURLSafeString(length: 64)
        let challenge = codeChallenge(for: verifier)
        let state = randomURLSafeString(length: 16)

        guard var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth") else {
            throw SignInError(message: "failed to build Google authorization URL")
        }
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "openid email"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
        ]
        guard let authURL = components.url else {
            throw SignInError(message: "failed to build Google authorization URL")
        }

        // Held at function scope, not just inside the closure below: an
        // ASWebAuthenticationSession with no other strong reference can be
        // deallocated by ARC the instant .start() returns, before its
        // completion handler ever fires - an easy-to-miss bug with this API.
        var activeSession: ASWebAuthenticationSession?
        let callbackURL: URL = try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: authURL, callbackURLScheme: scheme) { url, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let url {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(throwing: SignInError(message: "no callback URL from Google"))
                }
            }
            session.presentationContextProvider = presentationContextProvider
            session.prefersEphemeralWebBrowserSession = true
            activeSession = session
            session.start()
        }
        activeSession = nil

        guard let callbackComponents = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false),
              let returnedState = callbackComponents.queryItems?.first(where: { $0.name == "state" })?.value,
              returnedState == state,
              let code = callbackComponents.queryItems?.first(where: { $0.name == "code" })?.value
        else {
            // A state mismatch here specifically means the callback wasn't
            // the one this session's own request initiated - reject rather
            // than proceed, since that's exactly what the state parameter
            // exists to catch (CSRF on the redirect step).
            throw SignInError(message: "invalid or unexpected authorization callback")
        }

        return try await exchangeCode(code: code, verifier: verifier, redirectURI: redirectURI, clientID: clientID)
    }

    private static func exchangeCode(code: String, verifier: String, redirectURI: String, clientID: String) async throws -> String {
        guard let tokenURL = URL(string: "https://oauth2.googleapis.com/token") else {
            throw SignInError(message: "invalid token endpoint")
        }
        var request = URLRequest(url: tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        let params = [
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": redirectURI,
            "client_id": clientID,
            "code_verifier": verifier,
        ]
        request.httpBody = params
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: "&")
            .data(using: .utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
            throw SignInError(message: "Google token exchange failed")
        }

        struct TokenResponse: Decodable {
            let idToken: String
            enum CodingKeys: String, CodingKey { case idToken = "id_token" }
        }
        let decoded = try JSONDecoder().decode(TokenResponse.self, from: data)
        return decoded.idToken
    }

    /// Google iOS client IDs look like "1234-abc.apps.googleusercontent.com";
    /// the PKCE redirect scheme convention is that reversed:
    /// "com.googleusercontent.apps.1234-abc".
    private static func reversedClientIDScheme(from clientID: String) -> String {
        let firstComponent = clientID.split(separator: ".").first.map(String.init) ?? clientID
        return "com.googleusercontent.apps.\(firstComponent)"
    }

    private static func randomURLSafeString(length: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: length)
        _ = SecRandomCopyBytes(kSecRandomDefault, length, &bytes)
        return base64URLEncode(Data(bytes))
    }

    private static func codeChallenge(for verifier: String) -> String {
        let hash = SHA256.hash(data: Data(verifier.utf8))
        return base64URLEncode(Data(hash))
    }

    private static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
