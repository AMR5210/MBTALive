//
//  AppAttestManager.swift
//  MBTALive
//
//  Apple App Attest client for the transit-api edge. Proves requests come from
//  a genuine build of this app so the login-free /v1 read API can stay open
//  without shipping a shared secret.
//
//  Opt-in and inert unless BOTH the Info.plist flag `AppAttestEnabled` is true
//  AND the device supports App Attest — which the Simulator does not. So in
//  the Simulator (and whenever the flag is off) `attestHeaders()` returns nil
//  and every request goes out unattested.
//
//  Flow: generate a hardware key once and attest it (registered server-side),
//  then sign a fresh server challenge per request to produce an assertion the
//  edge verifies. The MBTA key never lived here; this proves *app integrity*,
//  a different guarantee.
//

import Foundation
import DeviceCheck
import CryptoKit

final class AppAttestManager {
    static let shared = AppAttestManager()
    private init() {}

    private let service = DCAppAttestService.shared
    private let keyIDDefaultsKey = "appAttestKeyID"

    /// Off unless explicitly enabled AND the device can attest (never in the Simulator).
    var isEnabled: Bool {
        let flag = Bundle.main.object(forInfoDictionaryKey: "AppAttestEnabled") as? Bool ?? false
        return flag && service.isSupported
    }

    private var baseURL: String { ServiceConfig.transitAPI }

    /// Headers to attach to a protected request, or nil when attestation is
    /// off/unsupported/failing (callers then send the request unattested).
    func attestHeaders() async -> [String: String]? {
        guard isEnabled else { return nil }
        do {
            let keyID = try await ensureRegisteredKey()
            let challenge = try await fetchChallenge()
            let hash = Data(SHA256.hash(data: Data(challenge.utf8)))
            let assertion = try await service.generateAssertion(keyID, clientDataHash: hash)
            return [
                "X-Attest-Key-Id": keyID,
                "X-Attest-Assertion": assertion.base64EncodedString(),
                "X-Attest-Challenge": challenge,
            ]
        } catch {
            print("App Attest: assertion failed — \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: - Registration

    private func ensureRegisteredKey() async throws -> String {
        if let existing = UserDefaults.standard.string(forKey: keyIDDefaultsKey) {
            return existing
        }
        let keyID = try await service.generateKey()
        let challenge = try await fetchChallenge()
        let hash = Data(SHA256.hash(data: Data(challenge.utf8)))
        let attestation = try await service.attestKey(keyID, clientDataHash: hash)
        try await register(keyID: keyID, attestation: attestation, challenge: challenge)
        UserDefaults.standard.set(keyID, forKey: keyIDDefaultsKey)
        return keyID
    }

    private func fetchChallenge() async throws -> String {
        guard let url = URL(string: baseURL + "/v1/attest/challenge") else { throw MBTAError.invalidURL }
        let (data, _) = try await URLSession.shared.data(from: url)
        struct ChallengeResponse: Decodable { let challenge: String }
        return try JSONDecoder().decode(ChallengeResponse.self, from: data).challenge
    }

    private func register(keyID: String, attestation: Data, challenge: String) async throws {
        guard let url = URL(string: baseURL + "/v1/attest/register") else { throw MBTAError.invalidURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "key_id": keyID,
            "attestation": attestation.base64EncodedString(),
            "challenge": challenge,
        ])
        let (_, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 204 else {
            throw MBTAError.serverError(statusCode: (response as? HTTPURLResponse)?.statusCode ?? -1)
        }
    }
}
