//
//  ContentView.swift
//  MBTALive
//
//  Created by Akshay M R on 11/10/25.
//
import SwiftUI
import Combine
import CoreLocation

// MARK: - Helper Extensions

extension Date {
    func timeAgo() -> String {
        let seconds = Date().timeIntervalSince(self)
        
        if seconds < 60 {
            return "just now"
        } else if seconds < 120 {
            return "1 min ago"
        } else if seconds < 3600 {
            return "\(Int(seconds / 60)) mins ago"
        } else {
            return "over 1 hour ago"
        }
    }
}

struct ContentView: View {
    @StateObject private var viewModel = TrainViewModel()
    @ObservedObject private var liveActivityManager = LiveActivityManager.shared
    @State private var currentTime = Date()
    @State private var showingFavorites = false
    @State private var showingStationBrowser = false
    @State private var showingAddCommute = false
    @State private var commutePlan: CommuteEngine.CommutePlan?
    @Environment(\.scenePhase) private var scenePhase
    
    private let accentColor = MBTAColors.color(for: "green")
    
    // Timer to update countdown every minute
    let timer = Timer.publish(every: 60, on: .main, in: .common).autoconnect()
    
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    headerSection

                    // Quick-action capsule pellets — sit right below the greeting
                    QuickActionsBar(
                        onNearMe: { locateNearestStation() },
                        onBrowse: { showingStationBrowser = true },
                        onSetCommute: { showingAddCommute = true }
                    )
                    .padding(.bottom, 16)

                    stationSection

                    // Service alert banners — sit directly under the station card
                    alertsBannerSection

                    // Line + direction filters, grouped together
                    routeFilterSection
                    directionFilterSection

                    // Smart Commute Card
                    if let plan = commutePlan, !plan.hasPassed {
                        CommuteCardView(plan: plan)
                            .padding(.horizontal)
                            .padding(.bottom, 12)
                    }

