//
//  StationSearchIndex.swift
//  MBTALive
//
//  Pure station-search logic: build a searchable index from the raw stops list
//  (dedupe child platform stops down to one entry per station name), and
//  substring-match a query against it. The ViewModel keeps only the @Published
//  search state; the algorithm lives here.
//

import Foundation

enum StationSearchIndex {

    /// Group child stops by station name into one result each, sorted A–Z.
    static func build(from stops: [StopInfo]) -> [TrainViewModel.StationSearchResult] {
        var stationMap: [String: [StopInfo]] = [:]
        for stop in stops {
            stationMap[stop.attributes.name, default: []].append(stop)
        }
        return stationMap
            .compactMap { name, grouped -> TrainViewModel.StationSearchResult? in
                guard let first = grouped.first else { return nil }
                // routeIds is populated later from arrivals data, so [] here.
                return TrainViewModel.StationSearchResult(id: first.id, name: name, routeIds: [], stop: first)
            }
            .sorted { $0.name < $1.name }
    }

    /// Case-insensitive substring match on station name. Blank query -> no results.
    static func filter(
        _ results: [TrainViewModel.StationSearchResult],
        query rawQuery: String
    ) -> [TrainViewModel.StationSearchResult] {
        let query = rawQuery.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return [] }
        return results.filter { $0.name.lowercased().contains(query) }
    }
}
