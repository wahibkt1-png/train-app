import CoreLocation
import MapKit
import SwiftUI

/// Finds the walking route to a station and follows you along it.
@MainActor
final class WalkGuide: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var route: MKRoute?
    @Published var target: CLLocationCoordinate2D?
    @Published var instruction = "Finding the way"
    @Published var metresToTurn: CLLocationDistance = 0
    @Published var metresLeft: CLLocationDistance = 0
    @Published var problem: String?
    @Published var arrived = false

    private let manager = CLLocationManager()
    private var station: Station?
    private var points: [MKMapPoint] = []
    private var distances: [CLLocationDistance] = []           // metres from the start, per point
    private var turns: [(at: CLLocationDistance, text: String)] = []
    private var loading = false
    private var lastRouted = Date.distantPast

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = 4
        manager.activityType = .fitness
    }

    /// Seconds left, using the pace Apple assumed for the whole route.
    var secondsLeft: TimeInterval {
        guard let route, route.distance > 0 else { return 0 }
        return route.expectedTravelTime * (metresLeft / route.distance)
    }

    func start(to station: Station) {
        self.station = station
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .denied, .restricted: problem = "Allow location for this app in iPhone Settings to get walking directions."
        default: manager.startUpdatingLocation()
        }
    }

    func stop() { manager.stopUpdatingLocation() }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            if let station = self.station { self.start(to: station) }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let here = locations.last, here.horizontalAccuracy >= 0, here.horizontalAccuracy < 100 else { return }
        Task { @MainActor in await self.moved(to: here) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if (error as? CLError)?.code == .locationUnknown { return }
        Task { @MainActor in if self.route == nil { self.problem = "Couldn't find where you are." } }
    }

    private func moved(to here: CLLocation) async {
        if route == nil {
            await findRoute(from: here)
        } else if follow(here) > 50, here.horizontalAccuracy < 30, Date().timeIntervalSince(lastRouted) > 20 {
            await findRoute(from: here) // walked off the route
        }
    }

    private func findRoute(from here: CLLocation) async {
        guard !loading, let station, Date().timeIntervalSince(lastRouted) > 5 else { return }
        loading = true
        lastRouted = Date()
        defer { loading = false }
        do {
            if target == nil { target = try await locate(station) }
            guard let target else { return }
            let request = MKDirections.Request()
            request.source = MKMapItem(placemark: MKPlacemark(coordinate: here.coordinate))
            request.destination = MKMapItem(placemark: MKPlacemark(coordinate: target))
            request.transportType = .walking
            guard let found = try await MKDirections(request: request).calculate().routes.first else { return }
            use(found)
            _ = follow(here)
            problem = nil
        } catch {
            if route == nil { problem = "Couldn't find a walking route. Trying again when you move." }
        }
    }

    private func locate(_ station: Station) async throws -> CLLocationCoordinate2D? {
        let search = MKLocalSearch.Request()
        search.naturalLanguageQuery = "Bahnhof " + station.name
        search.region = MKCoordinateRegion(center: .init(latitude: 51.2, longitude: 10.4), latitudinalMeters: 900_000, longitudinalMeters: 700_000)
        search.resultTypes = .pointOfInterest
        search.pointOfInterestFilter = MKPointOfInterestFilter(including: [.publicTransport])
        let items = try await MKLocalSearch(request: search).start().mapItems
        let word = station.name.lowercased()
        let best = items.first { ($0.name ?? "").lowercased().contains(word) } ?? items.first
        return best?.placemark.coordinate
    }

    private func use(_ new: MKRoute) {
        route = new
        let line = new.polyline
        points = Array(UnsafeBufferPointer(start: line.points(), count: line.pointCount))
        distances = [0]
        for i in points.indices.dropFirst() {
            distances.append(distances[i - 1] + points[i - 1].distance(to: points[i]))
        }
        // A step's instruction is what you do where that step begins.
        var walked: CLLocationDistance = 0
        turns = []
        for step in new.steps {
            if walked > 0, !step.instructions.isEmpty { turns.append((walked, step.instructions)) }
            walked += step.distance
        }
    }

    /// Updates the numbers and returns how far you are from the route.
    private func follow(_ here: CLLocation) -> CLLocationDistance {
        guard points.count > 1, let total = distances.last else { return 0 }
        let me = MKMapPoint(here.coordinate)
        var nearest = CLLocationDistance.greatestFiniteMagnitude
        var walked: CLLocationDistance = 0
        for i in 0..<(points.count - 1) {
            let a = points[i], b = points[i + 1]
            let dx = b.x - a.x, dy = b.y - a.y
            let length = dx * dx + dy * dy
            let t = length == 0 ? 0 : min(1, max(0, ((me.x - a.x) * dx + (me.y - a.y) * dy) / length))
            let away = me.distance(to: MKMapPoint(x: a.x + t * dx, y: a.y + t * dy))
            if away < nearest {
                nearest = away
                walked = distances[i] + t * (distances[i + 1] - distances[i])
            }
        }
        metresLeft = max(0, total - walked)
        arrived = metresLeft < 25
        if arrived {
            instruction = "You're at the station"
            metresToTurn = 0
        } else if let next = turns.first(where: { $0.at > walked + 8 }) {
            instruction = next.text
            metresToTurn = next.at - walked
        } else {
            instruction = "Straight on to the station"
            metresToTurn = metresLeft
        }
        return nearest
    }
}
