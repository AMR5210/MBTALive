//
//  LocationManager.swift
//  MBTALive
//
//  Created by Akshay M R on 11/25/25.
//

import Foundation
import CoreLocation
import Combine

/// Manages location services for finding nearest MBTA stops
@MainActor
class LocationManager: NSObject, ObservableObject {
    
    // MARK: - Published Properties
    @Published var authorizationStatus: CLAuthorizationStatus = .notDetermined
    @Published var currentLocation: CLLocation?
    @Published var errorMessage: String?
    
    // MARK: - Private Properties
    private let locationManager = CLLocationManager()
    private var locationContinuation: CheckedContinuation<CLLocation, Error>?
    
    // MARK: - Singleton
    static let shared = LocationManager()
    
    // MARK: - Initialization
    private override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        authorizationStatus = locationManager.authorizationStatus
    }
    
    // MARK: - Public Methods
    
    /// Request location permission
    func requestPermission() {
        locationManager.requestWhenInUseAuthorization()
    }
    
    /// Get current location (one-time request)
    func getCurrentLocation() async throws -> CLLocation {
        // Check authorization
        guard authorizationStatus == .authorizedWhenInUse || authorizationStatus == .authorizedAlways else {
            throw LocationError.unauthorized
        }
        
        // If we have a recent location (within 5 minutes), return it
        if let location = currentLocation,
           location.timestamp.timeIntervalSinceNow > -300 {
            return location
        }
        
        // Request new location
        return try await withCheckedThrowingContinuation { continuation in
            self.locationContinuation = continuation
            locationManager.requestLocation()
        }
    }
    
    /// Calculate distance between two coordinates in meters
    static func distance(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D) -> Double {
        let fromLocation = CLLocation(latitude: from.latitude, longitude: from.longitude)
        let toLocation = CLLocation(latitude: to.latitude, longitude: to.longitude)
        return fromLocation.distance(from: toLocation)
    }
}

// MARK: - CLLocationManagerDelegate

extension LocationManager: CLLocationManagerDelegate {
    
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            authorizationStatus = manager.authorizationStatus
        }
    }
    
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in
            guard let location = locations.last else { return }
            currentLocation = location
            locationContinuation?.resume(returning: location)
            locationContinuation = nil
        }
    }
    
    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            if let clError = error as? CLError {
                switch clError.code {
                case .denied:
                    errorMessage = "Location access denied. Please enable in Settings."
                    locationContinuation?.resume(throwing: LocationError.denied)
                case .network:
                    errorMessage = "Network error. Please check your connection."
                    locationContinuation?.resume(throwing: LocationError.networkError)
                default:
                    errorMessage = "Unable to get location. Please try again."
                    locationContinuation?.resume(throwing: LocationError.unknown(error))
                }
            } else {
                errorMessage = "Unable to get location. Please try again."
                locationContinuation?.resume(throwing: LocationError.unknown(error))
            }
            locationContinuation = nil
        }
    }
}

// MARK: - Location Error

enum LocationError: Error {
    case unauthorized
    case denied
    case networkError
    case unknown(Error)
    
    var userMessage: String {
        switch self {
        case .unauthorized:
            return "Location permission not granted. Please enable in Settings."
        case .denied:
            return "Location access denied. Please enable in Settings."
        case .networkError:
            return "Network error while getting location. Please check your connection."
        case .unknown:
            return "Unable to get your location. Please try again."
        }
    }
}
