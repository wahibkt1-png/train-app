import MapKit
import SwiftUI

struct WalkView: View {
    let goal: Spot
    /// The train or bus to catch, then later ones. Empty when you only want the way.
    @State var rides: [Ride]
    @State private var index = 0
    @StateObject private var guide = WalkGuide()
    @State private var camera: MapCameraPosition = .userLocation(followsHeading: true, fallback: .automatic)
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Map(position: $camera) {
            if let route = guide.route {
                MapPolyline(route.polyline)
                    .stroke(Look.blue, style: StrokeStyle(lineWidth: 9, lineCap: .round, lineJoin: .round, dash: [0.1, 15]))
            }
            Annotation(goal.name, coordinate: goal.coordinate, anchor: .bottom) {
                Image(systemName: goal.stopId == nil ? "flag.fill" : (ride.map { Vehicle.icon($0.mode) } ?? Vehicle.icon(goal.modes)))
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(Look.ink, in: RoundedRectangle(cornerRadius: 12))
            }
            UserAnnotation()
        }
        .mapStyle(.standard(elevation: .flat, pointsOfInterest: .excludingAll))
        .mapControls { }
        .safeAreaInset(edge: .top) { turnCard }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .trailing, spacing: 14) {
                Button {
                    withAnimation { camera = .userLocation(followsHeading: true, fallback: .automatic) }
                } label: {
                    Image(systemName: "location.fill")
                        .foregroundStyle(Look.link)
                        .frame(width: 48, height: 48)
                        .background(Look.card, in: Circle())
                        .shadow(color: .black.opacity(0.18), radius: 4, y: 2)
                }
                .accessibilityLabel("Centre map on me")
                .padding(.trailing, 14)
                TimelineView(.periodic(from: .now, by: 10)) { sheet(now: $0.date) }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .onAppear {
            guide.start(to: goal)
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear {
            guide.stop()
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .task { await keepFresh() }
    }

    private var turnCard: some View {
        HStack(spacing: 16) {
            Image(systemName: turnIcon).font(.system(size: 32, weight: .bold)).frame(width: 44)
            VStack(alignment: .leading, spacing: 2) {
                if guide.route != nil && !guide.arrived {
                    Text(Look.metres(guide.metresToTurn)).font(.system(size: 30, weight: .bold))
                }
                Text(guide.problem ?? guide.instruction)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 18).padding(.vertical, 14)
        .background(Look.ink, in: RoundedRectangle(cornerRadius: 22))
        .padding(.horizontal, 12)
    }

    private var turnIcon: String {
        let text = guide.instruction.lowercased()
        if guide.problem != nil { return "exclamationmark.triangle" }
        if guide.arrived { return "checkmark" }
        if text.contains("left") || text.contains("links") { return "arrow.turn.up.left" }
        if text.contains("right") || text.contains("rechts") { return "arrow.turn.up.right" }
        return "arrow.up"
    }

    private func sheet(now: Date) -> some View {
        let spare = ride.map { Int((($0.actual.timeIntervalSince(now) - guide.secondsLeft) / 60).rounded(.down)) }
        return VStack(spacing: 18) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(headline(spare)).font(.app(28, .bold)).foregroundStyle(Look.text)
                    Text(detail(spare)).font(.app(17)).foregroundStyle(Look.quiet).lineLimit(2)
                }
                Spacer()
                if guide.route != nil {
                    VStack(alignment: .trailing, spacing: 6) {
                        Text("\(Int((guide.secondsLeft / 60).rounded(.up))) min").font(.app(28, .bold)).foregroundStyle(Look.link)
                        Text(Look.metres(guide.metresLeft)).font(.app(17)).foregroundStyle(Look.quiet)
                    }
                    .fixedSize()
                }
            }
            if let ride {
                RideRow(ride: ride, now: now).padding(.horizontal, 16).padding(.vertical, 14)
                    .background(Look.soft, in: RoundedRectangle(cornerRadius: 18))
            }
            HStack(spacing: 10) {
                if let next = nextIndex {
                    Button { index = next } label: { WideButton(title: "Next one", fill: Look.soft, colour: Look.text) }
                }
                Button { dismiss() } label: { WideButton(title: "End walk", fill: Look.inkSoft) }
            }
        }
        .padding(.horizontal, 20).padding(.top, 22).padding(.bottom, 8)
        .background(
            UnevenRoundedRectangle(topLeadingRadius: 28, topTrailingRadius: 28).fill(Look.card)
                .shadow(color: .black.opacity(0.12), radius: 10, y: -4).ignoresSafeArea(edges: .bottom)
        )
    }

    private var ride: Ride? { rides.indices.contains(index) ? rides[index] : nil }
    private var nextIndex: Int? { rides.indices.first { $0 > index && !rides[$0].cancelled } }

    private func headline(_ spare: Int?) -> String {
        if ride?.cancelled == true { return "Cancelled" }
        if guide.route == nil { return "One moment" }
        if guide.arrived { return "You're there" }
        guard let spare else { return "On your way" }
        if spare >= 2 { return "You'll make it" }
        return spare >= 0 ? "Hurry up" : "Too tight"
    }

    private func detail(_ spare: Int?) -> String {
        if ride?.cancelled == true { return nextIndex == nil ? "Check for another connection" : "Tap Next one" }
        if guide.route == nil { return "Finding the way" }
        guard let spare else { return "to " + goal.name }
        return (spare >= 0 ? "\(spare) min to spare" : "\(-spare) min short") + " at " + goal.name
    }

    /// Keeps the delay fresh while you walk.
    private func keepFresh() async {
        guard !rides.isEmpty, goal.stopId != nil else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(60))
            guard let board = try? await Transit.board(at: goal) else { continue }
            for i in rides.indices {
                guard let id = rides[i].tripId, let fresh = board.first(where: { $0.tripId == id }) else { continue }
                rides[i].actual = fresh.actual
                rides[i].realTime = fresh.realTime
                rides[i].platform = fresh.platform
                rides[i].platformChanged = fresh.platformChanged
                rides[i].cancelled = fresh.cancelled
            }
        }
    }
}
