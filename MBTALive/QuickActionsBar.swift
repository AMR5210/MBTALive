//
//  QuickActionsBar.swift
//  MBTALive
//
//  The three "Ask MBTALive" question templates, presented as capsule
//  pellets that sit just under the greeting on the Arrivals screen and
//  wire straight into the main experience:
//
//    • "Near me"  — locate the nearest station and load it
//    • "Stations" — pick any station from a searchable list
//    • "Commute"  — open the commute reminder flow
//
//  Tinted with the MBTA line colours (green / orange / blue) so the strip
//  feels lively while staying entirely within the app's existing palette.
//

import SwiftUI

// MARK: - Quick Actions Bar

struct QuickActionsBar: View {
    let onNearMe: () -> Void
    let onBrowse: () -> Void
    let onSetCommute: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            QuickActionPellet(
                title: "Near me",
                icon: "location.fill",
                tint: MBTAColors.color(for: "green"),
                action: onNearMe
            )

            QuickActionPellet(
                title: "Stations",
                icon: "tram.fill",
                tint: MBTAColors.color(for: "orange"),
                action: onBrowse
            )

            QuickActionPellet(
                title: "Commute",
                icon: "clock.arrow.2.circlepath",
                tint: MBTAColors.color(for: "blue"),
                action: onSetCommute
            )
        }
        .padding(.horizontal)
    }
}

// MARK: - Pellet

private struct QuickActionPellet: View {
    let title: String
    let icon: String
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(tint)

                Text(title)
                    .font(.callout)
                    .fontWeight(.semibold)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(
                Capsule()
                    .fill(tint.opacity(0.12))
                    .overlay(
                        Capsule().strokeBorder(tint.opacity(0.22), lineWidth: 1)
                    )
            )
        }
        .buttonStyle(PelletButtonStyle())
    }
}

/// Subtle press-scale feedback.
private struct PelletButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

// MARK: - Station Browser Sheet

/// A searchable list of every station, backed by the arrivals view model's
/// pre-built (deduplicated, name-sorted) search index. Selecting a station
/// loads it straight into the Arrivals screen.
struct StationBrowserSheet: View {
    let stations: [TrainViewModel.StationSearchResult]
    let onSelect: (TrainViewModel.StationSearchResult) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""

    private let accentColor = MBTAColors.color(for: "green")

    private var filtered: [TrainViewModel.StationSearchResult] {
        let query = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return stations }
        return stations.filter { $0.name.lowercased().contains(query) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if stations.isEmpty {
                    ProgressView("Loading stations…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(filtered) { station in
                        Button {
                            onSelect(station)
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "mappin.circle.fill")
                                    .font(.title3)
                                    .foregroundStyle(accentColor)
                                Text(station.name)
                                    .foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                    .listStyle(.plain)
                    .searchable(text: $searchText, prompt: "Search stations")
                }
            }
            .navigationTitle("Browse Stations")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}
