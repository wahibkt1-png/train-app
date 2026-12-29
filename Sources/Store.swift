import CoreLocation
import SwiftUI
import UserNotifications

struct SavedTrip: Codable, Hashable, Identifiable {
    let from: Spot?   // nil means my location
    let to: Spot
    var id: String { (from?.id ?? "here") + ">" + to.id }
}

/// Saved places and trips. They stay on this iPhone.
@MainActor
final class Store: ObservableObject {
    static let labels = [("Home", "house"), ("Work", "briefcase"), ("Uni", "graduationcap")]
    @Published var places: [String: Spot] { didSet { save(places, "places") } }
    @Published var trips: [SavedTrip] { didSet { save(trips, "trips") } }
    @Published var recent: [Spot] { didSet { save(recent, "recent") } }

    init() {
        places = Self.load("places") ?? [:]
        trips = Self.load("trips") ?? []
        recent = Self.load("recent") ?? []
    }
    func used(_ spot: Spot) { recent = Array(([spot] + recent.filter { $0.id != spot.id }).prefix(8)) }
    func toggle(_ trip: SavedTrip) {
        if trips.contains(trip) { trips.removeAll { $0 == trip } } else { trips.append(trip) }
    }
    private func save<T: Encodable>(_ value: T, _ key: String) { UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: key) }
    private static func load<T: Decodable>(_ key: String) -> T? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
}

@MainActor
final class Finder: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var here: CLLocation?
    @Published var denied = false
    private let manager = CLLocationManager()

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        manager.distanceFilter = 40
    }
    func start() {
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .denied, .restricted: denied = true
        default:
            denied = false
            manager.startUpdatingLocation()
        }
    }
    func stop() { manager.stopUpdatingLocation() }
    func wait() async -> CLLocation? {
        start()
        for _ in 0..<40 {
            if let here { return here }
            if denied { return nil }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return here
    }
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in if self.manager.authorizationStatus != .notDetermined { self.start() } }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last, last.horizontalAccuracy >= 0 else { return }
        Task { @MainActor in self.here = last }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}

enum Reminder {
    /// Tells you when to leave. Works offline, but a delay only moves it while the app is open.
    static func set(for trip: Itinerary, to name: String) async -> Bool {
        let center = UNUserNotificationCenter.current()
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return false }
        let time = max(5, trip.startTime.addingTimeInterval(-300).timeIntervalSinceNow)
        let content = UNMutableNotificationContent()
        content.title = "Leave at " + Look.clock.string(from: trip.startTime)
        if let first = trip.rides.first {
            content.body = "\(first.line) at \(Look.clock.string(from: first.startTime)) from \(first.from.name), to \(name)"
        }
        content.sound = .default
        let request = UNNotificationRequest(identifier: trip.key, content: content, trigger: UNTimeIntervalNotificationTrigger(timeInterval: time, repeats: false))
        return (try? await center.add(request)) != nil
    }
    static func clear(_ trip: Itinerary) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [trip.key])
    }
}
