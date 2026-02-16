//
//  MainTabView.swift
//  MBTALive
//
//  Created by Akshay M R on 02/08/26.
//

import SwiftUI

struct MainTabView: View {
    @State private var selectedTab = 0
    
    var body: some View {
        TabView(selection: $selectedTab) {
            ContentView()
                .tabItem {
                    Image(systemName: "tram.fill")
                    Text("Arrivals")
                }
                .tag(0)
            
            CommuteListView()
                .tabItem {
                    Image(systemName: "clock.arrow.2.circlepath")
                    Text("Commutes")
                }
                .tag(1)

            InsightsView()
                .tabItem {
                    Image(systemName: "chart.bar.xaxis")
                    Text("Insights")
                }
                .tag(2)

            SettingsView()
                .tabItem {
                    Image(systemName: "gearshape")
                    Text("Settings")
                }
                .tag(3)
        }
        .tint(MBTAColors.color(for: "green"))
    }
}

#Preview {
    MainTabView()
}
