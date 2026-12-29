import SwiftUI

@main
struct TrainApp: App {
    var body: some Scene {
        WindowGroup { BoardView() }
    }
}

// MARK: - Look

enum Look {
    static let ink = Color(red: 0.078, green: 0.125, blue: 0.18)
    static let blue = Color(red: 0.12, green: 0.39, blue: 0.94)
    static let card = Color(.systemBackground)
    static let soft = Color(.secondarySystemBackground)

    static func metres(_ m: Double) -> String {
        if m >= 1000 { return String(format: "%.1f km", m / 1000) }
        return "\(Int((m / 10).rounded()) * 10) m"
    }

    static let clock: DateFormatter = {
        let f = DateFormatter()
        f.timeZone = TimeZone(identifier: "Europe/Berlin")
        f.dateFormat = "HH:mm"
        return f
    }()

    static func lineColour(_ line: String) -> Color {
        if line.hasPrefix("S") { return Color(red: 0.0, green: 0.45, blue: 0.2) }
        if line.hasPrefix("RE") || line.hasPrefix("RB") { return Color(red: 0.78, green: 0.06, blue: 0.18) }
        return ink
    }
}

// MARK: - Live board

@MainActor
final class Board: ObservableObject {
    @Published var departures: [Departure] = []
    @Published var problem: String?
    @Published var loading = false
    @Published var station: Station {
        didSet {
            departures = []
            UserDefaults.standard.set(try? JSONEncoder().encode(station), forKey: "station")
        }
    }

    init() {
        let saved = UserDefaults.standard.data(forKey: "station")
            .flatMap { try? JSONDecoder().decode(Station.self, from: $0) }
        station = saved ?? Station(eva: "", name: "Königs Wusterhausen")
    }

    func refresh() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let api = DBTimetables()
            if station.eva.isEmpty {
                guard let found = try await api.stations(matching: station.name).first else {
                    problem = "DB doesn't know this station. Pick another one."
                    return
                }
                station = found
            }
            let asked = station
            let fresh = try await api.departures(at: asked)
            guard asked == station else { return }
            departures = fresh
            problem = nil
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            problem = error.localizedDescription
        }
    }
}

struct BoardView: View {
    @StateObject private var board = Board()
    @State private var pickingStation = false
    @State private var showingSettings = false
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 10)) { context in
                List {
                    if let problem = board.problem {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(problem)
                            if !DBTimetables.hasKey {
                                Button("Open Settings") { showingSettings = true }.fontWeight(.semibold)
                            }
                        }
                    }
                    ForEach(board.departures.filter { $0.actual > context.date.addingTimeInterval(-30) }) { departure in
                        NavigationLink(value: departure) { DepartureRow(departure: departure, now: context.date) }
                            .disabled(departure.cancelled)
                    }
                    NavigationLink(value: board.station) {
                        Label("Walk to this station", systemImage: "figure.walk").fontWeight(.semibold)
                    }
                    if board.departures.isEmpty && board.problem == nil {
                        Text(board.loading ? "Loading trains" : "No trains in the next two hours")
                            .foregroundStyle(.secondary)
                    }
                }
                .listStyle(.plain)
            }
            .refreshable { await board.refresh() }
            .navigationTitle(board.station.name)
            .navigationDestination(for: Departure.self) {
                WalkView(station: board.station, board: board, departure: $0)
            }
            .navigationDestination(for: Station.self) {
                WalkView(station: $0, board: board, departure: nil)
            }
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("Change station", systemImage: "magnifyingglass") { pickingStation = true }
                    Button("Settings", systemImage: "gearshape") { showingSettings = true }
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button { openURL(URL(string: "https://www.bahn.de")!) } label: {
                    Text("Plan a trip with DB").fontWeight(.semibold)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .foregroundStyle(.white)
                        .background(Look.ink, in: RoundedRectangle(cornerRadius: 16))
                }
                .padding(.horizontal, 16).padding(.bottom, 8)
            }
        }
        .tint(Look.blue)
        .sheet(isPresented: $pickingStation) {
            StationPicker { station in
                board.station = station
                Task { await board.refresh() }
            }
        }
        .sheet(isPresented: $showingSettings, onDismiss: { Task { await board.refresh() } }) { SettingsView() }
        .task(id: phase) {
            // Five requests per refresh, so once a minute stays far under DB's limit.
            while phase == .active && !Task.isCancelled {
                await board.refresh()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }
}

struct DepartureRow: View {
    let departure: Departure
    let now: Date

    var body: some View {
        HStack(spacing: 14) {
            Text(departure.line)
                .font(.system(size: 17, weight: .bold)).foregroundStyle(.white)
                .lineLimit(1).fixedSize()
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Look.lineColour(departure.line), in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text("to " + departure.destination).font(.system(size: 18, weight: .semibold)).lineLimit(1)
                Text(status).font(.system(size: 15, weight: .medium))
                    .foregroundStyle(departure.cancelled || departure.platformChanged || departure.delayMinutes > 0 ? Color.red : Color.secondary)
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 2) {
                Text(Look.clock.string(from: departure.actual))
                    .font(.system(size: 20, weight: .bold)).monospacedDigit()
                    .strikethrough(departure.cancelled)
                Text(minutes).font(.system(size: 15, weight: .medium)).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var minutes: String {
        let m = Int(departure.actual.timeIntervalSince(now) / 60)
        return m <= 0 ? "now" : "in \(m) min"
    }

    private var status: String {
        if departure.cancelled { return "Cancelled" }
        let platform = departure.platform.isEmpty ? "" : (departure.platformChanged ? "New platform " : "Platform ") + departure.platform + ", "
        let late = departure.delayMinutes
        return platform + (late > 0 ? "\(late) min late" : "on time")
    }
}

// MARK: - Station search and settings

struct StationPicker: View {
    let onPick: (Station) -> Void
    @State private var text = ""
    @State private var results: [Station] = []
    @State private var message = "Type a station name and tap Search."
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if results.isEmpty { Text(message).foregroundStyle(.secondary) }
                ForEach(results) { station in
                    Button(station.name) {
                        onPick(station)
                        dismiss()
                    }
                }
            }
            .navigationTitle("Station")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Königs Wusterhausen")
            .onSubmit(of: .search) { Task { await search() } }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    private func search() async {
        do {
            results = try await DBTimetables().stations(matching: text.trimmingCharacters(in: .whitespaces))
            message = "No station found. Try the full name as DB writes it."
        } catch {
            results = []
            message = error.localizedDescription
        }
    }
}

struct SettingsView: View {
    @State private var clientId = KeyStore.read("clientId")
    @State private var apiKey = KeyStore.read("apiKey")
    @State private var failed = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Client ID", text: $clientId)
                    SecureField("API key", text: $apiKey)
                } header: {
                    Text("DB key")
                } footer: {
                    Text(failed ? "The iPhone couldn't save the key. Try again."
                                : "From developers.deutschebahn.com. Stored only on this iPhone.")
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                Section { Text("Train data: Deutsche Bahn, CC BY 4.0").foregroundStyle(.secondary) }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let a = KeyStore.save(clientId, as: "clientId")
                        let b = KeyStore.save(apiKey, as: "apiKey")
                        if a && b { dismiss() } else { failed = true }
                    }
                }
            }
        }
    }
}
