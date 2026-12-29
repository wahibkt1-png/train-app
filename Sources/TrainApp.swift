import SwiftUI

@main
struct TrainApp: App {
    @StateObject private var store = Store()
    @StateObject private var finder = Finder()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            TabView {
                SearchView().tabItem { Label("Trips", systemImage: "magnifyingglass") }
                NearbyView().tabItem { Label("Departures", systemImage: "list.bullet") }
                StopMapView().tabItem { Label("Walk", systemImage: "figure.walk") }
                SavedView().tabItem { Label("Saved", systemImage: "bookmark") }
            }
            .tint(Look.link)
            .environmentObject(store)
            .environmentObject(finder)
        }
        .onChange(of: phase) { _, new in
            if new == .active { finder.start() } else if new == .background { finder.stop() }
        }
    }
}
