//
//  MBTAStreamingService.swift
//  MBTALive
//
//  Created by Akshay M R on 02/18/26.
//
//  Implements Server-Sent Events (SSE) streaming for MBTA real-time predictions.
//
//  The MBTA V3 API supports SSE on the /predictions endpoint. A single persistent
//  connection receives push updates instead of polling every 30 seconds. The server
//  sends four event types:
//    - reset:  Full replacement of all predictions (sent on first connect and after reconnect)
//    - add:    A new prediction appeared (new train entered service)
//    - update: An existing prediction's time or status changed
//    - remove: A prediction was removed (train departed or cancelled)
//
//  Only the initial connection counts against the API rate limit.
//  The open stream is effectively free — the server pushes when it has data.
//
//  Schedules do NOT support SSE. They are fetched separately by the ViewModel
//  on a slower cadence (every 60-90 seconds) since timetable data rarely changes.

import Foundation
import Combine

// MARK: - Streaming State

enum StreamingState: Equatable {
    case disconnected
    case connecting
    case connected
    case failed(reason: String)
    
    var isLive: Bool { self == .connected }
}

// MARK: - SSE Event

private struct SSEEvent {
    let type: String    // "reset", "add", "update", "remove"
    let data: String    // Raw JSON string
}

// MARK: - MBTAStreamingService

/// Main-actor isolated: all mutable state (livePredictions, receiveBuffer,
/// reconnect counters) is touched only on the main actor. Public control
/// methods are called from the @MainActor ViewModel, and URLSession delivers
/// its delegate callbacks on `.main` (see streamSession), so there is a single
/// serial context - no cross-thread races and no scattered DispatchQueue hops.
@MainActor
final class MBTAStreamingService: NSObject {

    // MARK: - Public Interface
    
    /// Emits the current merged set of live predictions whenever anything changes.
    /// The ViewModel subscribes to this and blends with schedule data.
    let predictionsPublisher = PassthroughSubject<[TrainArrival], Never>()
    
    /// Emits the current streaming connection state.
    let statePublisher = CurrentValueSubject<StreamingState, Never>(.disconnected)
    
    // MARK: - Private State
    
    /// In-memory store of all current live predictions, keyed by prediction ID.
    /// Updated by reset/add/update/remove events from the stream.
    private var livePredictions: [String: TrainArrival] = [:]

    /// The active URLSession data task receiving the stream.
    private var streamTask: URLSessionDataTask?
    
    /// A dedicated URLSession configured for streaming (no timeout, delegate-based).
    private lazy var streamSession: URLSession = {
        let config = URLSessionConfiguration.default
        // No timeout — SSE connections are meant to be long-lived.
        config.timeoutIntervalForRequest = .infinity
        config.timeoutIntervalForResource = .infinity
        // Deliver delegate callbacks on the main queue so all state access
        // stays on the main actor (the connection is event-driven and the
        // payloads are small, so parsing on main is fine at this scale).
        return URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }()
    
    /// Buffer for assembling partial SSE frames as data arrives.
    private var receiveBuffer = ""
    
    /// The stop ID and optional route ID currently being streamed.
    private var currentStopId: String?
    private var currentRouteId: String?
    
    /// Reconnection state with exponential backoff.
    private var reconnectAttempt = 0
    private var reconnectTask: Task<Void, Never>?
    private let maxReconnectDelay: TimeInterval = 60
    
    /// Whether the stream should be active (false when app is backgrounded).
    private var shouldStream = false
    
    /// transit-api base URL (our BFF). The live stream comes from
    /// /v1/predictions/stream, which emits our own Arrival events (MBTA key +
    /// destination resolution handled server-side) - so no MBTA key or MBTA
    /// JSON:API shape ever reaches the app. See ServiceConfig.
    private var baseURL: String { ServiceConfig.transitAPI }

    // MARK: - Singleton

    static let shared = MBTAStreamingService()
    private override init() { super.init() }

    // MARK: - Public Control
    
    /// Open a streaming connection for predictions at the given stop.
    /// `routeIds` scopes the stream to the routes serving this stop; destination
    /// names are resolved server-side (transit-api), so no per-route prefetch.
    func startStreaming(stopId: String, routeIds: [String] = []) {
        shouldStream = true

        // Treat the sorted routeIds as a stable key to detect stop changes
        let routeKey = routeIds.sorted().joined(separator: ",")
        if currentStopId == stopId, currentRouteId == routeKey,
           statePublisher.value == .connected || statePublisher.value == .connecting {
            return
        }

        currentStopId = stopId
        currentRouteId = routeKey
        reconnectAttempt = 0

        livePredictions.removeAll()

        openStream()
    }
    
