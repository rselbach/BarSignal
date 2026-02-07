import CoreLocation
import SwiftUI
import os

class LocationManager: NSObject, CLLocationManagerDelegate, ObservableObject {
    private let manager = CLLocationManager()
    private let logger = Logger(subsystem: "com.rselbach.barsignal", category: "LocationManager")

    var isLocationAuthorized: Bool {
        switch manager.authorizationStatus {
        case .authorized, .authorizedAlways:
            return true
        default:
            return false
        }
    }

    override init() {
        super.init()
        manager.delegate = self
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        logger.info("Location authorization changed: \(String(describing: manager.authorizationStatus.rawValue))")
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
