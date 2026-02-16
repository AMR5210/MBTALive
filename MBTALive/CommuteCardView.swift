//
//  CommuteCardView.swift
//  MBTALive
//
//  Created by Akshay M R on 02/08/26.
//

import SwiftUI

/// A contextual card shown on the home screen when the user has an upcoming commute today.
struct CommuteCardView: View {
    let plan: CommuteEngine.CommutePlan
    
    private let accentColor = MBTAColors.color(for: "green")
    
    private let timeFormatter = DateFormatter.mbtaClock
    
    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text(plan.commute.name.uppercased())
                    .font(.caption2)
                    .fontWeight(.semibold)
                    .foregroundStyle(.white.opacity(0.7))
                    .tracking(0.5)
                
                Text("Leave at \(plan.leaveByFormatted)")
                    .font(.title3)
                    .fontWeight(.bold)
                    .foregroundStyle(.white)
                
                // Show nearby train times if available
                if !plan.nearbyTrains.isEmpty {
                    HStack(spacing: 4) {
                        Image(systemName: "tram.fill")
                            .font(.caption2)
                        
                        let times = plan.nearbyTrains.prefix(3).map { timeFormatter.string(from: $0.arrivalTime) }
                        Text(times.joined(separator: " · "))
                            .font(.caption)
                            .fontWeight(.medium)
                    }
                    .foregroundStyle(.white.opacity(0.85))
                } else {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.right")
                            .font(.system(size: 8))
                        Text(plan.commute.directionName)
                            .font(.caption)
                    }
                    .foregroundStyle(.white.opacity(0.8))
                }
            }
            
            Spacer()
            
            VStack(spacing: 2) {
                if plan.minutesUntilLeave <= 0 {
                    Text("NOW")
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                } else if plan.minutesUntilLeave >= 60 {
                    // Hour + minute notation for long waits, e.g. 184 -> "3h" / "4m".
                    Text("\(plan.minutesUntilLeave / 60)h")
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)

                    Text("\(plan.minutesUntilLeave % 60)m")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.7))
                } else {
                    Text("\(plan.minutesUntilLeave)")
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)

                    Text("min")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
            .frame(width: 56)
            .padding(.vertical, 8)
            .padding(.horizontal, 4)
            .background(.white.opacity(0.15))
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }
        .padding(16)
        .background(accentColor)
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }
}
