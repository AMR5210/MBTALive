//
//  TrainViewModel.swift
//  MBTALive
//
//  Created by Akshay M R on 11/10/25.
//

import Foundation
import Combine

@MainActor
class TrainViewModel: ObservableObject {
    
    // MARK: - Streaming State
    
    /// True when the SSE stream is live. Used by the UI to show the streaming indicator.
    @Published var isStreaming = false
    
    /// True when streaming failed and we fell back to polling.
    @Published var isPollingFallback = false
    
    /// True while the stops cache is being refreshed in the background after a cache hit.
    @Published var isRefreshingStopsCache = false
    
    // MARK: - Published State
    
    @Published var arrivals: [TrainArrival] = []
    @Published var routes: [RouteInfo] = []
    
    /// The currently selected stop (primary selection — drives everything)
    @Published var selectedStop: StopInfo?
    
    /// Kept for backward compatibility (favorites, commutes, widget).
    /// Auto-derived from arrivals when possible.
    @Published var selectedRoute: RouteInfo?
    
    @Published var isLoading = false
    @Published var errorMessage: String?
    
    // Direction filter (by destination name)
    @Published var selectedDirectionFilter: DirectionFilter = .all
    @Published var availableDirections: [DirectionInfo] = []
    
    // Route filter (for multi-line stops like Park Street)
    @Published var selectedRouteFilter: RouteFilter = .all
    @Published var availableRouteFilters: [String] = []  // Route IDs present in arrivals
    
    @Published var favorites: [Favorite] = []
    @Published var currentIsFavorited: Bool = false
    
    @Published var lastUpdated: Date?
    @Published var isAutoRefreshEnabled = true
    @Published var isRetrying = false
    
    /// Active service alerts for the current stop and its routes.
    /// Empty array means no disruptions — the banner is hidden.
    @Published var activeAlerts: [ServiceAlert] = []
    
    /// Set of alert IDs the user has dismissed this session.
    /// Dismissed alerts are hidden until the stop changes or the app restarts.
    @Published var dismissedAlertIds: Set<String> = []
    
    /// Alerts that are active and not dismissed by the user.
    var visibleAlerts: [ServiceAlert] {
        activeAlerts
            .filter { !dismissedAlertIds.contains($0.id) }
            .sorted { $0.severity > $1.severity }  // Severe first
    }
    
    // MARK: - Search
    
    /// All unique station names for search, loaded once on startup
    @Published var allStationNames: [StationSearchResult] = []
    
    /// Current search query text
    @Published var searchText = ""
    
    /// Whether the search results dropdown is visible
    @Published var isSearchActive = false
    
    /// Filtered search results based on current query
    var searchResults: [StationSearchResult] {
        StationSearchIndex.filter(allStationNames, query: searchText)
    }
    
    // MARK: - Private State
    
    private let maxRetries = 2
    private var autoRefreshTask: Task<Void, Never>?      // Polling fallback loop
    private var scheduleRefreshTask: Task<Void, Never>?   // Schedule refresh loop
    private var streamingCancellables = Set<AnyCancellable>()
    private let minimumRefreshInterval: TimeInterval = 30
    private var currentStopName: String?
    
    // MARK: - Smart Refresh Cadence

    /// Three-tier cadence (active/idle/dormant) that paces the polling-fallback
    /// and schedule-refresh loops. SSE streaming is push-based and unaffected.
    private var cadence = RefreshCadence()

    /// Record a user interaction, resetting the cadence to the active tier.
    /// Call this on any gesture or deliberate action by the user.
    func recordInteraction() {
        cadence.recordInteraction()
    }
    
    /// The last set of live predictions received from the stream.
    /// Combined with schedule data to produce the final `arrivals` array.
    private var latestStreamPredictions: [TrainArrival] = []
    
    /// The last set of schedule data fetched by the 60-second poller.
    private var latestSchedules: [TrainArrival] = []
    
