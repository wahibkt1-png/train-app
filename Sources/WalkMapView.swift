import MapKit
import SwiftUI

/// Finds shops, addresses and stops you can walk to.
enum Places {
    @MainActor
    static func search(_ text: String, near: CLLocation?) async throws -> [Spot] {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = text
        if let near {
            request.region = MKCoordinateRegion(center: near.coordinate, latitudinalMeters: 15_000, longitudinalMeters: 15_000)
        }
        var found: [Spot] = []
        if let answer = try? await MKLocalSearch(request: request).start() {
            found = answer.mapItems.prefix(12).map(spot)
        }
        do {
            found += try await Transit.search(text, near: near, stopsOnly: true).prefix(6)
        } catch {
            if found.isEmpty { throw error }
        }
        var seen = Set<String>()
        return found.filter { seen.insert($0.id).inserted }
    }

    private static func spot(_ item: MKMapItem) -> Spot {
        let mark = item.placemark
        let street = self.street(mark)
        let name = item.name ?? street ?? "Place"
        let detail = [street == name ? nil : street, mark.locality].compactMap { $0 }.joined(separator: ", ")
        return Spot(name: name, detail: detail, lat: mark.coordinate.latitude, lon: mark.coordinate.longitude)
    }

    static func street(_ mark: CLPlacemark) -> String? {
        guard let road = mark.thoroughfare else { return nil }
        return [road, mark.subThoroughfare].compactMap { $0 }.joined(separator: " ")
    }
}

/// The Walk tab: search for a place, tap anywhere on the map or tap a stop, then walk there.
struct WalkMapView: View {
    @EnvironmentObject private var finder: Finder
    @EnvironmentObject private var store: Store
    @State private var stops: [Spot] = []
    @State private var chosen: Spot?
    @State private var route: MKRoute?
    @State private var noRoute = false
    @State private var fitRoute = false
    @State private var picking = false
    @State private var problem: String?
    @State private var camera: MapCameraPosition = .userLocation(fallback: .automatic)