                    liveActivitySection
                    arrivalsSection
                }
            }
            .background(Color(.systemGroupedBackground))
            .refreshable {
                await viewModel.manualRefresh()  // recordInteraction() called inside
            }
            .simultaneousGesture(
                // Any scroll resets the cadence to active
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in viewModel.recordInteraction() }
            )
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 16) {
                        Button(action: { showingFavorites = true }) {
                            Image(systemName: "star")
                                .font(.subheadline)
                        }
                        
                        Button(action: {
                            if viewModel.currentIsFavorited {
                                viewModel.removeCurrentFromFavorites()
                            } else {
                                viewModel.addCurrentToFavorites()
                            }
                        }) {
                            Image(systemName: viewModel.currentIsFavorited ? "heart.fill" : "heart")
                                .font(.subheadline)
                                .foregroundStyle(viewModel.currentIsFavorited ? .red : .primary)
                        }
                        .disabled(viewModel.selectedStop == nil)
                    }
                }
            }
            .sheet(isPresented: $showingFavorites) {
                FavoritesView(viewModel: viewModel)
            }
            .sheet(isPresented: $showingStationBrowser) {
                StationBrowserSheet(stations: viewModel.allStationNames) { station in
                    viewModel.selectStation(station)
                }
            }
            .sheet(isPresented: $showingAddCommute) {
                AddCommuteView(onSave: { updateCommutePlan() })
            }
            .task {
                await viewModel.loadInitialData()
                updateCommutePlan()
            }
            .onReceive(timer) { _ in
                currentTime = Date()
                updateCommutePlan()
            }
            .onChange(of: scenePhase) { oldPhase, newPhase in
                switch newPhase {
                case .background:
                    viewModel.handleAppBackground()
                case .active:
                    // Skip if this is the initial launch — .task already handles loading.
                    // Only refresh when genuinely returning from background.
                    guard oldPhase == .background else { break }
                    Task {
                        await viewModel.handleAppForeground()
                    }
                case .inactive:
                    break
                @unknown default:
                    break
                }
            }
            .onDisappear {
                viewModel.cleanup()
            }
            .onReceive(NotificationCenter.default.publisher(for: .widgetRefreshRequest)) { _ in
                // Widget refresh button: bypass rate limit, push current stream data immediately
                Task { await viewModel.forceWidgetUpdate() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .widgetNearMeRequest)) { _ in
                Task {
                    if LocationManager.shared.authorizationStatus == .notDetermined {
                        LocationManager.shared.requestPermission()
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                    }
                    await viewModel.loadNearestStop()
                }
            }
            .onChange(of: viewModel.arrivals.count) { _, _ in
                updateCommutePlan()
                updateNotificationsIfNeeded()
            }
        }
    }
    
    // MARK: - Header Section
    
    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                Text(greeting)
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 8)

                Image(systemName: greetingIcon)
                    .font(.system(size: 30))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(greetingIconColor)
            }

            // Status line — shows streaming vs polling vs prefetch vs last update time
            if let lastUpdated = viewModel.lastUpdated {
                HStack(spacing: 6) {
                    if viewModel.isStreaming {
                        Circle()
                            .fill(Color.green)
                            .frame(width: 6, height: 6)
                        Text("Live")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if viewModel.isShowingPrefetchedData {
                        // Served from prefetch cache, background refresh in-flight
                        Circle()
                            .fill(Color.blue)
                            .frame(width: 6, height: 6)
                        Text("Updating…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if viewModel.isPollingFallback {
                        Circle()
                            .fill(Color.orange)
                            .frame(width: 6, height: 6)
                        Text("Updated \(lastUpdated.timeAgo())")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Circle()
                            .fill(Color.secondary)
                            .frame(width: 6, height: 6)
                        Text("Updated \(lastUpdated.timeAgo())")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
        .padding(.top, 8)
        .padding(.bottom, 16)
    }

    // MARK: - Station Section
    
    private var stationSection: some View {
        VStack(spacing: 12) {
            // Station selector — collapsed when a stop is selected, expanded for search
            VStack(spacing: 0) {
                if viewModel.isSearchActive || viewModel.selectedStop == nil {
                    // Expanded search field
                    HStack(spacing: 12) {
                        Image(systemName: "magnifyingglass")
                            .font(.body)
                            .foregroundStyle(.secondary)

                        TextField("Search for a station", text: $viewModel.searchText)
                            .font(.body)
                            .autocorrectionDisabled()
                            .onTapGesture {
                                viewModel.isSearchActive = true
                            }
                            .onChange(of: viewModel.searchText) { _, _ in
                                if viewModel.isInitialLoadComplete {
                                    viewModel.isSearchActive = true
                                }
                            }

                        if !viewModel.searchText.isEmpty || viewModel.selectedStop != nil {
                            Button(action: {
                                // Collapse back to station display
                                viewModel.searchText = viewModel.selectedStop?.attributes.name ?? ""
                                viewModel.isSearchActive = false
                            }) {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(16)
                    .background(Color(.systemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .shadow(color: .black.opacity(0.05), radius: 8, y: 3)
                } else if let stop = viewModel.selectedStop {
                    // Collapsed: station name + route badges + search icon
                    let routeFilters = viewModel.availableRouteFilters
                    let hasMultipleRoutes = routeFilters.count > 2

                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "tram.fill")
                            .font(.title3)
                            .foregroundStyle(accentColor)
                            .padding(.top, hasMultipleRoutes ? 3 : 1)

                        VStack(alignment: .leading, spacing: 7) {
                            Text(stop.attributes.name)
                                .font(.title3)
                                .fontWeight(.bold)
                                .lineLimit(1)

                            // Badges wrap to a second line when there are 3+ routes
                            if !routeFilters.isEmpty {
                                FlowLayout(spacing: 5) {
                                    ForEach(routeFilters, id: \.self) { routeId in
                                        Text(routeId.uppercased())
                                            .routeBadge(routeId, size: .medium)
                                    }
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        // Search icon to expand
                        Button(action: {
                            viewModel.searchText = ""
                            viewModel.isSearchActive = true
                        }) {
                            Image(systemName: "magnifyingglass")
                                .font(.body)
                                .foregroundStyle(.secondary)
                                .padding(8)
                                .background(Color(.systemGray5))
                                .clipShape(Circle())
                        }
                    }
                    .padding(16)
                    .background(Color(.systemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .shadow(color: .black.opacity(0.05), radius: 8, y: 3)
                }

                // Search results dropdown
                if viewModel.isSearchActive && !viewModel.searchResults.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(viewModel.searchResults.prefix(6)) { station in
                            Button(action: {
                                viewModel.selectStation(station)
                            }) {
                                HStack(spacing: 10) {
                                    Image(systemName: "mappin.circle.fill")
                                        .font(.subheadline)
                                        .foregroundStyle(accentColor)
                                    
                                    Text(station.name)
                                        .font(.body)
                                        .foregroundStyle(.primary)
                                    
                                    Spacer()
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                            }
                            .buttonStyle(.plain)
                            
                            if station.id != viewModel.searchResults.prefix(6).last?.id {
                                Divider().padding(.leading, 38)
                            }
                        }
                    }
                    .background(Color(.systemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .shadow(color: .black.opacity(0.08), radius: 8, y: 4)
                }
            }
            .padding(.horizontal)
            
        }
        .padding(.bottom, 8)
    }

    // MARK: - Route Filter

    /// Per-line filter pills (shown only at multi-line stops). Sits next to the
    /// direction filter so both filter rows stay together, letting the alert
    /// banner sit directly under the station card instead of between the two
    /// filter rows.
    private var routeFilterSection: some View {
        Group {
            if viewModel.availableRouteFilters.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        // "All Lines" pill
                        Button(action: {
                            viewModel.selectedRouteFilter = .all
                            viewModel.selectedDirectionFilter = .all
                        }) {
                            Text("All Lines")
                                .font(.callout)
                                .fontWeight(viewModel.selectedRouteFilter == .all ? .semibold : .regular)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 10)
                                .background(viewModel.selectedRouteFilter == .all ? accentColor : Color(.systemBackground))
                                .foregroundStyle(viewModel.selectedRouteFilter == .all ? .white : .primary)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)

                        // Per-route pills with colored badges
                        ForEach(viewModel.availableRouteFilters, id: \.self) { routeId in
                            Button(action: {
                                viewModel.selectedRouteFilter = .route(id: routeId)
                                viewModel.selectedDirectionFilter = .all
                            }) {
                                Text(MBTAColors.displayName(for: routeId))
                                    .font(.callout)
                                    .fontWeight({
                                        if case .route(let id) = viewModel.selectedRouteFilter {
                                            return id == routeId ? .semibold : .regular
                                        }
                                        return .regular
                                    }())
                                    .padding(.horizontal, 18)
                                    .padding(.vertical, 10)
                                    .background({
                                        if case .route(let id) = viewModel.selectedRouteFilter, id == routeId {
                                            return MBTAColors.color(for: routeId)
                                        }
                                        return Color(.systemBackground)
                                    }())
                                    .foregroundStyle({
                                        if case .route(let id) = viewModel.selectedRouteFilter, id == routeId {
                                            return Color.white
                                        }
                                        return Color.primary
                                    }())
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal)
                }
                .padding(.bottom, 8)
            }
        }
    }
    
    // MARK: - Alerts Banner
    
    private var alertsBannerSection: some View {
        Group {
            if !viewModel.visibleAlerts.isEmpty {
                VStack(spacing: 8) {
                    ForEach(viewModel.visibleAlerts) { alert in
                        AlertBannerView(alert: alert) {
                            withAnimation(.easeOut(duration: 0.2)) {
                                viewModel.dismissAlert(id: alert.id)
                            }
                        }
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 8)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: viewModel.visibleAlerts.map { $0.id })
    }
    
    // MARK: - Direction Filter
    
    private var directionFilterSection: some View {
        Group {
            if viewModel.availableDirections.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        DirectionPill(
                            title: "All Directions",
                            isSelected: viewModel.selectedDirectionFilter == .all,
                            action: {
                                viewModel.recordInteraction()
                                viewModel.selectedDirectionFilter = .all
                            }
                        )
                        
                        ForEach(viewModel.availableDirections) { direction in
                            DirectionPill(
                                title: direction.name,
                                isSelected: {
                                    if case .destination(let name) = viewModel.selectedDirectionFilter {
                                        return name == direction.name
                                    }
                                    return false
                                }(),
                                action: {
                                    viewModel.recordInteraction()
                                    viewModel.selectedDirectionFilter = .destination(name: direction.name)
                                }
                            )
                        }
                    }
                    .padding(.horizontal)
                }
                .padding(.bottom, 8)
            }
        }
        .onChange(of: viewModel.selectedRouteFilter) { _, _ in
            // Recalculate direction options when route filter changes
            viewModel.selectedDirectionFilter = .all
        }
    }
    
    // MARK: - Live Activity Button

    private var liveActivitySection: some View {
        Group {
            if viewModel.selectedStop != nil && !viewModel.filteredArrivals.isEmpty {
                Button(action: {
                    Task {
                        if liveActivityManager.isActive {
                            await liveActivityManager.stop()
                        } else if let params = viewModel.liveActivityParameters() {
                            await liveActivityManager.start(
                                routeId: params.routeId,
                                routeName: params.routeName,
                                stopId: params.stopId,
                                stopName: params.stopName,
                                filteredDestination: params.filteredDestination
                            )
                        }
                    }
                }) {
                    HStack(spacing: 8) {
                        Image(systemName: liveActivityManager.isActive ? "stop.circle.fill" : "antenna.radiowaves.left.and.right")
                            .font(.body)
                        Text(liveActivityManager.isActive ? "Stop Live Activity" : "Start Live Activity")
                            .font(.callout)
                            .fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .background(liveActivityManager.isActive ? Color.red.opacity(0.1) : accentColor.opacity(0.1))
                    .foregroundStyle(liveActivityManager.isActive ? .red : accentColor)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .padding(.horizontal)
                .padding(.bottom, 8)
            }
        }
    }
    
    // MARK: - Arrivals Content
    
    private var arrivalsSection: some View {
        Group {
            if viewModel.isLoading {
                VStack(spacing: 16) {
                    ProgressView()
                        .scaleEffect(1.1)
                    Text(viewModel.isRetrying ? "Retrying..." : "Loading arrivals...")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 60)
            } else if let error = viewModel.errorMessage {
                VStack(spacing: 16) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 40))
                        .foregroundStyle(.orange)
                    
                    Text("Unable to Load")
                        .font(.headline)
                    
                    Text(error)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 40)
                    
                    Button("Try Again") {
                        Task { await viewModel.loadArrivals() }
                    }
                    .buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 40)
            } else if viewModel.selectedStop == nil {
                VStack(spacing: 12) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 40))
                        .foregroundStyle(.secondary)
                    
                    Text("Find Your Station")
                        .font(.headline)
                    
                    Text("Search for a station or tap Near me to get started")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 40)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 40)
            } else if viewModel.filteredArrivals.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "tram")
                        .font(.system(size: 40))
                        .foregroundStyle(.secondary)
                    
                    Text("No Upcoming Trains")
                        .font(.headline)
                    
                    Text(viewModel.selectedDirectionFilter == .all
                         ? "No scheduled arrivals at this time"
                         : "No trains in this direction right now")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 40)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 40)
            } else {
                GroupedArrivalsView(arrivals: viewModel.filteredArrivals)
            }
        }
    }
    
    // MARK: - Greeting
    
    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        let name = CommuteManager.shared.getUserName()
        let timeGreeting: String
        
        switch hour {
        case 5..<12:  timeGreeting = "Good morning"
        case 12..<17: timeGreeting = "Good afternoon"
        default:       timeGreeting = "Good evening"
        }
        
        if name.isEmpty {
            return timeGreeting
        } else {
            return "\(timeGreeting), \(name)"
        }
    }
    
    private var greetingIcon: String {
        let hour = Calendar.current.component(.hour, from: Date())
        switch hour {
        case 4..<7:   return "sunrise.fill"       // Early morning
        case 7..<12:  return "sun.max.fill"        // Morning
        case 12..<17: return "sun.min.fill"        // Afternoon
        case 17..<20: return "sunset.fill"         // Evening
        default:      return "moon.stars.fill"     // Night (8 PM – 3:59 AM)
        }
    }
    
    private var greetingIconColor: Color {
        let hour = Calendar.current.component(.hour, from: Date())
        switch hour {
        case 4..<7:   return .orange               // Sunrise orange
        case 7..<12:  return .yellow                // Bright morning
        case 12..<17: return .orange                // Warm afternoon
        case 17..<20: return .orange                // Sunset
        default:      return .indigo                // Night
        }
    }
    
    // MARK: - Quick Actions

    /// Locate the nearest station and load it into the Arrivals view.
    /// Backs the "Near me" quick-action pellet.
    private func locateNearestStation() {
        viewModel.recordInteraction()
        Task {
            if LocationManager.shared.authorizationStatus == .notDetermined {
                LocationManager.shared.requestPermission()
            }
            await viewModel.loadNearestStop()
        }
    }

    // MARK: - Commute Plan

    /// Recalculate the smart commute card. Updates the card every minute but
    /// does NOT reschedule notifications. Business logic lives in CommutePlanService.
    private func updateCommutePlan() {
        commutePlan = CommutePlanService.recompute(arrivals: viewModel.arrivals)
    }

    /// Called ONLY when arrivals data actually changes.
    /// Updates today's notification with live train times if available.
    private func updateNotificationsIfNeeded() {
        CommutePlanService.updateNotificationsIfNeeded(for: commutePlan)
    }
}