    /// All raw stops from the API (includes child stops per platform/direction).
    private var allRawStops: [StopInfo] = []
    
    private(set) var isInitialLoadComplete = false
    
    // MARK: - Prefetch Cache
    
    /// A single prefetched result for one stop.
    private struct PrefetchEntry {
        let arrivals: [TrainArrival]
        let fetchedAt: Date
        
        /// Entries older than 60 seconds are considered stale.
        /// Stale data is still shown immediately, but a background refresh runs silently.
        var isStale: Bool {
            Date().timeIntervalSince(fetchedAt) > 60
        }
    }
    
    /// In-memory prefetch store keyed by stop name.
    /// Written from background tasks, read on the main actor when switching stops.
    private var prefetchCache: [String: PrefetchEntry] = [:]
    
    /// The task currently running background prefetches.
    /// Cancelled whenever the selected stop changes so we don't waste calls.
    private var prefetchTask: Task<Void, Never>?
    
    /// The stop name for which we already ran a prefetch this session.
    /// Prevents re-prefetching on every auto-refresh cycle — we only need to
    /// warm the cache once per stop, not every 30 seconds.
    private var prefetchedStopName: String?
    
    /// Whether the currently shown arrivals came from the prefetch cache and are being
    /// refreshed in the background. The UI shows a subtle “Updating…” badge when true.
    @Published var isShowingPrefetchedData = false
    
    // MARK: - Types
    
    var filteredArrivals: [TrainArrival] {
        var result = arrivals
        
        // Apply route filter
        if case .route(let routeId) = selectedRouteFilter {
            result = result.filter { $0.routeId == routeId }
        }
        
        // Apply direction filter
        if case .destination(let name) = selectedDirectionFilter {
            result = result.filter { $0.destination == name }
        }
        
        return result
    }
    
    enum DirectionFilter: Hashable, Identifiable {
        case all
        case destination(name: String)
        
        var id: String {
            switch self {
            case .all: return "all"
            case .destination(let name): return "dest_\(name)"
            }
        }
        
        var displayName: String {
            switch self {
            case .all: return "All Trains"
            case .destination(let name): return name
            }
        }
    }
    
    enum RouteFilter: Hashable, Identifiable {
        case all
        case route(id: String)
        
        var id: String {
            switch self {
            case .all: return "all_routes"
            case .route(let id): return "route_\(id)"
            }
        }
    }
    
    struct DirectionInfo: Hashable, Identifiable {
        let id: String
        let name: String
    }
    
    /// A station search result with name and the route IDs that serve it
    struct StationSearchResult: Identifiable {
        let id: String  // Stop ID
        let name: String
        let routeIds: [String]
        let stop: StopInfo
    }
    
    private let service = MBTAService()
    private let favoritesStore = FavoritesStore()
    
    // MARK: - Initialization
    
