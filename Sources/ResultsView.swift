import MapKit
import SwiftUI

struct ResultsView: View {
    let query: TripQuery
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var finder: Finder
    @State private var start: Spot?
    @State private var trips: [Itinerary] = []
    @State private var earlier: String?
    @State private var later: String?
    @State private var problem: String?
    @State private var loading = true
    @State private var walkTime: Int?

    private var saved: SavedTrip { SavedTrip(from: query.from, to: query.to) }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            ScrollView {
                LazyVStack(spacing: 12) {
                    if canWalk { walkRow }
                    if let earlier { more("Earlier", earlier, before: true) }
                    ForEach(trips, id: \.key) { trip in
                        NavigationLink { TripView(trip: trip, query: query, start: start) } label: { TripCard(trip: trip, now: context.date) }
                            .buttonStyle(.plain)
                    }
                    if let later { more("Later", later, before: false) }
                    if loading && trips.isEmpty { ProgressView().padding(40) }
                    if let problem { Message(text: problem) { Task { await load() } } }
                    else if !loading && trips.isEmpty { Message(text: "No connections found for this time.") }
                }
                .padding(16)
            }
        }
        .background(Look.page)
        .refreshable { await load() }
        .navigationTitle("To " + query.to.name).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button { store.toggle(saved) } label: { Image(systemName: store.trips.contains(saved) ? "bookmark.fill" : "bookmark") }
                .accessibilityLabel("Save trip")
        }
        .task { if trips.isEmpty { await load() } }
    }

    /// Walking all the way, when you start where you are and it isn't too far.
    private var canWalk: Bool {
        guard query.from == nil, let start else { return false }
        return start.location.distance(from: query.to.location) < 8000
    }
    private var walkRow: some View {
        NavigationLink { WalkView(goal: query.to, rides: []) } label: {
            HStack(spacing: 14) {
                Image(systemName: "figure.walk").font(.app(20, .bold)).frame(width: 28)
                Text("Walk the whole way").font(.app(18, .bold))
                Spacer(minLength: 0)
                if let walkTime { Text(Look.length(walkTime)).font(.app(16, .semibold)) }
                Image(systemName: "chevron.right").font(.app(15, .semibold))
            }
            .foregroundStyle(Look.link)
            .padding(.horizontal, 16).frame(minHeight: 58)
            .background(Look.walk, in: RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.plain)
    }

    private func more(_ title: String, _ cursor: String, before: Bool) -> some View {
        Button(title) { Task { await page(cursor, before: before) } }
            .font(.app(16, .semibold)).tint(Look.link).frame(minHeight: 44).disabled(loading)
    }

    private func load() async {
        loading = true
        defer { loading = false }
        if let from = query.from { start = from } else {
            guard let here = await finder.wait() else {
                problem = finder.denied ? "Allow location for this app in iPhone Settings, or pick a start." : "Couldn't find where you are."
                return
            }
            start = Spot(name: "My location", lat: here.coordinate.latitude, lon: here.coordinate.longitude)
        }
        guard let start else { return }
        do {
            let answer = try await Transit.plan(from: start, to: query.to, time: query.time, arrive: query.arrive, localOnly: query.localOnly)
            trips = unique(answer.itineraries)
            walkTime = answer.direct?.first { $0.rides.isEmpty }?.duration
            earlier = usable(answer.previousPageCursor)
            later = usable(answer.nextPageCursor)
            problem = nil
        } catch is CancellationError {
        } catch { problem = error.localizedDescription }
    }
    private func page(_ cursor: String, before: Bool) async {
        guard let start, !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let answer = try await Transit.plan(from: start, to: query.to, time: query.time, arrive: query.arrive, localOnly: query.localOnly, cursor: cursor)
            trips = unique(before ? answer.itineraries + trips : trips + answer.itineraries)
            if before { earlier = usable(answer.previousPageCursor) } else { later = usable(answer.nextPageCursor) }
            problem = nil
        } catch is CancellationError {
        } catch { problem = error.localizedDescription }
    }
    private func usable(_ cursor: String?) -> String? { cursor?.isEmpty == false ? cursor : nil }
    private func unique(_ list: [Itinerary]) -> [Itinerary] {
        var seen = Set<String>()
        return list.filter { seen.insert($0.key).inserted }.sorted { $0.startTime < $1.startTime }
    }
}

