//
//  AddCommuteView.swift
//  MBTALive
//
//  Created by Akshay M R on 02/08/26.
//

import SwiftUI

struct AddCommuteView: View {
    @Environment(\.dismiss) private var dismiss
    
    var onSave: () -> Void
    
    // MARK: - Form State
    @State private var currentStep = 1
    private let totalSteps = 4
    
    // Step 1: Name & Schedule
    @State private var commuteName = ""
    @State private var arrivalTime = Calendar.current.date(
        from: DateComponents(hour: 9, minute: 0)
    ) ?? Date()
    @State private var activeDays: Set<Weekday> = Set(Weekday.weekdays)
    
    // Step 2: Station & Direction
    @State private var stationSearchText = ""
    @State private var allStops: [StopInfo] = []
    @State private var selectedStop: StopInfo?
    @State private var selectedDirection: DirectionOption?
    @State private var availableDirections: [DirectionOption] = []
    @State private var isLoadingStations = false
    @State private var isLoadingDirections = false
    
    // Step 3: Travel Time & Notifications
    @State private var totalTravelMinutes = 60
    @State private var notifyMinutesBefore = 10
    
    @StateObject private var viewModel = AddCommuteViewModel()
    
    /// Filtered and deduplicated station search results
    private var filteredStations: [StopInfo] {
        let query = stationSearchText.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return [] }
        
