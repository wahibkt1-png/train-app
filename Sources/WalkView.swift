import MapKit
import SwiftUI

struct WalkView: View {
    let station: Station
    @ObservedObject var board: Board
    /// Nil when you only want the way to the station.
    @State var departure: Departure?
    @StateObject private var guide = WalkGuide()
    @State private var camera: MapCameraPosition = .userLocation(followsHeading: true, fallback: .automatic)
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Map(position: $camera) {
            if let route = guide.route {
                MapPolyline(route.polyline)
                    .stroke(Look.blue, style: StrokeStyle(lineWidth: 9, lineCap: .round, lineJoin: .round, dash: [0.1, 15]))
            }
            if let target = guide.target {
                Annotation(station.name, coordinate: target, anchor: .bottom) {
                    Image(systemName: "tram.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(Look.ink, in: RoundedRectangle(cornerRadius: 12))
                }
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
                        .foregroundStyle(Look.blue)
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
        .onAppear {
            guide.start(to: station)
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear {
            guide.stop()
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .onChange(of: board.departures) { _, new in
            if let fresh = new.first(where: { $0.id == departure?.id }) { departure = fresh }
        }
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
        let spare = departure.map { Int((($0.actual.timeIntervalSince(now) - guide.secondsLeft) / 60).rounded(.down)) }
        return VStack(spacing: 18) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(headline(spare)).font(.system(size: 28, weight: .bold))
                    Text(detail(spare)).font(.system(size: 17, weight: .medium)).foregroundStyle(.secondary)
                }
                Spacer()
                if guide.route != nil {
                    VStack(alignment: .trailing, spacing: 6) {
                        Text("\(Int((guide.secondsLeft / 60).rounded(.up))) min")
                            .font(.system(size: 28, weight: .bold)).foregroundStyle(Look.blue)
                        Text(Look.metres(guide.metresLeft))
                            .font(.system(size: 17, weight: .medium)).foregroundStyle(.secondary)
                    }
                }
            }
            if let departure {
                DepartureRow(departure: departure, now: now)
                    .padding(.horizontal, 16).padding(.vertical, 14)
                    .background(Look.soft, in: RoundedRectangle(cornerRadius: 18))
            }
            HStack(spacing: 10) {
                if departure != nil {
                    Button { nextTrain() } label: {
                        Text("Later train").frame(maxWidth: .infinity, minHeight: 52)
                            .background(Look.soft, in: RoundedRectangle(cornerRadius: 16))
                    }
                    .foregroundStyle(.primary)
                }
                Button { dismiss() } label: {
                    Text("End walk").frame(maxWidth: .infinity, minHeight: 52)
                        .background(Look.ink, in: RoundedRectangle(cornerRadius: 16))
                }
                .foregroundStyle(.white)
            }
            .font(.system(size: 17, weight: .semibold))
        }
        .padding(.horizontal, 20).padding(.top, 22).padding(.bottom, 8)
        .background(
            UnevenRoundedRectangle(topLeadingRadius: 28, topTrailingRadius: 28)
                .fill(Look.card)
                .shadow(color: .black.opacity(0.12), radius: 10, y: -4)
                .ignoresSafeArea(edges: .bottom)
        )
    }

    private func headline(_ spare: Int?) -> String {
        if departure?.cancelled == true { return "Train cancelled" }
        if guide.route == nil { return "One moment" }
        if guide.arrived { return "You're there" }
        guard let spare else { return "On your way" }
        if spare >= 2 { return "You'll make it" }
        return spare >= 0 ? "Hurry up" : "Too tight"
    }

    private func detail(_ spare: Int?) -> String {
        if departure?.cancelled == true { return "Tap Later train" }
        if guide.route == nil { return "Finding the way" }
        guard let spare else { return "to " + station.name }
        return spare >= 0 ? "\(spare) min to spare" : "\(-spare) min short"
    }

    private func nextTrain() {
        guard let departure else { return }
        let same = board.departures.first {
            $0.actual > departure.actual && !$0.cancelled && $0.line == departure.line && $0.destination == departure.destination
        }
        let any = board.departures.first { $0.actual > departure.actual && !$0.cancelled }
        if let next = same ?? any { self.departure = next }
    }
}
