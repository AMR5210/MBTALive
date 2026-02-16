//
//  CommuteDetailView.swift
//  MBTALive
//
//  Created by Akshay M R on 02/08/26.
//

import SwiftUI

struct CommuteDetailView: View {
    let commute: Commute
    
    @State private var plan: CommuteEngine.CommutePlan?
    @State private var trains: [TrainArrival] = []
    @State private var isLoading = true
    
    private let service = MBTAService()
    private let accentColor = MBTAColors.color(for: "green")
    
    private let timeFormatter = DateFormatter.mbtaClock
    
    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                departureCard
                trainTimesSection
                detailsSection
            }
            .padding(20)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(commute.name)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await loadTrainData()
        }
    }
    
    // MARK: - Departure Card
    
    private var departureCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("TODAY'S PLAN")
                .font(.caption)
                .fontWeight(.semibold)
                .foregroundStyle(.white.opacity(0.7))
                .tracking(0.5)
            
            if let plan {
                Text("Leave by \(plan.leaveByFormatted)")
                    .font(.title)
                    .fontWeight(.bold)
                    .foregroundStyle(.white)
                
                Text("Arrive by \(commute.arrivalTimeFormatted) · \(commute.totalTravelMinutes) min total travel")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.8))
            } else if isLoading {
                HStack(spacing: 8) {
                    ProgressView().tint(.white)
                    Text("Calculating...").foregroundStyle(.white.opacity(0.8))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .background(accentColor)
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }
    
    // MARK: - Train Times
    
    private var trainTimesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Trains \u{2192} \(commute.directionName)")
                .font(.headline)
            
            if let plan, !plan.nearbyTrains.isEmpty {
                Text("2 before your deadline + 1 fallback")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                
                ForEach(Array(plan.nearbyTrains.enumerated()), id: \.element.id) { index, train in
                    let isRecommended = plan.recommendedTrain?.id == train.id
                    let isAfterDeadline = train.arrivalTime > plan.leaveByTime
                    
                    HStack(spacing: 12) {
                        Text(timeFormatter.string(from: train.arrivalTime))
                            .font(.system(.subheadline, design: .monospaced))
                            .fontWeight(.semibold)
                        
                        HStack(spacing: 4) {
                            Circle()
                                .fill(train.isRealTime ? Color.green : Color.orange)
                                .frame(width: 5, height: 5)
                            Text(train.isRealTime ? "Live" : "Scheduled")
                                .font(.caption2)
                                .foregroundStyle(train.isRealTime ? .green : .orange)
                        }
                        
                        Spacer()
                        
                        if isRecommended {
                            Text("BEST")
                                .font(.system(size: 9, weight: .bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(accentColor)
                                .foregroundStyle(.white)
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                        } else if isAfterDeadline {
                            Text("LATE")
                                .font(.system(size: 9, weight: .bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(Color.orange)
                                .foregroundStyle(.white)
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                        }
                    }
                    .padding(12)
                    .background(
                        isRecommended ? accentColor.opacity(0.08) :
                        isAfterDeadline ? Color.orange.opacity(0.05) :
                        Color(.secondarySystemGroupedBackground)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(isRecommended ? accentColor.opacity(0.3) : Color.clear, lineWidth: 1)
                    )
                }
            } else if isLoading {
                HStack {
                    ProgressView()
                    Text("Loading train times...").font(.subheadline).foregroundStyle(.secondary)
                }
                .padding(.vertical, 8)
            } else {
                Text("No trains available")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            }
        }
        .padding(20)
        .background(Color(.systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }
    
    // MARK: - Details
    
    private var detailsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Commute Details")
                .font(.headline)
                .padding(.bottom, 12)
            
            DetailInfoRow(label: "Station", value: commute.stopName)
            DetailInfoRow(label: "Direction", value: commute.directionName)
            DetailInfoRow(label: "Line", value: commute.routeName)
            DetailInfoRow(label: "Arrive by", value: commute.arrivalTimeFormatted)
            DetailInfoRow(label: "Total travel", value: "\(commute.totalTravelMinutes) min")
            DetailInfoRow(label: "Leave by", value: commute.leaveByFormatted, highlight: true)
            DetailInfoRow(label: "Repeats", value: commute.activeDaysFormatted)
            DetailInfoRow(label: "Notification", value: "\(commute.notifyMinutesBefore) min before leaving", isLast: true)
        }
        .padding(20)
        .background(Color(.systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }
    
    // MARK: - Data Loading
    
    private func loadTrainData() async {
        isLoading = true
        
        do {
            trains = try await service.fetchArrivals(stopId: commute.stopId, routeId: commute.routeId)
            plan = CommuteEngine.calculatePlan(for: commute, trains: trains)
        } catch {
            plan = CommuteEngine.calculateEstimatedPlan(for: commute)
            print("Error loading trains for commute: \(error)")
        }
        
        isLoading = false
    }
}

// MARK: - Supporting Views

private struct DetailInfoRow: View {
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
            .padding(.vertical, 10)
            
            if !isLast {
                Divider()
            }
        }
    }
}

#Preview {
    NavigationStack {
        CommuteDetailView(commute: Commute(
            name: "Morning Class",
            routeId: "Green-C",
            routeName: "Green Line C",
            stopId: "place-fbkst",
            stopName: "Fairbanks Street",
            directionId: 1,
            directionName: "Government Center",
            arrivalTime: DateComponents(hour: 12, minute: 0),
            totalTravelMinutes: 60
        ))
    }
}
