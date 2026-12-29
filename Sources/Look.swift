import SwiftUI
import UIKit

/// Colours that follow the iPhone's light and dark mode.
enum Look {
    private static func pair(_ light: UInt32, _ dark: UInt32) -> Color {
        func ui(_ v: UInt32) -> UIColor {
            UIColor(red: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
        }
        return Color(UIColor { $0.userInterfaceStyle == .dark ? ui(dark) : ui(light) })
    }
    static let ink = pair(0x14202E, 0x1E2C3D)        // headers, white text on top
    static let inkSoft = pair(0x2B3A4C, 0x31445A)
    static let page = pair(0xEEF2F6, 0x0B1118)
    static let card = pair(0xFFFFFF, 0x161F2A)
    static let soft = pair(0xEEF2F6, 0x243140)
    static let text = pair(0x14202E, 0xF2F5F8)
    static let quiet = pair(0x4B5867, 0xA9B6C4)
    static let line = pair(0xDFE5EB, 0x2A3746)
    static let blue = pair(0x1F63F0, 0x2F6FF2)       // buttons and the route
    static let link = pair(0x1552D6, 0x7FAAFF)       // blue text
    static let walk = pair(0xE6EEFE, 0x1B2F55)
    static let good = pair(0x0B6B34, 0x5FD08D)
    static let bad = pair(0xB80D29, 0xFF8A94)

    static func vehicle(_ mode: String) -> Color {
        switch mode {
        case "SUBURBAN": return Color(red: 0.04, green: 0.42, blue: 0.20)
        case "BUS", "COACH": return Color(red: 0.53, green: 0.18, blue: 0.56)
        case "TRAM": return Color(red: 0.62, green: 0.29, blue: 0.02)
        case "SUBWAY", "METRO", "FERRY": return Color(red: 0.07, green: 0.32, blue: 0.66)
        case "HIGHSPEED_RAIL", "LONG_DISTANCE", "NIGHT_RAIL": return Color(red: 0.28, green: 0.33, blue: 0.40)
        default: return Color(red: 0.78, green: 0.06, blue: 0.18)
        }
    }

    static func metres(_ m: Double) -> String {
        if m >= 1000 { return String(format: "%.1f km", m / 1000) }
        return "\(Int((m / 10).rounded()) * 10) m"
    }
    static func length(_ seconds: Int) -> String {
        let m = Int((Double(seconds) / 60).rounded())
        return m < 60 ? "\(m) min" : "\(m / 60) h \(m % 60)"
    }
    static func until(_ date: Date, _ now: Date) -> String {
        let m = Int((date.timeIntervalSince(now) / 60).rounded(.down))
        if m <= 0 { return "now" }
        return m < 60 ? "in \(m) min" : "in \(m / 60) h \(m % 60)"
    }
    static let clock: DateFormatter = {
        let f = DateFormatter()
        f.timeZone = TimeZone(identifier: "Europe/Berlin")
        f.dateFormat = "HH:mm"
        return f
    }()
}

extension Font {
    static func app(_ size: CGFloat, _ weight: Font.Weight = .medium) -> Font { .system(size: size, weight: weight) }
}

struct LineTag: View {
    let line: String
    let mode: String
    var body: some View {
        Text(line).font(.app(15, .bold)).foregroundStyle(.white).lineLimit(1).fixedSize()
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(Look.vehicle(mode), in: RoundedRectangle(cornerRadius: 7))
    }
}

struct RideRow: View {
    let ride: Ride
    let now: Date

    var body: some View {
        HStack(spacing: 12) {
            LineTag(line: ride.line, mode: ride.mode)
            VStack(alignment: .leading, spacing: 2) {
                Text(ride.headsign).font(.app(17, .semibold)).foregroundStyle(Look.text).lineLimit(1)
                Text(status).font(.app(15)).foregroundStyle(statusColour).lineLimit(1)
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 2) {
                Text(Look.clock.string(from: ride.actual)).font(.app(19, .bold)).monospacedDigit()
                    .foregroundStyle(Look.text).strikethrough(ride.cancelled)
                Text(Look.until(ride.actual, now)).font(.app(15)).foregroundStyle(Look.quiet)
            }
        }
        .accessibilityElement(children: .combine)
    }
    private var status: String {
        if ride.cancelled { return "Cancelled" }
        var parts: [String] = []
        if !ride.platform.isEmpty { parts.append((ride.platformChanged ? "New platform " : "Platform ") + ride.platform) }
        parts.append(ride.delay > 0 ? "\(ride.delay) min late" : (ride.realTime ? "on time" : "timetable"))
        return parts.joined(separator: ", ")
    }
    private var statusColour: Color {
        if ride.cancelled || ride.platformChanged || ride.delay > 0 { return Look.bad }
        return ride.realTime ? Look.good : Look.quiet
    }
}

struct WideButton: View {
    let title: String
    var icon: String?
    var fill = Look.blue
    var colour = Color.white
    var body: some View {
        HStack(spacing: 8) {
            if let icon { Image(systemName: icon) }
            Text(title)
        }
        .font(.app(17, .bold)).foregroundStyle(colour)
        .frame(maxWidth: .infinity, minHeight: 52)
        .background(fill, in: RoundedRectangle(cornerRadius: 16))
    }
}

struct Message: View {
    let text: String
    var retry: (() -> Void)?
    var body: some View {
        VStack(spacing: 12) {
            Text(text).font(.app(17)).foregroundStyle(Look.quiet).multilineTextAlignment(.center)
            if let retry { Button("Try again", action: retry).font(.app(17, .semibold)).tint(Look.link) }
        }
        .frame(maxWidth: .infinity).padding(24)
    }
}
