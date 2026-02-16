//
//  HTTPSupport.swift
//  MBTALive
//
//  Shared HTTP plumbing for the app's service clients (MBTAService,
//  InsightsService, AccountService):
//
//   - RFC3339 date parsing. The Go backends marshal time.Time as RFC3339 with
//     variable fractional-second precision; Foundation's built-in `.iso8601`
//     strategy only handles the no-fractional case. RFC3339 tries both, and is
//     the single source for the JSONDecoder date strategy (Account/Insights)
//     AND the manual string->Date parsing (transit predictions/stream).
//
//   - The URLSession -> HTTPURLResponse -> status-check -> error-map pipeline.
//     HTTPClient.data keeps each caller's exact behavior via parameters
//     (accepted status codes, transport-error mapping, whether 401 maps to
//     .unauthorized) rather than forcing one policy on all of them.
//

import Foundation

// MARK: - RFC3339

/// Parses/formats RFC3339 timestamps with optional fractional seconds. A plain
/// and a fractional formatter are cached (formatter creation is expensive) and
/// only one ever matches a given string, so try-order doesn't affect the result.
enum RFC3339 {
    private static let plain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static func date(from raw: String) -> Date? {
        plain.date(from: raw) ?? fractional.date(from: raw)
    }

    static func string(from date: Date) -> String {
        plain.string(from: date)
    }
}

extension JSONDecoder {
    /// Decoder whose date strategy accepts RFC3339 with or without fractional
    /// seconds - used by the clients that decode dates directly into `Date`.
    static func rfc3339() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            guard let date = RFC3339.date(from: raw) else {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Expected RFC3339 date string, got \(raw)"
                )
            }
            return date
        }
        return decoder
    }
}

extension JSONEncoder {
    /// Encoder that emits RFC3339 (no fractional seconds), matching what the
    /// Go backends accept.
    static func rfc3339() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(RFC3339.string(from: date))
        }
        return encoder
    }
}

// MARK: - HTTPClient

/// Shared request transport: performs the request, validates the HTTP status,
/// and returns the raw body (decoding stays with each caller, since decoders
/// differ). Behavior is parameterized so each client keeps exactly what it had.
enum HTTPClient {
    static func data(
        for request: URLRequest,
        session: URLSession = .shared,
        accepting: Set<Int> = [200],
        unauthorizedOn401: Bool = false,
        mapTransportError: (Error) -> MBTAError = { MBTAError.unknown($0) }
    ) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw mapTransportError(error)
        }
        guard let http = response as? HTTPURLResponse else {
            throw MBTAError.unknown(NSError(domain: "Invalid response", code: -1))
        }
        guard accepting.contains(http.statusCode) else {
            if unauthorizedOn401, http.statusCode == 401 {
                throw MBTAError.unauthorized
            }
            throw MBTAError.serverError(statusCode: http.statusCode)
        }
        return data
    }
}