    /// Close the stream and stop reconnection. Called when app backgrounds.
    func stopStreaming() {
        shouldStream = false
        reconnectTask?.cancel()
        reconnectTask = nil
        streamTask?.cancel()
        streamTask = nil
        statePublisher.send(.disconnected)
        print("📡 SSE stream closed")
    }
    
    /// Resume streaming after returning from background (uses last stop/route).
    func resumeStreaming() {
        guard let stopId = currentStopId else { return }
        shouldStream = true
        reconnectAttempt = 0
        openStream(stopId: stopId, routeId: currentRouteId)
    }
    
    // MARK: - Stream Lifecycle
    
    private func openStream(stopId: String? = nil, routeId: String? = nil) {
        // Use provided params or fall back to current
        let sid = stopId ?? currentStopId
        let rid = routeId ?? currentRouteId
        
        guard let sid else { return }
        
        // Cancel any existing stream
        streamTask?.cancel()
        streamTask = nil
        receiveBuffer = ""
        
        // Build URL - transit-api's SSE relay (key added server-side).
        var urlString = "\(baseURL)/v1/predictions/stream?stop_id=\(sid)"
        if let rid, !rid.isEmpty { urlString += "&route_id=\(rid)" }

        guard let url = URL(string: urlString) else {
            statePublisher.send(.failed(reason: "Invalid streaming URL"))
            return
        }
        
        // Build request with SSE accept header
        var request = URLRequest(url: url)
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        
        statePublisher.send(.connecting)
        print("📡 SSE connecting to stop: \(sid)\(rid.map { " route: \($0)" } ?? "")")

        // Attach an App Attest assertion when enabled (async because it fetches
        // a challenge). Disabled/Simulator → attestHeaders() returns nil
        // immediately and the stream starts unchanged.
        Task { [weak self] in
            guard let self else { return }
            var request = request
            if let headers = await AppAttestManager.shared.attestHeaders() {
                for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
            }
            self.streamTask = self.streamSession.dataTask(with: request)
            self.streamTask?.resume()
        }
    }
    
