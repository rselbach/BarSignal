import CoreLocation
import SwiftUI

class LocationManager: NSObject, CLLocationManagerDelegate, ObservableObject {
    private let manager = CLLocationManager()

    override init() {
        super.init()
        manager.delegate = self
        requestPermission()
    }

    private func requestPermission() {
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
            manager.startUpdatingLocation()
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            manager.stopUpdatingLocation()
        default:
            break
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // Keep location updates disabled when CoreLocation can't provide data.
        if manager.authorizationStatus != .notDetermined {
            manager.stopUpdatingLocation()
        }
    }
}

@main
struct BarSignalApp: App {
    @StateObject private var networkMonitor = NetworkMonitor()
    @StateObject private var updaterController = UpdaterController()
    @StateObject private var locationManager = LocationManager()

    var body: some Scene {
        MenuBarExtra {
            NetworkMenuView(monitor: networkMonitor, updaterController: updaterController)
        } label: {
            Image(systemName: "chart.bar.fill")
        }
        .menuBarExtraStyle(.window)

        Window("Settings", id: "settings") {
            SettingsView(updaterController: updaterController)
        }
        .windowResizability(.contentSize)
    }
}
