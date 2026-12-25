import Combine
import CoreLocation
import Foundation

final class CourseLocationProvider: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var latitude: Double?
    @Published var longitude: Double?
    @Published var statusMessage: String?

    private let manager = CLLocationManager()

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    func start() {
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            manager.requestLocation()
        case .denied, .restricted:
            statusMessage = "Location is off. Search for a course by name."
        @unknown default:
            statusMessage = "Location is unavailable. Search for a course by name."
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            switch status {
            case .authorizedWhenInUse, .authorizedAlways:
                self.statusMessage = nil
                self.manager.requestLocation()
            case .denied, .restricted:
                self.statusMessage = "Location is off. Search for a course by name."
            case .notDetermined:
                break
            @unknown default:
                self.statusMessage = "Location is unavailable. Search for a course by name."
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        Task { @MainActor in
            self.latitude = location.coordinate.latitude
            self.longitude = location.coordinate.longitude
            self.statusMessage = nil
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            if self.latitude == nil {
                self.statusMessage = "Couldn't get your location. Search for a course by name."
            }
        }
    }
}