    /// Load routes and all stops on startup. Restores last selection and loads arrivals.
    ///
    /// On warm launches (cache hit) this completes almost instantly — the search index
    /// is ready before the first frame renders. A background refresh keeps the cache warm
    /// for next time without blocking the UI.
    func loadInitialData() async {
        isLoading = true
        errorMessage = nil
        
        do {
            // Fetch routes and all stops in parallel.
            // fetchAllStops() returns from cache instantly on warm launches (0 API calls),
            // or fetches from the network on first launch / stale cache (1 API call).
            async let routesResult = service.fetchRoutes()
            async let allStopsResult = service.fetchAllStops()
            
            routes = try await routesResult
            allRawStops = try await allStopsResult
            
            // Build the search index: deduplicate by name, attach route info
            buildSearchIndex()
            
            // If the cache was warm, a background refresh is already running in MBTAService.
            // Mirror that state in the ViewModel so the UI can optionally show a subtle indicator.
            let cacheAge = (UserDefaults.standard.object(forKey: service.allStopsCacheDateKey) as? Date)
                .map { Date().timeIntervalSince($0) } ?? .infinity
            if cacheAge < 24 * 60 * 60 {
                // Cache was used — background refresh is in-flight
                isRefreshingStopsCache = true
                Task {
                    // The refresh is fire-and-forget inside MBTAService, so clear the
                    // flag after a generous window rather than on actual completion.
                    try? await Task.sleep(nanoseconds: 10_000_000_000) // 10 seconds
                    await MainActor.run { self.isRefreshingStopsCache = false }
                }
            }
            
            // Try to restore last selected stop
            if let lastStopId = UserSettingsManager.shared.getLastStopId(),
               let savedStop = allRawStops.first(where: { $0.id == lastStopId }) {
                selectedStop = savedStop
                searchText = savedStop.attributes.name
                await loadArrivals()
            } else {
                // No saved stop — leave the search prompt visible, let user choose
                selectedStop = nil
            }
        } catch {
            if let mbtaError = error as? MBTAError {
                errorMessage = mbtaError.userMessage
            } else {
                errorMessage = "Failed to load data: \(error.localizedDescription)"
            }
        }
        
        loadFavorites()
        isInitialLoadComplete = true
        isLoading = false
    }
    
    /// Build the searchable station list from all raw stops.
    private func buildSearchIndex() {
        allStationNames = StationSearchIndex.build(from: allRawStops)
    }
    
    // MARK: - Station Selection
    
    /// Called when the user taps a search result. A station result is just a
    /// stop with its grouped name, so this defers to selectStop.
    func selectStation(_ station: StationSearchResult) {
        selectStop(station.stop)
    }

    /// Called when the user taps a search result or nearest stop is found
    func selectStop(_ stop: StopInfo) {
        recordInteraction()
        prefetchedStopName = nil  // New stop — allow prefetch to run again
        selectedStop = stop
        searchText = stop.attributes.name
        isSearchActive = false
        
        UserSettingsManager.shared.saveLastStop(id: stop.id)
        
        Task { await loadArrivals() }
    }
    
    // MARK: - Load Arrivals
    