// MARK: - Alert Banner View

struct AlertBannerView: View {
    let alert: ServiceAlert
    let onDismiss: () -> Void
    
    @State private var isExpanded = false
    
    private var bannerColor: Color {
        switch alert.severity {
        case .severe:   return .red
        case .moderate: return .orange
        case .minor:    return Color(red: 0.8, green: 0.7, blue: 0.0) // dark yellow, readable
        }
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Always-visible header row
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: alert.severity.iconName)
                    .font(.subheadline)
                    .foregroundStyle(bannerColor)
                    .padding(.top, 1)
                
                Text(alert.header)
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .foregroundStyle(.primary)
                    .lineLimit(isExpanded ? nil : 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                
                HStack(spacing: 8) {
                    // Expand/collapse chevron — only shown when description exists
                    if alert.description != nil {
                        Button(action: {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                isExpanded.toggle()
                            }
                        }) {
                            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    
                    // Dismiss button
                    Button(action: onDismiss) {
                        Image(systemName: "xmark")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(12)
            
            // Expanded description
            if isExpanded, let description = alert.description {
                Divider()
                    .padding(.horizontal, 12)
                
                Text(description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(12)
                    .padding(.top, 0)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(bannerColor.opacity(0.1))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(bannerColor.opacity(0.3), lineWidth: 1)
                )
        )
    }
}

// MARK: - Direction Pill

struct DirectionPill: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void
    
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.callout)
                .fontWeight(isSelected ? .semibold : .regular)
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(isSelected ? MBTAColors.color(for: "green") : Color(.systemBackground))
                .foregroundStyle(isSelected ? .white : .primary)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
