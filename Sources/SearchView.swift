import SwiftUI

struct TripQuery: Hashable {
    var from: Spot?          // nil means my location
    var to: Spot
    var time: Date?
    var arrive = false
    var localOnly = false
}

struct SearchView: View {
    @EnvironmentObject private var store: Store
    @State private var from: Spot?
    @State private var to: Spot?
    @State private var time: Date?
    @State private var arrive = false
    @AppStorage("localOnly") private var localOnly = false
    @State private var picking: Field?
    @State private var pickingTime = false
    @State private var path: [TripQuery] = []

    enum Field: Identifiable, Hashable {
        case from, to, label(String)
        var id: Self { self }
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                header
                VStack(alignment: .leading, spacing: 10) {
                    Text("One tap").font(.app(20, .bold)).foregroundStyle(Look.text)
                    ForEach(Store.labels, id: \.0) { label, icon in quick(label, icon) }
                    if !store.trips.isEmpty {
                        Text("Saved trips").font(.app(20, .bold)).foregroundStyle(Look.text).padding(.top, 12)
                        ForEach(store.trips) { trip in
                            Button { go(TripQuery(from: trip.from, to: trip.to, localOnly: localOnly)) } label: {
                                row("bookmark", (trip.from?.name ?? "My location") + " to " + trip.to.name, "Leave now")
                            }
                        }
                    }
                }
                .padding(20)
            }
            .background(Look.page)
            .ignoresSafeArea(edges: .top)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: TripQuery.self) { ResultsView(query: $0) }
        }
        .sheet(item: $picking) { field in
            PlacePicker(title: title(field), allowHere: field == .from || field == .to) { spot in
                switch field {
                case .from: from = spot
                case .to:
                    if let spot { to = spot }
                case .label(let name): store.places[name] = spot
                }
            }
        }
        .sheet(isPresented: $pickingTime) { TimePicker(time: $time, arrive: $arrive).presentationDetents([.height(420)]) }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Where to?").font(.app(32, .bold))
            HStack(spacing: 12) {
                VStack(spacing: 0) {
                    field(from?.name ?? "My location", dot: false, faded: false) { picking = .from }
                    Rectangle().fill(Look.line).frame(height: 1)
                    field(to?.name ?? "Stop, address or place", dot: true, faded: to == nil) { picking = .to }
                }
                Button {
                    // "My location" can only be a start, so there is nothing to swap without one.
                    if let start = from, let end = to { (from, to) = (end, start) } else if let end = to { from = end; to = nil }
                } label: {
                    Image(systemName: "arrow.up.arrow.down").font(.app(18, .semibold)).foregroundStyle(Look.text)
                        .frame(width: 46, height: 46).background(Look.soft, in: Circle())
                }
                .accessibilityLabel("Swap start and destination")
            }
            .padding(.horizontal, 16).padding(.vertical, 4)
            .background(Look.card, in: RoundedRectangle(cornerRadius: 20))
            HStack(spacing: 10) {
                Button { pickingTime = true } label: { chip(timeText) }
                Button { localOnly.toggle() } label: { chip(localOnly ? "Local only" : "All transport") }
            }
            Button {
                guard let to else { picking = .to; return }
                go(TripQuery(from: from, to: to, time: time, arrive: arrive, localOnly: localOnly))
            } label: { WideButton(title: "Find connections") }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 20).padding(.top, 72).padding(.bottom, 24)
        .background(UnevenRoundedRectangle(bottomLeadingRadius: 28, bottomTrailingRadius: 28).fill(Look.ink))
    }

    private func field(_ text: String, dot: Bool, faded: Bool, tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            HStack(spacing: 12) {
                Circle().strokeBorder(dot ? Look.text : Look.blue, lineWidth: dot ? 6 : 3).frame(width: 12, height: 12)
                Text(text).font(.app(18, .semibold)).foregroundStyle(faded ? Look.quiet : Look.text).lineLimit(1)
                Spacer(minLength: 0)
            }
            .frame(minHeight: 54).contentShape(Rectangle())
        }
    }
    private func chip(_ text: String) -> some View {
        Text(text).font(.app(16, .semibold)).lineLimit(1).minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, minHeight: 48).background(Look.inkSoft, in: RoundedRectangle(cornerRadius: 15))
    }
    private func quick(_ label: String, _ icon: String) -> some View {
        Button {
            if let spot = store.places[label] { go(TripQuery(to: spot, localOnly: localOnly)) } else { picking = .label(label) }
        } label: { row(icon, label, store.places[label]?.name ?? "Tap to set it") }
    }
    private func row(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.app(20, .semibold)).foregroundStyle(Look.link).frame(width: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.app(18, .semibold)).foregroundStyle(Look.text).lineLimit(1)
                Text(detail).font(.app(15)).foregroundStyle(Look.quiet).lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").foregroundStyle(Look.quiet)
        }
        .padding(.horizontal, 16).frame(minHeight: 66)
        .background(Look.card, in: RoundedRectangle(cornerRadius: 18))
    }
    private var timeText: String {
        guard let time else { return "Leave now" }
        let day = Calendar.current.isDateInToday(time) ? "" : time.formatted(.dateTime.day().month(.abbreviated)) + ", "
        return (arrive ? "Arrive " : "Leave ") + day + Look.clock.string(from: time)
    }
    private func title(_ field: Field) -> String {
        switch field {
        case .from: return "From"
        case .to: return "To"
        case .label(let name): return name
        }
    }
    private func go(_ query: TripQuery) {
        store.used(query.to)
        path.append(query)
    }
}