    /// Load arrivals for the selected stop across all routes.
    ///
    /// If the stop has been prefetched recently (< 60s old), displays data immediately
    /// with no spinner, then refreshes quietly in the background.
    /// Otherwise shows the standard loading spinner and fetches normally.
    func loadArrivals() async {
        guard let stop = selectedStop else { return }
        
        // Cancel any in-flight prefetch — we're now loading this stop for real
        prefetchTask?.cancel()
        prefetchTask = nil
        
        let stationName = stop.attributes.name
        let allSiblingIds = allRawStops
            .filter { $0.attributes.name == stationName }
            .map { $0.id }
        let stopIdsForQuery = allSiblingIds.isEmpty ? stop.id : allSiblingIds.joined(separator: ",")
        
        print("🚇 Loading arrivals for \(stationName)")
        
        // Check prefetch cache — serve immediately if fresh enough
        if let cached = prefetchCache[stationName] {
            prefetchCache.removeValue(forKey: stationName)  // consume the entry
            
            // Show prefetched data straight away — no spinner
            arrivals = cached.arrivals
            latestStreamPredictions = cached.arrivals.filter { $0.isRealTime }
            latestSchedules = cached.arrivals.filter { !$0.isRealTime }
            lastUpdated = cached.fetchedAt
            updateAvailableRouteFilters()
            updateAvailableDirections()
            deriveSelectedRoute()
            updateCurrentFavoriteStatus()
            
            if cached.isStale {
                // Data is older than 60s — show it but signal a background refresh is running
                isShowingPrefetchedData = true
                print("🟡 Showing stale prefetch for \(stationName) — refreshing in background")
            } else {
                isShowingPrefetchedData = false
                print("🟢 Showing fresh prefetch for \(stationName) (age: \(Int(Date().timeIntervalSince(cached.fetchedAt)))s)")
            }
            
            // Always start the stream and schedule refresh regardless of cache hit
            startStreaming(stopId: stopIdsForQuery)
            startScheduleRefresh(stopId: stopIdsForQuery)
            
            // Start alerts fetch in parallel (non-blocking)
            Task { await self.loadAlerts(stopIds: stopIdsForQuery) }
            
            // If stale, also do a silent background fetch to update the data
            if cached.isStale {
                Task { [weak self] in
                    guard let self else { return }
                    await self.loadArrivalsWithRetry(stopId: stopIdsForQuery, attempt: 1)
                    await MainActor.run { self.isShowingPrefetchedData = false }
                }
            }
            
            isLoading = false
            return
        }
        
        // No cache hit — standard load with spinner
        isLoading = true
        isShowingPrefetchedData = false
        errorMessage = nil
        
        print("🚇 Querying all arrivals for \(stationName): stop IDs = \(stopIdsForQuery)")
        
        // 1. Fetch arrivals first so availableRouteFilters is populated before alerts run.
        //    Alerts use those route IDs to include line-wide disruptions (e.g. a Green Line
        //    suspension affects all stops, not just the specific stop ID queried).
        await loadArrivalsWithRetry(stopId: stopIdsForQuery, attempt: 1)
        
        // 2. Now fetch alerts — availableRouteFilters is guaranteed populated at this point
        await loadAlerts(stopIds: stopIdsForQuery)

        // 3. Start the SSE stream for real-time prediction updates
        startStreaming(stopId: stopIdsForQuery)

        // 4. Start schedule refresh loop
        startScheduleRefresh(stopId: stopIdsForQuery)
        
        // Update filters and status
        updateCurrentFavoriteStatus()
        
        isLoading = false
        
        // After the initial load completes, prefetch the top favorites in the background
        schedulePrefetch()
    }
    
    /// Fetch service alerts for the current stop. Non-fatal — failures are silently ignored
    /// so a broken alerts endpoint never blocks the arrivals list from loading.
    private func loadAlerts(stopIds: String) async {
        // Clear dismissed IDs when the stop changes so fresh alerts are visible
        dismissedAlertIds.removeAll()
        
        do {
            // Use route IDs from the last fetch if available; otherwise pass empty
            // so the API still returns stop-level alerts even without route filtering.
            let routeIds = availableRouteFilters
            let alerts = try await service.fetchAlerts(stopIds: stopIds, routeIds: routeIds)
            activeAlerts = alerts
            if !alerts.isEmpty {
                print("🚨 \(alerts.count) active alert(s) at \(stopIds)")
            }
        } catch {
            // Alert failures are non-fatal — don’t surface an error to the user
            print("⚠️ Alert fetch failed (non-fatal): \(error.localizedDescription)")
            activeAlerts = []
        }
    }
    
    /// Dismiss an alert for the rest of this session.
    func dismissAlert(id: String) {
        dismissedAlertIds.insert(id)
    }
    
        // MARK: - Prefetch
    