struct TripCard: View {
    let trip: Itinerary
    let now: Date
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(Look.clock.string(from: trip.startTime) + " to " + Look.clock.string(from: trip.endTime))
                    .font(.app(23, .bold)).monospacedDigit().foregroundStyle(Look.text).strikethrough(trip.cancelled)
                Spacer()
                Text(Look.length(trip.duration)).font(.app(16, .semibold)).foregroundStyle(Look.quiet)
            }
            Bar(legs: trip.legs).frame(height: 26)
            HStack {
                Text(trip.startTime > now ? "Leave " + Look.until(trip.startTime, now) : "Already left").foregroundStyle(Look.link)
                Spacer()
                Text(status).foregroundStyle(bad ? Look.bad : Look.good)
            }
            .font(.app(16, .semibold))
        }
        .padding(16)
        .background(Look.card, in: RoundedRectangle(cornerRadius: 20))
        .accessibilityElement(children: .combine)
    }
    private var bad: Bool { trip.cancelled || (trip.rides.first?.delay ?? 0) > 0 }
    private var status: String {
        guard let first = trip.rides.first else { return "" }
        if trip.cancelled { return "Cancelled" }
        if first.delay > 0 { return "\(first.delay) min late" }
        let place = first.from.platform.isEmpty ? "" : "Platform \(first.from.platform)"
        return [place, first.realTime ? "on time" : ""].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    struct Bar: View {
        let legs: [Leg]
        var body: some View {
            GeometryReader { box in
                let shown = legs.filter { !$0.isWalk || $0.duration >= 60 }
                let walks = shown.filter(\.isWalk).count
                let rides = shown.filter { !$0.isWalk }
                let free = max(0, box.size.width - CGFloat(walks) * 36 - CGFloat(max(0, shown.count - 1)) * 5)
                let least = min(44, free / CGFloat(max(1, rides.count)))
                let total = CGFloat(max(1, rides.reduce(0) { $0 + $1.duration }))
                let spread = max(0, free - least * CGFloat(rides.count))
                HStack(spacing: 5) {
                    ForEach(Array(shown.enumerated()), id: \.offset) { _, leg in
                        if leg.isWalk {
                            HStack(spacing: 2) { Image(systemName: "figure.walk"); Text("\(max(1, leg.duration / 60))") }
                                .font(.app(13, .semibold)).foregroundStyle(Look.quiet).frame(width: 36)
                        } else {
                            Text(leg.line).font(.app(13, .bold)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.6)
                                .padding(.horizontal, 4)
                                .frame(width: least + spread * CGFloat(leg.duration) / total, height: 26)
                                .background(Look.vehicle(leg.mode), in: RoundedRectangle(cornerRadius: 7))
                        }
                    }
                }
            }
        }
    }
}

