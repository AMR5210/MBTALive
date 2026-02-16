//
//  FavoritesView.swift
//  MBTALive
//
//  Created by Akshay M R on 11/16/25.
//

import SwiftUI

struct FavoritesView: View {
    @ObservedObject var viewModel: TrainViewModel
    @Environment(\.dismiss) private var dismiss
    
    var body: some View {
        NavigationStack {
            Group {
                if viewModel.favorites.isEmpty {
                    VStack(spacing: 16) {
                        Image(systemName: "star.slash")
                            .font(.system(size: 60))
                            .foregroundStyle(.secondary)
                        
                        Text("No Favorites Yet")
                            .font(.title2)
                            .fontWeight(.semibold)
                        
                        Text("Add favorites from the main screen by tapping the star button")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 40)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(viewModel.favorites) { favorite in
                            Button(action: {
                                Task {
                                    await viewModel.loadFavorite(favorite)
                                    dismiss()
                                }
                            }) {
                                HStack(spacing: 12) {
                                    // Route Badge
                                    Text(favorite.routeId.uppercased())
                                        .routeBadge(favorite.routeId, size: .medium)
                                    
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(favorite.displayName)
                                            .font(.headline)
                                            .foregroundStyle(.primary)
                                        
                                        Text(favorite.stopName)
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                    }
                                    
                                    Spacer()
                                    
                                    // Show a "Ready" pill when this stop has been prefetched
                                    if viewModel.hasPrefetchedData(for: favorite.stopName) {
                                        Text("Ready")
                                            .font(.caption2)
                                            .fontWeight(.medium)
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 3)
                                            .background(Color.blue)
                                            .clipShape(Capsule())
                                    }
                                    
                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.vertical, 4)
                            }
                        }
                        .onDelete { indexSet in
                            for index in indexSet {
                                let favorite = viewModel.favorites[index]
                                UserSettingsManager.shared.removeFavorite(id: favorite.id)
                                viewModel.loadFavorites()
                            }
                        }
                    }
                }
            }
            .navigationTitle("Favorites")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
    }
}