struct TimePicker: View {
    @Binding var time: Date?
    @Binding var arrive: Bool
    @State private var chosen = Date()
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 16) {
            Picker("", selection: $arrive) { Text("Leave at").tag(false); Text("Arrive by").tag(true) }.pickerStyle(.segmented)
            DatePicker("", selection: $chosen).datePickerStyle(.wheel).labelsHidden()
            HStack(spacing: 10) {
                Button { time = nil; arrive = false; dismiss() } label: { WideButton(title: "Now", fill: Look.soft, colour: Look.text) }
                Button { time = chosen; dismiss() } label: { WideButton(title: "Set") }
            }
        }
        .padding(20)
        .onAppear { chosen = time ?? Date() }
    }
}

struct PlacePicker: View {
    let title: String
    var allowHere = false
    var stopsOnly = false
    var anyPlace = false     // also shops and other places from Apple Maps
    let onPick: (Spot?) -> Void
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var finder: Finder
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var results: [Spot] = []
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            List {
                if text.isEmpty {
                    if title == "From" { button("location.fill", "My location", "", nil) }
                    ForEach(Store.labels, id: \.0) { label, icon in
                        if allowHere, let spot = store.places[label] { button(icon, label, spot.name, spot) }
                    }
                    ForEach(store.recent.filter { !stopsOnly || $0.stopId != nil }) { button("clock", $0.name, $0.detail, $0) }
                } else {
                    ForEach(results) { button($0.stopId == nil ? "mappin" : Vehicle.icon($0.modes), $0.name, $0.detail, $0) }
                    if results.isEmpty, let problem { Text(problem).foregroundStyle(Look.quiet) }
                }
            }
            .listStyle(.plain)
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: stopsOnly ? "Station or bus stop" : anyPlace ? "Shop, address or stop" : "Stop, address or place")
            .autocorrectionDisabled()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .task(id: text) {
                let wanted = text.trimmingCharacters(in: .whitespaces)
                guard wanted.count > 2 else { results = []; problem = nil; return }
                try? await Task.sleep(for: .milliseconds(400))
                if Task.isCancelled { return }
                do {
                    let found = anyPlace
                        ? try await Places.search(wanted, near: finder.here)
                        : try await Transit.search(wanted, near: finder.here, stopsOnly: stopsOnly)
                    if Task.isCancelled { return }
                    results = found
                    problem = found.isEmpty ? "Nothing found." : nil
                } catch is CancellationError {
                } catch { results = []; problem = error.localizedDescription }
            }
        }
    }
    private func button(_ icon: String, _ name: String, _ detail: String, _ spot: Spot?) -> some View {
        Button { onPick(spot); dismiss() } label: {
            HStack(spacing: 14) {
                Image(systemName: icon).foregroundStyle(Look.link).frame(width: 28)
                VStack(alignment: .leading) {
                    Text(name).font(.app(17, .semibold)).foregroundStyle(Look.text)
                    if !detail.isEmpty { Text(detail).font(.app(15)).foregroundStyle(Look.quiet) }
                }
            }
            .frame(minHeight: 44)
        }
    }
}

struct SavedView: View {
    @EnvironmentObject private var store: Store
    @State private var editing: String?
    var body: some View {
        NavigationStack {
            List {
                Section("Places") {
                    ForEach(Store.labels, id: \.0) { label, icon in
                        Button { editing = label } label: {
                            LabeledContent { Text(store.places[label]?.name ?? "Set") } label: { Label(label, systemImage: icon).foregroundStyle(Look.text) }
                        }
                        .swipeActions { if store.places[label] != nil { Button("Remove", role: .destructive) { store.places[label] = nil } } }
                    }
                }
                Section("Trips") {
                    if store.trips.isEmpty { Text("Tap the bookmark on a connection list to save it here.").foregroundStyle(Look.quiet) }
                    ForEach(store.trips) { trip in
                        NavigationLink((trip.from?.name ?? "My location") + " to " + trip.to.name) { ResultsView(query: TripQuery(from: trip.from, to: trip.to)) }
                    }
                    .onDelete { store.trips.remove(atOffsets: $0) }
                }
                Section("About") {
                    Link("Trip data: Transitous and its sources", destination: URL(string: "https://transitous.org/sources/")!)
                    Link("Map data for trips: © OpenStreetMap contributors", destination: URL(string: "https://www.openstreetmap.org/copyright")!)
                }
            }
            .navigationTitle("Saved")
        }
        .sheet(isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
            if let label = editing { PlacePicker(title: label) { spot in if let spot { store.places[label] = spot } } }
        }
    }
}