struct TripView: View {
    @State var trip: Itinerary
    let query: TripQuery
    let start: Spot?
    @State private var open: Set<Int> = []
    @State private var reminded = false
    @State private var reminderProblem = false
    @State private var showingMap = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    Text(trip.cancelled ? "A part is cancelled" : (trip.startTime > context.date ? "Leave " + Look.until(trip.startTime, context.date) : "On the way"))
                        .font(.app(32, .bold))
                    Text([Look.length(trip.duration), changes].joined(separator: ", ")).font(.app(17)).opacity(0.85)
                }
                .foregroundStyle(.white).frame(maxWidth: .infinity, alignment: .leading).padding(20)
                .background(Look.ink, in: RoundedRectangle(cornerRadius: 24))
                .padding(.horizontal, 16)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(trip.legs.enumerated()), id: \.offset) { index, leg in
                        stop(leg.startTime, leg.scheduledStartTime, leg.from, leg.isWalk ? "" : leg.from.platform, leg.from.platformChanged)
                        if leg.isWalk { walk(index, leg) } else { ride(index, leg) }
                        if index == trip.legs.count - 1 {
                            stop(leg.endTime, leg.scheduledEndTime, leg.to, leg.isWalk ? "" : leg.to.platform, leg.to.platformChanged)
                        }
                    }
                }
                .padding(20)
            }
        }
        .background(Look.card)
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 10) {
                Button {
                    if reminded { Reminder.clear(trip); reminded = false } else {
                        Task { reminded = await Reminder.set(for: trip, to: query.to.name); reminderProblem = !reminded }
                    }
                } label: { WideButton(title: reminded ? "Reminder on" : "Remind me", icon: reminded ? "bell.fill" : "bell", fill: Look.soft, colour: Look.text) }
                if let first = firstWalk {
                    NavigationLink { WalkView(goal: first.goal, rides: first.rides) } label: { WideButton(title: "Start walking", icon: "figure.walk") }
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 8).background(Look.card)
        }
        .navigationTitle(query.to.name).navigationBarTitleDisplayMode(.inline)
        .toolbar { Button { showingMap = true } label: { Image(systemName: "map") }.accessibilityLabel("Show on map") }
        .sheet(isPresented: $showingMap) { TripMap(trip: trip) }
        .alert("Allow notifications for this app in iPhone Settings to get reminders.", isPresented: $reminderProblem) { Button("OK") {} }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                await refresh()
            }
        }
        .refreshable { await refresh() }
    }

    private var changes: String { trip.transfers == 0 ? "no changes" : (trip.transfers == 1 ? "1 change" : "\(trip.transfers) changes") }
    private var firstWalk: (goal: Spot, rides: [Ride])? {
        guard let first = trip.legs.first, first.isWalk else { return nil }
        return target(0)
    }
    private func target(_ index: Int) -> (goal: Spot, rides: [Ride]) {
        let next = trip.legs.dropFirst(index + 1).first { !$0.isWalk }
        return (trip.legs[index].to.spot, next.map { [$0.ride] } ?? [])
    }

    private func stop(_ time: Date, _ planned: Date, _ place: Place, _ platform: String, _ changed: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                Text(Look.clock.string(from: time)).font(.app(17, .bold)).monospacedDigit().foregroundStyle(time.timeIntervalSince(planned) >= 60 ? Look.bad : Look.text)
                if time.timeIntervalSince(planned) >= 60 { Text(Look.clock.string(from: planned)).font(.app(13)).strikethrough().foregroundStyle(Look.quiet) }
            }
            .frame(width: 50, alignment: .leading)
            Circle().strokeBorder(Look.text, lineWidth: 4).frame(width: 14, height: 14)
            Text(place.name).font(.app(18, .semibold)).foregroundStyle(Look.text)
            Spacer(minLength: 4)
            if !platform.isEmpty { Text("Platform " + platform).font(.app(15, .semibold)).foregroundStyle(changed ? Look.bad : Look.quiet).fixedSize() }
        }
        .padding(.vertical, 4)
    }
    private func beside<Rail: View, Content: View>(@ViewBuilder rail: () -> Rail, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Color.clear.frame(width: 50, height: 1)
            rail().frame(width: 14)
            content().frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
    private func walk(_ index: Int, _ leg: Leg) -> some View {
        beside {
            Path { p in p.move(to: .init(x: 7, y: 4)); p.addLine(to: .init(x: 7, y: 62)) }
                .stroke(Look.blue, style: StrokeStyle(lineWidth: 5, lineCap: .round, dash: [0.1, 10])).frame(minHeight: 66)
        } content: {
            let goal = target(index)
            NavigationLink { WalkView(goal: goal.goal, rides: goal.rides) } label: {
                HStack(spacing: 10) {
                    Image(systemName: "figure.walk").font(.app(20, .semibold))
                    VStack(alignment: .leading) {
                        Text("Walk \(max(1, leg.duration / 60)) min").font(.app(17, .bold))
                        if let metres = leg.distance { Text(Look.metres(metres) + ", show me the way").font(.app(15)) }
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                }
                .foregroundStyle(Look.link).padding(.horizontal, 14).frame(minHeight: 56)
                .background(Look.walk, in: RoundedRectangle(cornerRadius: 15))
            }
        }
    }
    private func ride(_ index: Int, _ leg: Leg) -> some View {
        beside {
            Rectangle().fill(Look.vehicle(leg.mode)).frame(width: 5)
        } content: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    LineTag(line: leg.line, mode: leg.mode)
                    Text("to " + (leg.headsign ?? "")).font(.app(17, .semibold)).foregroundStyle(Look.text)
                }
                if leg.cancelled ?? false { Text("Cancelled").font(.app(16, .bold)).foregroundStyle(Look.bad) }
                let stops = leg.intermediateStops ?? []
                Button { if open.contains(index) { open.remove(index) } else { open.insert(index) } } label: {
                    Text((open.contains(index) ? "Hide" : "\(stops.count + 1)") + (stops.isEmpty && !open.contains(index) ? " stop, " : " stops, ") + Look.length(leg.duration))
                        .font(.app(16, .semibold)).foregroundStyle(Look.link).frame(minHeight: 36)
                }
                .disabled(stops.isEmpty)
                if open.contains(index) {
                    ForEach(Array(stops.enumerated()), id: \.offset) { _, s in
                        HStack { Text(s.name); Spacer(); if let t = s.arrival ?? s.departure { Text(Look.clock.string(from: t)).monospacedDigit() } }
                            .font(.app(15)).foregroundStyle(Look.quiet).strikethrough(s.cancelled ?? false)
                    }
                }
                ForEach(Array((leg.alerts ?? []).prefix(3).enumerated()), id: \.offset) { _, note in
                    Label(note.headerText.isEmpty ? note.descriptionText : note.headerText, systemImage: "exclamationmark.triangle")
                        .font(.app(15)).foregroundStyle(Look.bad)
                }
            }
        }
    }
    private func refresh() async {
        guard let start else { return }
        // Ask from just before the planned start, so the same trip is in the answer.
        let planned = (trip.legs.first?.scheduledStartTime ?? trip.startTime).addingTimeInterval(-120)
        guard let answer = try? await Transit.plan(from: start, to: query.to, time: planned, arrive: false, localOnly: query.localOnly),
              let fresh = answer.itineraries.first(where: { $0.key == trip.key }) else { return }
        trip = fresh
        if reminded { _ = await Reminder.set(for: fresh, to: query.to.name) }
    }
}

struct TripMap: View {
    let trip: Itinerary
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Map {
                ForEach(Array(trip.legs.enumerated()), id: \.offset) { _, leg in
                    MapPolyline(coordinates: leg.legGeometry.coordinates)
                        .stroke(leg.isWalk ? Look.blue : Look.vehicle(leg.mode),
                                style: StrokeStyle(lineWidth: leg.isWalk ? 7 : 6, lineCap: .round, lineJoin: .round, dash: leg.isWalk ? [0.1, 12] : []))
                    Marker(leg.from.name, systemImage: Vehicle.icon(leg.mode), coordinate: leg.from.spot.coordinate)
                        .tint(leg.isWalk ? Look.blue : Look.vehicle(leg.mode))
                }
                if let end = trip.legs.last { Marker(end.to.name, systemImage: "flag.fill", coordinate: end.to.spot.coordinate) }
                UserAnnotation()
            }
            .navigationTitle("Your trip").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}
