//
//  CommuteListView.swift
//  MBTALive
//
//  Created by Akshay M R on 02/08/26.
//

import SwiftUI

struct CommuteListView: View {
    @State private var commutes: [Commute] = []
    @State private var showingAddCommute = false
    
    var body: some View {
        NavigationStack {
            Group {
                if commutes.isEmpty {
                    emptyState
                } else {
                    commuteList
                }
            }
            .navigationTitle("Commutes")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: { showingAddCommute = true }) {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(isPresented: $showingAddCommute) {
                AddCommuteView(onSave: {
                    loadCommutes()
                })
            }
            .onAppear {
                loadCommutes()
            }
            .onReceive(NotificationCenter.default.publisher(for: .commutesSyncedFromServer)) { _ in
                loadCommutes()
            }
        }
    }
    
    // MARK: - Empty State
    
    private var emptyState: some View {
        VStack(spacing: 20) {
            Image(systemName: "clock.arrow.2.circlepath")
                .font(.system(size: 56))
                .foregroundStyle(.secondary)
            
            Text("No Commutes Yet")
                .font(.title2)
                .fontWeight(.semibold)
            
            Text("Set up your daily schedule and get smart notifications for when to leave.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
            
            Button(action: { showingAddCommute = true }) {
                HStack(spacing: 8) {
                    Image(systemName: "plus")
                    Text("Add Commute")
                }
                .fontWeight(.semibold)
            }
            .buttonStyle(.borderedProminent)
            .tint(MBTAColors.color(for: "green"))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    
    // MARK: - Commute List
    
    private var commuteList: some View {
        List {
            ForEach(commutes) { commute in
                NavigationLink(destination: CommuteDetailView(commute: commute)) {
                    CommuteCard(commute: commute)
                }
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    .listRowSeparator(.hidden)
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) {
                            deleteCommute(commute)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                    .swipeActions(edge: .leading) {
                        Button {
                            toggleCommute(commute)
                        } label: {
                            Label(
                                commute.isEnabled ? "Disable" : "Enable",
                                systemImage: commute.isEnabled ? "pause.circle" : "play.circle"
                            )
                        }
                        .tint(commute.isEnabled ? .orange : MBTAColors.color(for: "green"))
                    }
            }
        }
        .listStyle(.plain)
    }
    
    // MARK: - Actions
    
    private func loadCommutes() {
        commutes = CommuteManager.shared.getCommutes()
    }
    
    private func deleteCommute(_ commute: Commute) {
        CommuteManager.shared.removeCommute(id: commute.id)
        loadCommutes()
        // Reschedule all notifications (removes deleted commute's notifications)
        Task { await NotificationManager.shared.scheduleAllCommuteNotifications() }
    }
    
    private func toggleCommute(_ commute: Commute) {
        CommuteManager.shared.toggleCommute(id: commute.id)
        loadCommutes()
        // Reschedule all notifications (adds or removes based on enabled state)
        Task { await NotificationManager.shared.scheduleAllCommuteNotifications() }
    }
}

// MARK: - Commute Card

struct CommuteCard: View {
    let commute: Commute
    
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Top row: Name + Arrival time
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(commute.name)
                        .font(.headline)
                        .foregroundStyle(commute.isEnabled ? .primary : .secondary)
                    
                    HStack(spacing: 6) {
                        Text(commute.routeId.uppercased())
                            .routeBadge(commute.routeId, size: .small)
                        
                        Text(commute.stopName)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                
                Spacer()
                
                VStack(alignment: .trailing, spacing: 2) {
                    Text(commute.leaveByFormatted)
                        .font(.system(.title3, design: .rounded))
                        .fontWeight(.bold)
                        .foregroundStyle(commute.isEnabled ? MBTAColors.color(for: "green") : .secondary)
                    
                    Text("leave by")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            
            // Divider
            Divider()
            
            // Bottom row: Details
            HStack(spacing: 12) {
                Label(commute.activeDaysFormatted, systemImage: "calendar")
                
                Label(commute.directionName, systemImage: "arrow.right")
                    .lineLimit(1)
                
                Label("\(commute.totalTravelMinutes)m travel", systemImage: "clock")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .opacity(commute.isEnabled ? 1.0 : 0.6)
    }
}

#Preview {
    CommuteListView()
}