        // Deduplicate by name (multiple stop IDs can share the same station name)
        var seenNames = Set<String>()
        return allStops.filter { stop in
            let name = stop.attributes.name.lowercased()
            guard name.contains(query) else { return false }
            guard !seenNames.contains(stop.attributes.name) else { return false }
            seenNames.insert(stop.attributes.name)
            return true
        }
    }
    
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                progressBar
                
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        switch currentStep {
                        case 1: stepNameAndSchedule
                        case 2: stepStation
                        case 3: stepTravelTime
                        case 4: stepSummary
                        default: EmptyView()
                        }
                    }
                    .padding(20)
                }
                
                bottomButton
            }
            .navigationTitle("New Commute")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .task {
                await loadAllStations()
            }
        }
    }
    
    // MARK: - Progress Bar
    
    private var progressBar: some View {
        HStack(spacing: 4) {
            ForEach(1...totalSteps, id: \.self) { step in
                RoundedRectangle(cornerRadius: 2)
                    .fill(step <= currentStep ? MBTAColors.color(for: "green") : Color(.systemGray5))
                    .frame(height: 3)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }
    
    // MARK: - Step 1: Name & Schedule
    
    private var stepNameAndSchedule: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Name & Schedule")
                    .font(.title2)
                    .fontWeight(.bold)
                Text("What is this commute for?")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            
            VStack(alignment: .leading, spacing: 6) {
                Text("Commute Name")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(.secondary)
                
                TextField("e.g., Morning Class, Work", text: $commuteName)
                    .textFieldStyle(.roundedBorder)
                    .font(.body)
            }
            
            VStack(alignment: .leading, spacing: 6) {
                Text("I need to arrive by")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(.secondary)
                
                DatePicker("", selection: $arrivalTime, displayedComponents: .hourAndMinute)
                    .datePickerStyle(.wheel)
                    .labelsHidden()
                    .frame(maxWidth: .infinity)
                    .frame(height: 120)
            }
            
            VStack(alignment: .leading, spacing: 10) {
                Text("Repeat on")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(.secondary)
                
                HStack(spacing: 8) {
                    ForEach(Weekday.allCases, id: \.self) { day in
                        DayToggle(
                            day: day,
                            isSelected: activeDays.contains(day),
                            action: {
                                if activeDays.contains(day) {
                                    activeDays.remove(day)
                                } else {
                                    activeDays.insert(day)
                                }
                            }
                        )
                    }
                }
            }
        }
    }
    
    // MARK: - Step 2: Station & Direction
    
    private var stepStation: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Your Station")
                    .font(.title2)
                    .fontWeight(.bold)
                Text("Where do you board?")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            
            // Station search
            VStack(alignment: .leading, spacing: 6) {
                if isLoadingStations {
                    ProgressRow(text: "Loading stations...")
                } else if let stop = selectedStop {
                    // Selected station card
                    HStack(spacing: 10) {
                        Image(systemName: "tram.fill")
                            .font(.subheadline)
                            .foregroundStyle(MBTAColors.color(for: "green"))
                        
                        Text(stop.attributes.name)
                            .font(.headline)
                        
                        Spacer()
                        
                        Button(action: {
                            selectedStop = nil
                            selectedDirection = nil
                            availableDirections = []
                            stationSearchText = ""
                        }) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(12)
                    .background(Color(.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                } else {
                    // Search field
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        
                        TextField("Search for a station", text: $stationSearchText)
                            .font(.body)
                            .autocorrectionDisabled()
                    }
                    .padding(12)
                    .background(Color(.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    
                    // Search results
                    if !filteredStations.isEmpty {
                        VStack(spacing: 0) {
                            ForEach(filteredStations.prefix(6)) { stop in
                                Button(action: {
                                    selectStation(stop)
                                }) {
                                    HStack(spacing: 10) {
                                        Image(systemName: "mappin.circle.fill")
                                            .font(.subheadline)
                                            .foregroundStyle(MBTAColors.color(for: "green"))
                                        
                                        Text(stop.attributes.name)
                                            .font(.body)
                                            .foregroundStyle(.primary)
                                        
                                        Spacer()
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 10)
                                }
                                .buttonStyle(.plain)
                                
                                if stop.id != filteredStations.prefix(6).last?.id {
                                    Divider().padding(.leading, 38)
                                }
                            }
                        }
                        .background(Color(.secondarySystemGroupedBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
            
            // Direction picker
            if selectedStop != nil {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Which direction are you heading?")
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(.secondary)
                    
                    if isLoadingDirections {
                        ProgressRow(text: "Loading directions...")
                    } else if availableDirections.isEmpty {
                        Text("No directions found. Try a different station.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(availableDirections) { direction in
                            DirectionRow(
                                direction: direction,
                                isSelected: selectedDirection?.id == direction.id,
                                action: { selectedDirection = direction }
                            )
                        }
                    }
                }
            }
        }
    }
    
    // MARK: - Step 3: Travel Time & Notifications
    
    private var stepTravelTime: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Travel Time")
                    .font(.title2)
                    .fontWeight(.bold)
                Text("How long does it take to get there, door to door?")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            
            // Total travel time stepper
            VStack(spacing: 8) {
                Text("\(totalTravelMinutes)")
                    .font(.system(size: 56, weight: .bold, design: .rounded))
                    .foregroundStyle(MBTAColors.color(for: "green"))
                
                Text("minutes total")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                
                Stepper("", value: $totalTravelMinutes, in: 5...180, step: 5)
                    .labelsHidden()
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            
            // Tip
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "lightbulb")
                    .font(.subheadline)
                    .foregroundStyle(MBTAColors.color(for: "green"))
                
                Text("Include everything: walking to the station, waiting, riding the train, and walking to your destination.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(12)
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            
            // Calculated leave-by time preview
            if let leaveBy = calculatedLeaveBy {
                HStack {
                    Image(systemName: "clock")
                        .foregroundStyle(MBTAColors.color(for: "green"))
                    
                    Text("You'll need to leave by **\(leaveBy)**")
                        .font(.subheadline)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(MBTAColors.color(for: "green").opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            
            // Notification lead time
            VStack(alignment: .leading, spacing: 10) {
                Text("Notify me before I need to leave")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(.secondary)
                
                HStack(spacing: 8) {
                    ForEach([5, 10, 15, 20], id: \.self) { minutes in
                        Button(action: { notifyMinutesBefore = minutes }) {
                            Text("\(minutes) min")
                                .font(.subheadline)
                                .fontWeight(.medium)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                .background(
                                    notifyMinutesBefore == minutes
                                    ? MBTAColors.color(for: "green")
                                    : Color(.secondarySystemGroupedBackground)
                                )
                                .foregroundStyle(notifyMinutesBefore == minutes ? .white : .primary)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
    
    // MARK: - Step 4: Summary
    
    private var stepSummary: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(spacing: 12) {
                Image(systemName: "checkmark.circle")
                    .font(.system(size: 48))
                    .foregroundStyle(MBTAColors.color(for: "green"))
                
                Text("All Set")
                    .font(.title2)
                    .fontWeight(.bold)
                
                Text("Here's your commute summary")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.bottom, 8)
            
            VStack(spacing: 0) {
                SummaryRow(label: "Commute", value: commuteName.isEmpty ? "Untitled" : commuteName)
                SummaryRow(label: "Arrive by", value: formattedArrivalTime)
                
                if let stop = selectedStop {
                    SummaryRow(label: "Board at", value: stop.attributes.name)
                }
                
                if let direction = selectedDirection {
                    SummaryRow(label: "Heading toward", value: direction.name)
                }
                
                SummaryRow(label: "Total travel", value: "\(totalTravelMinutes) min")
                
                if let leaveBy = calculatedLeaveBy {
                    SummaryRow(label: "Leave by", value: leaveBy, highlight: true)
                }
                
                SummaryRow(label: "Repeats", value: formatActiveDays())
                SummaryRow(label: "Notify", value: "\(notifyMinutesBefore) min before leaving", isLast: true)
            }
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }
    
    // MARK: - Bottom Button
    
    private var bottomButton: some View {
        VStack(spacing: 12) {
            Button(action: handleContinue) {
                Text(currentStep < totalSteps ? "Continue" : "Save Commute")
                    .frame(maxWidth: .infinity)
                    .fontWeight(.semibold)
            }
            .buttonStyle(.borderedProminent)
            .tint(MBTAColors.color(for: "green"))
            .controlSize(.large)
            .disabled(!canContinue)
            
            if currentStep > 1 {
                Button("Back") { withAnimation { currentStep -= 1 } }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .background(Color(.systemBackground))
    }
    
    // MARK: - Validation
    
    private var canContinue: Bool {
        switch currentStep {
        case 1: return !commuteName.trimmingCharacters(in: .whitespaces).isEmpty && !activeDays.isEmpty
        case 2: return selectedStop != nil && selectedDirection != nil
        case 3: return totalTravelMinutes >= 5
        case 4: return true
        default: return false
        }
    }
    
    // MARK: - Actions
    
    private func handleContinue() {
        if currentStep < totalSteps {
            withAnimation { currentStep += 1 }
        } else {
            saveCommute()
        }
    }
    
    private func saveCommute() {
        guard let stop = selectedStop,
              let direction = selectedDirection else { return }

        viewModel.save(
            name: commuteName,
            stop: stop,
            direction: direction,
            arrivalTime: arrivalTime,
            totalTravelMinutes: totalTravelMinutes,
            notifyMinutesBefore: notifyMinutesBefore,
            activeDays: activeDays
        )

        onSave()
        dismiss()
    }

    // MARK: - Data Loading

    private func loadAllStations() async {
        isLoadingStations = true
        allStops = await viewModel.loadAllStations()
        isLoadingStations = false
    }

    /// Select a station and fetch all directions (headsigns) across all routes at that stop
    private func selectStation(_ stop: StopInfo) {
        selectedStop = stop
        selectedDirection = nil
        availableDirections = []
        stationSearchText = ""

        Task {
            isLoadingDirections = true
            availableDirections = await viewModel.loadDirections(
                stopName: stop.attributes.name,
                allStops: allStops
            )
            // Auto-select if only one direction
            if availableDirections.count == 1 {
                selectedDirection = availableDirections.first
            }
            isLoadingDirections = false
        }
    }

    // MARK: - Helpers
    
    private var formattedArrivalTime: String {
        let formatter = DateFormatter.mbtaClock
        return formatter.string(from: arrivalTime)
    }
    
    /// Live preview of leave-by time based on current settings
    private var calculatedLeaveBy: String? {
        let calendar = Calendar.current
        let hour = calendar.component(.hour, from: arrivalTime)
        let minute = calendar.component(.minute, from: arrivalTime)
        let totalMinutes = hour * 60 + minute - totalTravelMinutes
        guard totalMinutes >= 0 else { return nil }
        
        let leaveHour = totalMinutes / 60
        let leaveMinute = totalMinutes % 60
        
        guard let date = calendar.date(from: DateComponents(hour: leaveHour, minute: leaveMinute)) else { return nil }
        let formatter = DateFormatter.mbtaClock
        return formatter.string(from: date)
    }
    
    private func formatActiveDays() -> String {
        let sorted = activeDays.sorted { $0.rawValue < $1.rawValue }
        if activeDays == Set(Weekday.weekdays) { return "Mon–Fri" }
        if activeDays == Set(Weekday.weekends) { return "Sat, Sun" }
        if activeDays == Set(Weekday.allCases) { return "Every day" }
        return sorted.map { $0.shortName }.joined(separator: ", ")
    }
}

// MARK: - Supporting Types & Views

struct DirectionOption: Identifiable, Hashable {
    let directionId: Int
    let name: String
    let routeId: String
    let routeName: String
    var id: String { "\(routeId)-\(directionId)-\(name)" }

    /// Unique direction options for a station derived from its arrivals: one per
    /// destination headsign, alphabetized.
    static func options(from arrivals: [TrainArrival]) -> [DirectionOption] {
        var seen = Set<String>()
        var directions: [DirectionOption] = []
        for arrival in arrivals where seen.insert(arrival.destination).inserted {
            directions.append(DirectionOption(
                directionId: arrival.directionId,
                name: arrival.destination,
                routeId: arrival.routeId,
                routeName: MBTAColors.displayName(for: arrival.routeId)
            ))
        }
        return directions.sorted { $0.name < $1.name }
    }
}

struct DirectionRow: View {
    let direction: DirectionOption
    let isSelected: Bool
    let action: () -> Void
    
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(isSelected ? MBTAColors.color(for: "green") : .secondary)
                
                Text("Toward \(direction.name)")
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .foregroundStyle(.primary)
                
                Spacer()
                
                Image(systemName: "arrow.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(12)
            .background(isSelected ? MBTAColors.color(for: "green").opacity(0.08) : Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(isSelected ? MBTAColors.color(for: "green").opacity(0.3) : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}

struct ProgressRow: View {
    let text: String
    var body: some View {
        HStack {
            ProgressView()
            Text(text).font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(.vertical, 8)
    }
}

struct DayToggle: View {
    let day: Weekday
    let isSelected: Bool
    let action: () -> Void
    
    var body: some View {
        Button(action: action) {
            Text(day.initial)
                .font(.system(.subheadline, design: .rounded))
                .fontWeight(.semibold)
                .frame(width: 38, height: 38)
                .background(isSelected ? MBTAColors.color(for: "green") : Color(.secondarySystemGroupedBackground))
                .foregroundStyle(isSelected ? .white : .secondary)
                .clipShape(Circle())
        }
        .buttonStyle(.plain)
    }
}

struct SummaryRow: View {
    let label: String
    let value: String
    var highlight: Bool = false
    var isLast: Bool = false
    
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(label)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(value)
                    .font(.subheadline)
                    .fontWeight(highlight ? .bold : .medium)
                    .foregroundStyle(highlight ? MBTAColors.color(for: "green") : .primary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            
            if !isLast {
                Divider().padding(.leading, 16)
            }
        }
    }
}

#Preview {
    AddCommuteView(onSave: {})
}