    var body: some View {
        NavigationStack {
            MapReader { proxy in
                Map(position: $camera) {
                    UserAnnotation()
                    if let route {
                        MapPolyline(route.polyline)
                            .stroke(Look.blue, style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round, dash: [0.1, 12]))
                    }
                    ForEach(stops.prefix(60)) { spot in
                        Annotation(spot.name, coordinate: spot.coordinate) { stopButton(spot) }
                    }
                    if let chosen, !stops.contains(where: { $0.id == chosen.id }) {
                        Annotation(chosen.name, coordinate: chosen.coordinate, anchor: .bottom) {
                            Image(systemName: "mappin.circle.fill").font(.system(size: 40))
                                .symbolRenderingMode(.palette).foregroundStyle(.white, Look.blue)
                                .shadow(color: .black.opacity(0.25), radius: 3, y: 2)
                        }
                    }
                }
                .mapStyle(.standard(pointsOfInterest: .excluding([.publicTransport])))
                .mapControls { MapUserLocationButton() }
                .onTapGesture { point in tapped(point, proxy) }
            }
            .safeAreaInset(edge: .top) { searchBar }
            .safeAreaInset(edge: .bottom) { card }
            .toolbar(.hidden, for: .navigationBar)
            .task { await loadStops() }
            .task(id: chosen?.id) { await preview() }
        }
        .sheet(isPresented: $picking) {
            PlacePicker(title: "Walk to", allowHere: true, anyPlace: true) { spot in
                guard let spot else { return }
                store.used(spot)
                fitRoute = true
                chosen = spot
            }
        }
    }

    private func stopButton(_ spot: Spot) -> some View {
        Button { choose(spot) } label: {
            Image(systemName: Vehicle.icon(spot.modes)).font(.app(15, .bold)).foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(chosen?.id == spot.id ? Look.blue : Look.ink, in: RoundedRectangle(cornerRadius: 10))
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel(spot.name)
    }

    private var searchBar: some View {
        Button { picking = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass").foregroundStyle(Look.link)
                Text("Where do you want to walk?").foregroundStyle(Look.quiet)
                Spacer(minLength: 0)
            }
            .font(.app(18, .semibold))
            .padding(.horizontal, 18).frame(minHeight: 54)
            .background(Look.card, in: RoundedRectangle(cornerRadius: 18))
            .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
        }
        .padding(.horizontal, 12).padding(.top, 6)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let chosen {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(chosen.name).font(.app(22, .bold)).lineLimit(2)
                        Text(walkText).font(.app(17)).foregroundStyle(Look.quiet)
                    }
                    Spacer(minLength: 8)
                    Button { self.chosen = nil } label: {
                        Image(systemName: "xmark").font(.app(15, .bold)).foregroundStyle(Look.quiet)
                            .frame(width: 44, height: 44).background(Look.soft, in: Circle())
                    }
                    .accessibilityLabel("Clear")
                }
                HStack(spacing: 10) {
                    NavigationLink {
                        if chosen.stopId != nil { BoardView(stop: chosen) } else { ResultsView(query: TripQuery(to: chosen)) }
                    } label: { WideButton(title: chosen.stopId != nil ? "Departures" : "By train", fill: Look.soft, colour: Look.text) }
                    NavigationLink { WalkView(goal: chosen, rides: []) } label: { WideButton(title: "Walk", icon: "figure.walk") }
                }
            } else {
                Text(problem ?? "Search, or tap anywhere on the map").font(.app(17, .semibold))
            }
        }
        .foregroundStyle(Look.text).frame(maxWidth: .infinity, alignment: .leading).padding(18)
        .background(Look.card, in: RoundedRectangle(cornerRadius: 24)).padding(12)
    }

    private var walkText: String {
        if let route { return Look.length(Int(route.expectedTravelTime)) + " on foot, " + Look.metres(route.distance) }
        return noRoute ? "No walking route found" : "Finding the way"
    }

    private func choose(_ spot: Spot) {
        fitRoute = false
        chosen = spot
    }

    private func tapped(_ point: CGPoint, _ proxy: MapProxy) {
        // A tap on or right beside a stop means that stop.
        let near = stops.prefix(60).compactMap { spot -> (spot: Spot, away: CGFloat)? in
            guard let at = proxy.convert(spot.coordinate, to: .local) else { return nil }
            return (spot, hypot(at.x - point.x, at.y - point.y))
        }.min { $0.away < $1.away }
        if let near, near.away < 24 { choose(near.spot); return }
        guard let place = proxy.convert(point, from: .local) else { return }
        let pin = Spot(name: "Pinned place", lat: place.latitude, lon: place.longitude)
        choose(pin)
        Task {
            guard let mark = try? await CLGeocoder().reverseGeocodeLocation(pin.location).first,
                  let name = Places.street(mark) ?? mark.name, chosen?.id == pin.id else { return }
            chosen?.name = name
            chosen?.detail = mark.locality ?? ""
        }
    }

    /// Draws the way and shows how long it takes before you start.
    private func preview() async {
        route = nil
        noRoute = false
        guard let goal = chosen else { return }
        let here = await finder.wait()
        if Task.isCancelled { return }
        if let here {
            let request = MKDirections.Request()
            request.source = MKMapItem(placemark: MKPlacemark(coordinate: here.coordinate))
            request.destination = MKMapItem(placemark: MKPlacemark(coordinate: goal.coordinate))
            request.transportType = .walking
            let found = try? await MKDirections(request: request).calculate().routes.first
            if Task.isCancelled { return }
            route = found
        }
        noRoute = route == nil
        guard fitRoute else { return }
        withAnimation {
            if let box = route?.polyline.boundingMapRect {
                let edge = max(box.width, box.height, 2000) * 0.25
                camera = .rect(box.insetBy(dx: -edge, dy: -edge))
            } else {
                camera = .region(MKCoordinateRegion(center: goal.coordinate, latitudinalMeters: 800, longitudinalMeters: 800))
            }
        }
    }

    private func loadStops() async {
        guard stops.isEmpty else { return }
        guard let here = await finder.wait() else {
            problem = finder.denied ? "Allow location in iPhone Settings to walk somewhere." : "Couldn't find where you are."
            return
        }
        problem = nil
        // Without stops the map still works for every other place.
        stops = (try? await Transit.stops(around: here)) ?? []
    }
}