    /// Schedule a low-priority background prefetch of the top 3 favorites
    /// (excluding the currently selected stop, which is already loaded).
    ///
    /// Only runs once per stop — subsequent auto-refresh calls to `loadArrivals()`
    /// are ignored here so we don’t re-prefetch the same favorites every 30 seconds.
    private func schedulePrefetch() {
        let currentStopName = selectedStop?.attributes.name
        
        // Guard: already prefetched for this stop in this session — skip
        if let alreadyPrefetched = prefetchedStopName, alreadyPrefetched == currentStopName {
            return
        }
        
        // Mark this stop as prefetched before launching the task
        prefetchedStopName = currentStopName
        prefetchTask?.cancel()
        
        // Pick up to 3 favorites that aren't the current stop
        let stopsToFetch = favorites
            .filter { $0.stopName != currentStopName }
            .prefix(3)
            .compactMap { favorite -> (stopName: String, stopIds: String)? in
                let siblingIds = allRawStops
                    .filter { $0.attributes.name == favorite.stopName }
                    .map { $0.id }
                guard !siblingIds.isEmpty else { return nil }
                return (favorite.stopName, siblingIds.joined(separator: ","))
            }
        
        guard !stopsToFetch.isEmpty else { return }
        
        prefetchTask = Task(priority: .background) { [weak self] in
            guard let self else { return }
            
            // Small delay so the main load fully settles before prefetch starts
            try? await Task.sleep(nanoseconds: 2_000_000_000) // 2 seconds
            guard !Task.isCancelled else { return }
            
            for (stopName, stopIds) in stopsToFetch {
                guard !Task.isCancelled else { break }
                await self.prefetchStop(name: stopName, stopIds: stopIds)
                // Brief pause between prefetches to avoid request bursts
                try? await Task.sleep(nanoseconds: 500_000_000) // 0.5 seconds
            }
        }
    }
    
    /// Returns true if the prefetch cache has a fresh (non-stale) entry for the given stop name.
    /// Used by FavoritesView to show a "Ready" indicator.
    func hasPrefetchedData(for stopName: String) -> Bool {
        guard let entry = prefetchCache[stopName] else { return false }
        return !entry.isStale
    }
    
    /// Fetch arrivals for a single stop and store the result in the prefetch cache.
    /// Failures are silently discarded — a miss just means a normal load when the user switches.
    private func prefetchStop(name: String, stopIds: String) async {
        do {
            let fetched = try await service.fetchArrivals(stopId: stopIds)
            let entry = PrefetchEntry(arrivals: fetched, fetchedAt: Date())
            prefetchCache[name] = entry
            print("⚡️ Prefetched \(fetched.count) arrivals for \(name)")
        } catch {
            // Non-fatal — just skip this stop
            print("⚡️ Prefetch skipped for \(name): \(error.localizedDescription)")
        }
    }
    
    // MARK: - Streaming Setup
    
