//
//  AccountService.swift
//  MBTALive
//
//  HTTP client for account-service - identity (Apple/Google login, session
//  refresh) and, once signed in, per-user commute sync. One client for both
//  because the backend is one service too (see
//  mbtalive-platform/services/account-service/README.md's "Why one service,
//  not auth-service + commute-sync-api" - the same reasoning applies here:
//  there's no concrete reason to split the client either).
//
//  Reuses MBTAError from MBTAService.swift, same as InsightsService.swift.
//
//  IMPORTANT: account-service is cluster-internal only (no cloud
//  LoadBalancer). Default assumes `kubectl -n mbtalive port-forward
//  svc/account-service 8081:8080` running locally - see Info.plist's
//  AccountServiceBaseURL comment.
//

import Foundation

class AccountService {
    /// account-service base URL. See ServiceConfig.
    private var baseURL: String { ServiceConfig.accountService }

    private func decoder() -> JSONDecoder { .rfc3339() }
    private func encoder() -> JSONEncoder { .rfc3339() }

    // MARK: - Auth

    func loginWithApple(identityToken: String) async throws -> SessionTokens {
        try await send("POST", "/v1/auth/apple", body: ["token": identityToken])
    }

    func loginWithGoogle(idToken: String) async throws -> SessionTokens {
        try await send("POST", "/v1/auth/google", body: ["token": idToken])
    }

    func refresh(refreshToken: String) async throws -> SessionTokens {
        try await send("POST", "/v1/auth/refresh", body: ["refresh_token": refreshToken])
    }

    func logout(refreshToken: String) async throws {
        try await sendNoContent("POST", "/v1/auth/logout", body: ["refresh_token": refreshToken])
    }

    // MARK: - Commutes

    func listCommutes(accessToken: String) async throws -> [CommuteSyncDTO] {
        try await send("GET", "/v1/commutes", bearer: accessToken)
    }

    func createCommute(_ dto: CommuteSyncDTO, accessToken: String) async throws -> CommuteSyncDTO {
        try await send("POST", "/v1/commutes", bearer: accessToken, body: dto)
    }

    func updateCommute(_ dto: CommuteSyncDTO, accessToken: String) async throws -> CommuteSyncDTO {
        try await send("PUT", "/v1/commutes/\(dto.id)", bearer: accessToken, body: dto)
    }

    func deleteCommute(id: String, accessToken: String) async throws {
        let request = try makeRequest("DELETE", "/v1/commutes/\(id)", bearer: accessToken)
        _ = try await executeNoContent(request)
    }

    // MARK: - Request plumbing

    private func makeRequest(_ method: String, _ path: String, bearer: String?) throws -> URLRequest {
        guard let url = URL(string: baseURL + path) else {
            throw MBTAError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let bearer {
            request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private func send<T: Decodable>(_ method: String, _ path: String, bearer: String? = nil) async throws -> T {
        var request = try makeRequest(method, path, bearer: bearer)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return try await execute(request)
    }

    private func send<Body: Encodable, T: Decodable>(
        _ method: String, _ path: String, bearer: String? = nil, body: Body
    ) async throws -> T {
        var request = try makeRequest(method, path, bearer: bearer)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try encoder().encode(body)
        return try await execute(request)
    }

    private func sendNoContent<Body: Encodable>(
        _ method: String, _ path: String, bearer: String? = nil, body: Body
    ) async throws {
        var request = try makeRequest(method, path, bearer: bearer)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try encoder().encode(body)
        _ = try await executeNoContent(request)
    }

    private func execute<T: Decodable>(_ request: URLRequest) async throws -> T {
        let data = try await executeNoContent(request)
        do {
            return try decoder().decode(T.self, from: data)
        } catch {
            throw MBTAError.decodingError(String(describing: error))
        }
    }

    /// Performs the request and returns the raw response body, having
    /// already checked the status code - shared by both the decoding and
    /// no-content (204) paths so the "what counts as success" logic lives
    /// in exactly one place. Accepts 200/201/204 and maps 401 to .unauthorized.
    private func executeNoContent(_ request: URLRequest) async throws -> Data {
        try await HTTPClient.data(for: request, accepting: [200, 201, 204], unauthorizedOn401: true)
    }
}
