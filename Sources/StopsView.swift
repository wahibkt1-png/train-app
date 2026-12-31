import MapKit
import SwiftUI

/// Stops near you, with trains and buses.
struct NearbyView: View {
    @EnvironmentObject private var finder: Finder
    @EnvironmentObject private var store: Store
    @State private var stops: [Spot] = []
    @State private var problem: String?
    @State private var picking = false
    @State private var picked: [Spot] = []

    var body: some View {
        NavigationStack(path: $picked) {
            List {
                Section("Near you") {
                    ForEach(stops.prefix(25)) { spot in
                        NavigationLink(value: spot) {
                            HStack(spacing: 14) {
                                Image(systemName: Vehicle.icon(spot.modes)).foregroundStyle(Look.link).frame(width: 30)
                                Text(spot.name).font(.app(17, .semibold))
                                Spacer()
                                if let here = finder.here { Text(Look.metres(spot.location.distance(from: here))).foregroundStyle(Look.quiet) }
                            }
                            .frame(minHeight: 44)
                        }
                    }
                    if let problem { Text(problem).foregroundStyle(Look.quiet) } else if stops.isEmpty { ProgressView() }
                }
            }
            .navigationTitle("Departures")
            .navigationDestination(for: Spot.self) { BoardView(stop: $0) }
            .toolbar { Button { picking = true } label: { Image(systemName: "magnifyingglass") }.accessibilityLabel("Find a stop") }
            .refreshable { await load() }
            .task { if stops.isEmpty { await load() } }
        }
        .sheet(isPresented: $picking) {
            PlacePicker(title: "Stop", stopsOnly: true) { spot in
                if let spot { store.used(spot); picked = [spot] }
            }
        }
    }
    private func load() async {
        guard let here = await finder.wait() else { problem = finder.denied ? "Allow location in iPhone Settings, or search for a stop." : "Couldn't find where you are."; return }
        do {
            stops = try await Transit.stops(around: here)
            problem = stops.isEmpty ? "No stops within walking distance." : nil
        } catch is CancellationError {
        } catch { problem = error.localizedDescription }
    }
}

struct BoardView: View {
    let stop: Spot
    @State private var rides: [Ride] = []
    @State private var problem: String?
    @State private var loading = true
    @State private var kind = 0

    private var shown: [Ride] {
        rides.filter { kind == 0 || (kind == 2) == Vehicle.buses.contains($0.mode) }
    }
    var body: some View {
        TimelineView(.periodic(from: .now, by: 10)) { context in
            List {
                NavigationLink { WalkView(goal: stop, rides: []) } label: { Label("Walk to this stop", systemImage: "figure.walk").font(.app(17, .semibold)).foregroundStyle(Look.link).frame(minHeight: 44) }
                Picker("Show", selection: $kind) { Text("All").tag(0); Text("Trains").tag(1); Text("Buses").tag(2) }.pickerStyle(.segmented).listRowSeparator(.hidden)
                ForEach(shown.filter { $0.actual > context.date.addingTimeInterval(-30) }) { ride in
                    NavigationLink { RunView(ride: ride, later: rides) } label: { RideRow(ride: ride, now: context.date) }
                }
                if let problem { Message(text: problem) { Task { await load() } } }
                else if loading && rides.isEmpty { ProgressView() }
                else if shown.isEmpty { Text("Nothing leaving soon.").foregroundStyle(Look.quiet) }
            }
            .listStyle(.plain)
        }
        .navigationTitle(stop.name)
        .refreshable { await load() }
        .task {
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }
    private func load() async {
        loading = true
        defer { loading = false }
        do { rides = try await Transit.board(at: stop); problem = nil } catch is CancellationError {
        } catch { problem = error.localizedDescription }
    }
}

/// All stops of one train or bus.
struct RunView: View {
    let ride: Ride
    let later: [Ride]
    @State private var run: Itinerary?
    @State private var problem: String?

    private var rides: [Ride] {
        [ride] + later.filter { $0.actual > ride.actual && $0.line == ride.line && $0.headsign == ride.headsign }
    }
    var body: some View {
        List {
            TimelineView(.periodic(from: .now, by: 10)) { RideRow(ride: ride, now: $0.date) }
            if let run {
                ForEach(Array(places(run).enumerated()), id: \.offset) { _, place in
                    HStack {
                        Text((place.departure ?? place.arrival).map { Look.clock.string(from: $0) } ?? "").monospacedDigit().fontWeight(.semibold).frame(width: 54, alignment: .leading)
                        Text(place.name).fontWeight(place.stopId == ride.stop.stopId ? .bold : .regular)
                        Spacer()
                        if !place.platform.isEmpty { Text(place.platform).foregroundStyle(Look.quiet) }
                    }
                    .strikethrough(place.cancelled ?? false)
                }
            } else if let problem { Text(problem).foregroundStyle(Look.quiet) } else { ProgressView() }
        }
        .listStyle(.plain)
        .navigationTitle(ride.line).navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            NavigationLink { WalkView(goal: ride.stop, rides: rides) } label: { WideButton(title: "Walk to this stop", icon: "figure.walk") }
                .padding(.horizontal, 16).padding(.vertical, 8)
        }
        .task {
            guard run == nil else { return }
            guard let id = ride.tripId else { problem = "No stop list for this one."; return }
            do { run = try await Transit.run(id) } catch is CancellationError {
            } catch { problem = error.localizedDescription }
        }
    }
    private func places(_ run: Itinerary) -> [Place] {
        run.legs.flatMap { [$0.from] + ($0.intermediateStops ?? []) + [$0.to] }
    }
}