    /// Subscribe to the SSE streaming service for live predictions.
    /// The stream handles real-time prediction updates. Schedules are fetched separately.
    private func startStreaming(stopId: String) {
        // Cancel previous subscriptions
        streamingCancellables.removeAll()
        
        let streaming = MBTAStreamingService.shared
        
        // Subscribe to incoming predictions
        streaming.predictionsPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] predictions in
                guard let self else { return }
                self.latestStreamPredictions = predictions
                self.mergeAndPublishArrivals()
                self.lastUpdated = Date()
                self.errorMessage = nil
                self.saveDataForWidget()
            }
            .store(in: &streamingCancellables)
        
        // Subscribe to stream state changes
        streaming.statePublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                guard let self else { return }
                switch state {
                case .connected:
                    self.isStreaming = true
                    self.isPollingFallback = false
                    // Cancel polling loop — stream is handling updates
                    self.stopPollingFallback()
                    print("📡 Streaming live — polling loop stopped")
                    
                case .failed(let reason):
                    self.isStreaming = false
                    self.isPollingFallback = true
                    // Fall back to polling while stream tries to reconnect
                    if self.autoRefreshTask == nil {
                        self.startPollingFallback(stopId: stopId)
                    }
                    print("📡 Stream failed (\(reason)) — falling back to polling")
                    
                case .disconnected:
                    self.isStreaming = false
                    
                case .connecting:
                    self.isStreaming = false
                }
            }
            .store(in: &streamingCancellables)
        
        // Open the stream — pass all route IDs serving this stop so the
        // streaming service can pre-fetch direction names for each route.
        // This is what prevents "Outbound"/"Inbound" fallback labels.
        let routeIdsForStream = Array(Set(arrivals.map { $0.routeId }))
        streaming.startStreaming(stopId: stopId, routeIds: routeIdsForStream)
    }
    
    /// Start the schedule refresh loop.
    /// Schedules don't support SSE — they rarely change intraday but are useful for planning.
    /// Uses the smart cadence: 60s active, 90s idle, 120s dormant.
    private func startScheduleRefresh(stopId: String) {
        scheduleRefreshTask?.cancel()
        scheduleRefreshTask = CadencedLoop.start(
            interval: { [weak self] in self?.cadence.tier.scheduleInterval ?? 60 },
            step: { [weak self] in
                guard let self else { return false }
                do {
                    let schedules = try await self.service.fetchSchedules(stopId: stopId)
                    self.latestSchedules = schedules
                    self.mergeAndPublishArrivals()
                } catch {
                    // Schedule refresh failure is non-fatal — live predictions still work
                    print("⚠️ Schedule refresh failed: \(error.localizedDescription)")
                }
                return true
            }
        )
    }
    
    /// Merge the latest SSE predictions with the latest schedule data.
    /// Live predictions take priority; schedules fill gaps for trips with no real-time data.
    private func mergeAndPublishArrivals() {
        let now = Date()
        arrivals = ArrivalMerger.merge(
            live: latestStreamPredictions,
            schedules: latestSchedules,
            staleCutoff: now.addingTimeInterval(-60),
            scheduleFloor: now
        )
        updateAvailableRouteFilters()
        updateAvailableDirections()
        deriveSelectedRoute()
    }
    
    // MARK: - Polling Fallback
    
    /// Polling loop used when streaming is unavailable (no API key, network issue, etc.).
    /// Uses the smart refresh cadence — interval is re-evaluated each iteration so
    /// it adapts immediately when the user interacts or goes dormant.
    private func startPollingFallback(stopId: String) {
        stopPollingFallback()
        autoRefreshTask = CadencedLoop.start(
            interval: { [weak self] in self?.cadence.tier.pollingInterval ?? 30 },
            step: { [weak self] in
                guard let self else { return false }
                // If stream recovered, stop the polling loop
                if MBTAStreamingService.shared.statePublisher.value == .connected {
                    self.stopPollingFallback()
                    return false
                }
                let tier = self.cadence.tier
                print("🔁 Polling fallback (\(tier) tier, interval: \(Int(tier.pollingInterval))s)")
                await self.loadArrivalsWithRetry(stopId: stopId, attempt: 1)
                return true
            }
        )
    }
    
    private func stopPollingFallback() {
        autoRefreshTask?.cancel()
        autoRefreshTask = nil
    }
    
    private func loadArrivalsWithRetry(stopId: String, attempt: Int) async {
        do {
            let fetched = try await service.fetchArrivals(stopId: stopId)
            arrivals = fetched
            latestStreamPredictions = fetched.filter { $0.isRealTime }
            latestSchedules = fetched.filter { !$0.isRealTime }
            lastUpdated = Date()
            errorMessage = nil
            saveDataForWidget()
            
        } catch let error as MBTAError {
            if (error == .noInternetConnection || error == .timeout) && attempt < maxRetries {
                isRetrying = true
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                await loadArrivalsWithRetry(stopId: stopId, attempt: attempt + 1)
                isRetrying = false
            } else {
                errorMessage = error.userMessage
            }
        } catch {
            errorMessage = "An unexpected error occurred. Please try again."
        }
    }
    
    // MARK: - Filters
    
    /// Extract unique route IDs from arrivals for the route filter pills
    private func updateAvailableRouteFilters() {
        var seen = Set<String>()
        var routeIds: [String] = []
        
        for arrival in arrivals {
            if !seen.contains(arrival.routeId) {
                seen.insert(arrival.routeId)
                routeIds.append(arrival.routeId)
            }
        }
        
        availableRouteFilters = routeIds
        
        // Reset route filter if the selected route is no longer available
        if case .route(let id) = selectedRouteFilter, !seen.contains(id) {
            selectedRouteFilter = .all
        }
    }
    
    /// Extract unique destinations for direction filter
    private func updateAvailableDirections() {
        var seen = Set<String>()
        var uniqueDestinations: [String] = []
        
        // Apply route filter first, so direction pills show destinations for the selected line
        let arrivalsForDirections: [TrainArrival]
        if case .route(let routeId) = selectedRouteFilter {
            arrivalsForDirections = arrivals.filter { $0.routeId == routeId }
        } else {
            arrivalsForDirections = arrivals
        }
        
        for arrival in arrivalsForDirections {
            if !seen.contains(arrival.destination) {
                seen.insert(arrival.destination)
                uniqueDestinations.append(arrival.destination)
            }
        }
        
        availableDirections = uniqueDestinations.map {
            DirectionInfo(id: $0, name: $0)
        }
        
        // Reset direction filter when stop changes
        let newStopName = selectedStop?.attributes.name
        if newStopName != currentStopName {
            selectedDirectionFilter = .all
            currentStopName = newStopName
        } else if case .destination(let name) = selectedDirectionFilter, !seen.contains(name) {
            selectedDirectionFilter = .all
        }
    }
    
    /// Auto-select a route for backward compatibility (widget, favorites)
    private func deriveSelectedRoute() {
        if let firstRouteId = availableRouteFilters.first,
           let route = routes.first(where: { $0.id == firstRouteId }) {
            selectedRoute = route
        }
    }
    
    // MARK: - Favorites Management
    
    func loadFavorites() {
        favoritesStore.reload()
        favorites = favoritesStore.favorites
        updateCurrentFavoriteStatus()
    }

    func addCurrentToFavorites(nickname: String? = nil) {
        guard let route = selectedRoute, let stop = selectedStop else { return }
        favoritesStore.add(
            routeId: route.id,
            routeName: route.attributes.longName,
            stop: stop,
            nickname: nickname
        )
        favorites = favoritesStore.favorites
        updateCurrentFavoriteStatus()
    }

    func removeCurrentFromFavorites() {
        guard let stop = selectedStop else { return }
        favoritesStore.remove(stopName: stop.attributes.name)
        favorites = favoritesStore.favorites
        updateCurrentFavoriteStatus()
    }

    func loadFavorite(_ favorite: Favorite) async {
        // Find the stop in our all-stops list
        if let stop = allRawStops.first(where: { $0.id == favorite.stopId }) ??
                      allRawStops.first(where: { $0.attributes.name == favorite.stopName }) {
            selectStop(stop)
        }
    }

    private func updateCurrentFavoriteStatus() {
        guard let stop = selectedStop else {
            currentIsFavorited = false
            return
        }
        currentIsFavorited = favoritesStore.isFavorited(stopName: stop.attributes.name)
    }
    
    // MARK: - Refresh Management
    
    /// Expose schedule fetch publicly so MBTAService can be called from streaming service context.
    func fetchSchedules(stopId: String) async throws -> [TrainArrival] {
        try await service.fetchSchedules(stopId: stopId)
    }
    
    /// Force-push the current in-memory arrivals to the widget's shared storage.
    ///
    /// Called by the widget refresh button deep link. Unlike `manualRefresh()`, this
    /// bypasses the 30-second rate limit — the stream already has fresh data, we just
    /// need to write it to the App Group so the widget can read it.
    /// Only falls back to a full network fetch if no arrivals are loaded yet.
    func forceWidgetUpdate() async {
        if !arrivals.isEmpty {
            // Stream data is current — just push it to shared storage immediately
            saveDataForWidget()
            print("🟦 Widget updated from stream data (no network call)")
        } else {
            // No data loaded yet — do a real fetch
            await loadArrivals()
        }
    }
    
    func manualRefresh() async {
        // Any explicit pull-to-refresh counts as a user interaction
        recordInteraction()
        
        // Rate limit manual refreshes (stream already keeps data current)
        if let lastUpdated {
            guard Date().timeIntervalSince(lastUpdated) >= minimumRefreshInterval else { return }
        }
        
        // Re-trigger loadArrivals which does a fresh fetch + restarts stream for the current stop
        await loadArrivals()
    }
    
    func handleAppBackground() {
        // Stop the stream to conserve battery and network
        MBTAStreamingService.shared.stopStreaming()
        stopPollingFallback()
        scheduleRefreshTask?.cancel()
        scheduleRefreshTask = nil
        prefetchTask?.cancel()
        prefetchTask = nil
        isStreaming = false
    }
    
    func handleAppForeground() async {
        // Returning to the foreground is an implicit interaction — reset to active cadence
        recordInteraction()
        
        // Resume the stream (uses last stop — no reload needed)
        MBTAStreamingService.shared.resumeStreaming()
        
        // Also do a fresh fetch to fill the gap while we were backgrounded
        if let lastUpdated {
            let gapSeconds = Date().timeIntervalSince(lastUpdated)
            if gapSeconds > minimumRefreshInterval {
                await loadArrivals()
            }
        }
    }
    
    func cleanup() {
        MBTAStreamingService.shared.stopStreaming()
        stopPollingFallback()
        scheduleRefreshTask?.cancel()
        scheduleRefreshTask = nil
        prefetchTask?.cancel()
        prefetchTask = nil
        streamingCancellables.removeAll()
    }
    
    // MARK: - Location-Based Features
    
    func loadNearestStop() async {
        isLoading = true
        errorMessage = nil
        
        do {
            let location = try await LocationManager.shared.getCurrentLocation()
            
            // Ensure we have all stops loaded
            if allRawStops.isEmpty {
                allRawStops = try await service.fetchAllStops()
                buildSearchIndex()
            }
            
            guard let nearest = try await service.findNearestStop(to: location) else {
                errorMessage = "No nearby stations found. Please check your location."
                isLoading = false
                return
            }
            
            let distanceInMiles = nearest.distance * 0.000621371
            print("📍 Found nearest stop: \(nearest.stop.attributes.name) (\(String(format: "%.2f", distanceInMiles)) mi)")
            
            selectStop(nearest.stop)
            
        } catch let error as LocationError {
            errorMessage = error.userMessage
        } catch let error as MBTAError {
            errorMessage = error.userMessage
        } catch {
            errorMessage = "Unable to find nearest station. Please try again."
        }
        
        isLoading = false
    }
    
    // MARK: - Live Activity

    /// Everything the Live Activity needs to start, derived from the current
    /// selection. nil when there's no stop selected or nothing to show.
    struct LiveActivityParameters {
        let routeId: String
        let routeName: String
        let stopId: String
        let stopName: String
        let filteredDestination: String?
    }

    func liveActivityParameters() -> LiveActivityParameters? {
        guard let stop = selectedStop, !filteredArrivals.isEmpty else { return nil }

        let routeId: String
        let routeName: String
        if case .route(let id) = selectedRouteFilter {
            routeId = id
            routeName = MBTAColors.displayName(for: id)
        } else {
            // Fall back to the first arrival's route as a reasonable default.
            routeId = filteredArrivals.first?.routeId ?? "unknown"
            routeName = routeId
        }

        let filteredDestination: String?
        if case .destination(let name) = selectedDirectionFilter {
            filteredDestination = name
        } else {
            filteredDestination = nil
        }

        return LiveActivityParameters(
            routeId: routeId,
            routeName: routeName,
            stopId: stop.id,
            stopName: stop.attributes.name,
            filteredDestination: filteredDestination
        )
    }

    // MARK: - Widget Data Sharing

    private func saveDataForWidget() {
        guard let route = selectedRoute,
              let stop = selectedStop else { return }
        WidgetSnapshotWriter.write(
            route: route,
            stop: stop,
            arrivals: arrivals,
            filteredArrivals: filteredArrivals
        )
    }
}