    /// Schedule a reconnection with exponential backoff (2s, 4s, 8s … up to 60s).
    private func scheduleReconnect() {
        guard shouldStream else { return }
        
        reconnectTask?.cancel()
        
        let delay = min(pow(2.0, Double(reconnectAttempt)), maxReconnectDelay)
        reconnectAttempt += 1
        
        print("📡 SSE reconnecting in \(Int(delay))s (attempt \(reconnectAttempt))")
        
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.openStream()
        }
    }
    
    // MARK: - SSE Frame Parsing
    
    /// Parse raw SSE text data as it arrives. SSE frames are separated by double newlines.
    /// Each frame may contain multiple `field: value` lines.
    private func processReceivedText(_ text: String) {
        receiveBuffer += text
        
        // SSE frames are separated by two newlines (\n\n or \r\n\r\n)
        // Process complete frames, leaving any partial frame in the buffer.
        let frameDelimiter = "\n\n"
        
        while let range = receiveBuffer.range(of: frameDelimiter) {
            let frame = String(receiveBuffer[receiveBuffer.startIndex..<range.lowerBound])
            receiveBuffer = String(receiveBuffer[range.upperBound...])
            
            if !frame.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                parseFrame(frame)
            }
        }
    }
    
    /// Parse a single complete SSE frame into an event type and JSON data string.
    private func parseFrame(_ frame: String) {
        var eventType = "message"
        var dataLines: [String] = []
        
        for line in frame.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            
            if trimmed.hasPrefix("event:") {
                eventType = String(trimmed.dropFirst(6)).trimmingCharacters(in: .whitespaces)
            } else if trimmed.hasPrefix("data:") {
                let dataContent = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                dataLines.append(dataContent)
            }
            // Ignore "id:" and "retry:" fields
        }
        
        let data = dataLines.joined(separator: "\n")
        guard !data.isEmpty, data != "null" else { return }
        
        let event = SSEEvent(type: eventType, data: data)
        handleEvent(event)
    }
    
    // MARK: - Event Handling
    
    private func handleEvent(_ event: SSEEvent) {
        switch event.type {
        case "reset":
            handleReset(event.data)
        case "add":
            handleAdd(event.data)
        case "update":
            handleUpdate(event.data)
        case "remove":
            handleRemove(event.data)
        default:
            break // Unknown event type — ignore
        }
    }
    
    /// transit-api /v1 arrival event shape (owned - see transit-api/openapi.yaml).
    /// Destination is resolved server-side, so there's no headsign/direction
    /// fallback logic here.
    private struct StreamArrival: Decodable {
        let id: String
        let routeId: String
        let tripId: String
        let directionId: Int
        let destination: String
        let arrivalTime: String?
        let departureTime: String?
        let realTime: Bool

        enum CodingKeys: String, CodingKey {
            case id, destination
            case routeId = "route_id"
            case tripId = "trip_id"
            case directionId = "direction_id"
            case arrivalTime = "arrival_time"
            case departureTime = "departure_time"
            case realTime = "real_time"
        }
    }

    /// reset = full current state as a JSON array of owned arrivals.
    private func handleReset(_ jsonString: String) {
        guard let jsonData = jsonString.data(using: .utf8) else { return }
        do {
            let arrivals = try JSONDecoder().decode([StreamArrival].self, from: jsonData)
            livePredictions.removeAll()
            for a in arrivals {
                if let arrival = toArrival(a) { livePredictions[arrival.id] = arrival }
            }
            print("📡 SSE reset: \(livePredictions.count) predictions")
            publish()
        } catch {
            print("📡 SSE reset parse error: \(error)")
        }
    }

    /// add/update = a single owned arrival object — upsert by id.
    private func upsert(_ jsonString: String, label: String) {
        guard let jsonData = jsonString.data(using: .utf8) else { return }
        do {
            let a = try JSONDecoder().decode(StreamArrival.self, from: jsonData)
            if let arrival = toArrival(a) {
                livePredictions[arrival.id] = arrival
                publish()
            }
        } catch {
            print("📡 SSE \(label) parse error: \(error)")
        }
    }

    private func handleAdd(_ jsonString: String) { upsert(jsonString, label: "add") }
    private func handleUpdate(_ jsonString: String) { upsert(jsonString, label: "update") }

    /// remove = {"id": "<prediction id>"}.
    private func handleRemove(_ jsonString: String) {
        guard let jsonData = jsonString.data(using: .utf8) else { return }
        struct Removal: Decodable { let id: String }
        guard let removal = try? JSONDecoder().decode(Removal.self, from: jsonData),
              !removal.id.isEmpty else { return }
        livePredictions.removeValue(forKey: removal.id)
        publish()
    }

    // MARK: - Publishing

    /// Emit the current sorted prediction list to subscribers. Live-only (no
    /// schedules here), dropping trains more than 60s past due.
    private func publish() {
        let sorted = ArrivalMerger.merge(
            live: Array(livePredictions.values),
            schedules: [],
            staleCutoff: Date().addingTimeInterval(-60)
        )
        predictionsPublisher.send(sorted)
    }

    // MARK: - Mapping

    private func toArrival(_ s: StreamArrival) -> TrainArrival? {
        let timeString = s.arrivalTime ?? s.departureTime
        guard let timeString, let date = RFC3339.date(from: timeString) else { return nil }
        return TrainArrival(
            id: s.id,
            arrivalTime: date,
            routeId: s.routeId,
            destination: s.destination,
            directionId: s.directionId,
            tripId: s.tripId,
            isRealTime: s.realTime,
            stopSequence: nil
        )
    }
}

// MARK: - URLSessionDataDelegate

extension MBTAStreamingService: URLSessionDataDelegate {
    
    // These callbacks are delivered on `.main` (see streamSession's
    // delegateQueue), so we are already on the main actor - assumeIsolated
    // gives synchronous, in-order access to the actor's state without a Task
    // hop (which could reorder SSE frames).

    nonisolated func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let httpResponse = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            return
        }
        MainActor.assumeIsolated {
            if httpResponse.statusCode == 200 {
                completionHandler(.allow)
                reconnectAttempt = 0  // connection established — reset backoff
                statePublisher.send(.connected)
                print("📡 SSE connected (HTTP 200)")
            } else {
                completionHandler(.cancel)
                print("📡 SSE HTTP error: \(httpResponse.statusCode)")
                statePublisher.send(.failed(reason: "HTTP \(httpResponse.statusCode)"))
                scheduleReconnect()
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let text = String(data: data, encoding: .utf8) else { return }
        MainActor.assumeIsolated {
            processReceivedText(text)
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        MainActor.assumeIsolated {
            if let error {
                // Ignore cancellations triggered by stopStreaming() or stop switches
                let nsError = error as NSError
                if nsError.code == NSURLErrorCancelled { return }
                print("📡 SSE connection lost: \(error.localizedDescription)")
                statePublisher.send(.failed(reason: error.localizedDescription))
            } else {
                print("📡 SSE connection closed by server")
                statePublisher.send(.disconnected)
            }
            // Reconnect unless explicitly stopped
            if shouldStream {
                scheduleReconnect()
            }
        }
    }
}
