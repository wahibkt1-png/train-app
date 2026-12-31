import CoreLocation
import Foundation

// MARK: - Places

/// A stop, address or saved place.
struct Spot: Codable, Hashable, Identifiable {
    var name: String
    var detail: String = ""
    var lat: Double
    var lon: Double
    var stopId: String?
    var modes: [String] = []

    var id: String { stopId ?? query }
    var query: String { stopId ?? String(format: "%.6f,%.6f", locale: Locale(identifier: "en_US_POSIX"), lat, lon) }
    var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }
    var location: CLLocation { .init(latitude: lat, longitude: lon) }
}

// MARK: - What Transitous sends

struct Notice: Decodable, Hashable {
    let headerText: String
    let descriptionText: String
}

struct Place: Decodable, Hashable {
    var name: String
    let stopId: String?
    let lat: Double
    let lon: Double
    let arrival: Date?
    let departure: Date?
    let scheduledArrival: Date?
    let scheduledDeparture: Date?
    let track: String?
    let scheduledTrack: String?
    let cancelled: Bool?
    let alerts: [Notice]?
    let modes: [String]?

    var platform: String { track ?? scheduledTrack ?? "" }
    var platformChanged: Bool {
        guard let track, let scheduledTrack else { return false }
        return track != scheduledTrack
    }
    var spot: Spot { Spot(name: name, lat: lat, lon: lon, stopId: stopId, modes: modes ?? []) }
}

struct Shape: Decodable, Hashable {
    let points: String
    let precision: Int

    var coordinates: [CLLocationCoordinate2D] {
        var result: [CLLocationCoordinate2D] = []
        let bytes = Array(points.utf8)
        let factor = pow(10.0, Double(precision))
        var i = 0, lat = 0, lon = 0
        func next() -> Int? {
            var value = 0, shift = 0
            while i < bytes.count {
                let b = Int(bytes[i]) - 63
                i += 1
                value |= (b & 0x1f) << shift
                shift += 5
                if b < 0x20 { return value & 1 == 1 ? ~(value >> 1) : value >> 1 }
                if shift > 55 { return nil }
            }
            return nil
        }
        while let a = next(), let b = next() {
            lat += a
            lon += b
            result.append(.init(latitude: Double(lat) / factor, longitude: Double(lon) / factor))
        }
        return result
    }
}

struct Leg: Decodable, Hashable {
    let mode: String
    var from: Place
    var to: Place
    let duration: Int
    let startTime: Date
    let endTime: Date
    let scheduledStartTime: Date
    let scheduledEndTime: Date
    let realTime: Bool
    let distance: Double?
    let headsign: String?
    let tripId: String?
    let displayName: String?
    let routeShortName: String?
    let cancelled: Bool?
    let intermediateStops: [Place]?
    let legGeometry: Shape
    let alerts: [Notice]?

    var isWalk: Bool { mode == "WALK" }
    var line: String { Vehicle.line(mode: mode, display: displayName, short: routeShortName) }
    var delay: Int { Int((startTime.timeIntervalSince(scheduledStartTime) / 60).rounded()) }
    var ride: Ride {
        Ride(id: tripId ?? line + "\(scheduledStartTime.timeIntervalSince1970)", tripId: tripId, mode: mode, line: line,
             headsign: headsign ?? "", planned: scheduledStartTime, actual: startTime, realTime: realTime,
             platform: from.platform, platformChanged: from.platformChanged, cancelled: cancelled ?? false, stop: from.spot)
    }
}

struct Itinerary: Decodable, Hashable {
    let duration: Int
    let startTime: Date
    let endTime: Date
    let transfers: Int
    var legs: [Leg]

    /// Stays the same when delays change.
    var key: String {
        legs.filter { !$0.isWalk }.map { ($0.tripId ?? $0.line) + "@\(Int($0.scheduledStartTime.timeIntervalSince1970))" }.joined(separator: "|")
    }
    var rides: [Leg] { legs.filter { !$0.isWalk } }
    var cancelled: Bool { rides.contains { $0.cancelled ?? false } }
}

struct PlanAnswer: Decodable {
    var itineraries: [Itinerary]
    let direct: [Itinerary]?
    let previousPageCursor: String?
    let nextPageCursor: String?
}

private struct StopTime: Decodable {
    let place: Place
    let mode: String
    let realTime: Bool
    let headsign: String?
    let tripId: String?
    let displayName: String?
    let routeShortName: String?
    let cancelled: Bool?
    let tripCancelled: Bool?
}
private struct BoardAnswer: Decodable { let stopTimes: [StopTime] }
private struct Match: Decodable {
    struct Area: Decodable { let name: String; let adminLevel: Double?; let `default`: Bool? }
    let type: String
    let name: String
    let id: String
    let lat: Double
    let lon: Double
    let street: String?
    let houseNumber: String?
    let areas: [Area]?
    let modes: [String]?
}

/// One train or bus leaving one stop.
struct Ride: Hashable, Identifiable {
    let id: String
    let tripId: String?
    let mode: String
    let line: String
    let headsign: String
    let planned: Date
    var actual: Date
    var realTime: Bool
    var platform: String
    var platformChanged: Bool
    var cancelled: Bool
    let stop: Spot
    var delay: Int { Int((actual.timeIntervalSince(planned) / 60).rounded()) }
}

enum Vehicle {
    static let buses: Set<String> = ["BUS", "COACH"]
    static let trains: Set<String> = ["RAIL", "HIGHSPEED_RAIL", "LONG_DISTANCE", "NIGHT_RAIL", "REGIONAL_FAST_RAIL", "REGIONAL_RAIL", "SUBURBAN"]
    /// Everything a Deutschlandticket normally covers.
    static let local = "TRAM,SUBWAY,FERRY,BUS,REGIONAL_FAST_RAIL,REGIONAL_RAIL,SUBURBAN,FUNICULAR"

    static func icon(_ mode: String) -> String {
        switch mode {
        case "WALK": return "figure.walk"
        case "BUS", "COACH": return "bus.fill"
        case "TRAM": return "tram.fill"
        case "SUBWAY", "METRO": return "tram.fill.tunnel"
        case "FERRY": return "ferry.fill"
        default: return "train.side.front.car"
        }
    }
    static func icon(_ modes: [String]) -> String {
        if let train = modes.first(where: trains.contains) { return icon(train) }
        if let other = modes.first(where: { !buses.contains($0) }) { return icon(other) }
        return "bus.fill"
    }
    static func line(mode: String, display: String?, short: String?) -> String {
        let name = [display, short].compactMap { $0 }.first { !$0.isEmpty } ?? mode.capitalized
        return buses.contains(mode) && name.first?.isNumber == true ? "Bus " + name : name
    }
}

// MARK: - Transitous

enum TransitError: LocalizedError {
    case offline, busy, server(Int), unreadable(String)
    var errorDescription: String? {
        switch self {
        case .offline: return "No internet connection."
        case .busy: return "The trip service is busy. Try again in a minute."
        case .server(let code): return "The trip service isn't answering properly (error \(code))."
        case .unreadable(let what): return "The trip service sent something the app couldn't read (\(what))."
        }
    }
}

/// Free community service for public transport: https://transitous.org
enum Transit {
    private static let host = "https://api.transitous.org/api/"
    private static let agent = "WahibTrains/2.1 (https://github.com/wahibkt1-png/train-app)"
    private static var version = "v6"

    static func plan(from: Spot, to: Spot, time: Date?, arrive: Bool, localOnly: Bool, cursor: String? = nil) async throws -> PlanAnswer {
        var query = [("fromPlace", from.query), ("toPlace", to.query), ("arriveBy", arrive ? "true" : "false"),
                     ("numItineraries", "5"), ("detailedLegs", "true"), ("language", "de")]
        if let time { query.append(("time", stamp.string(from: time))) }
        if localOnly { query.append(("transitModes", Vehicle.local)) }
        if let cursor { query.append(("pageCursor", cursor)) }
        var answer: PlanAnswer = try await versioned("plan", query)
        // For plain coordinates the service calls the ends START and END.
        answer.itineraries = answer.itineraries.map { trip in
            var trip = trip
            guard !trip.legs.isEmpty else { return trip }
            trip.legs[0].from.name = from.name
            trip.legs[trip.legs.count - 1].to.name = to.name
            return trip
        }.filter { !$0.rides.isEmpty }
        return answer
    }

    static func board(at stop: Spot, count: Int = 40) async throws -> [Ride] {
        var query = [("n", "\(count)"), ("language", "de")]
        if let id = stop.stopId { query.append(("stopId", id)) } else {
            query += [("center", stop.query), ("radius", "150")]
        }
        let answer: BoardAnswer = try await versioned("stoptimes", query)
        return answer.stopTimes.compactMap { item in
            guard let planned = item.place.scheduledDeparture ?? item.place.departure else { return nil }
            let line = Vehicle.line(mode: item.mode, display: item.displayName, short: item.routeShortName)
            return Ride(id: (item.tripId ?? line) + "\(planned.timeIntervalSince1970)", tripId: item.tripId, mode: item.mode, line: line,
                        headsign: item.headsign ?? "", planned: planned, actual: item.place.departure ?? planned, realTime: item.realTime,
                        platform: item.place.platform, platformChanged: item.place.platformChanged,
                        cancelled: (item.cancelled ?? false) || (item.tripCancelled ?? false), stop: item.place.spot)
        }.sorted { $0.actual < $1.actual }
    }

    static func run(_ tripId: String) async throws -> Itinerary {
        try await versioned("trip", [("tripId", tripId), ("language", "de")])
    }

    /// Stops around a point, one entry per name, nearest first.
    static func stops(around here: CLLocation, metres: Double = 1200) async throws -> [Spot] {
        let dLat = metres / 111_320
        let dLon = metres / (111_320 * max(0.2, cos(here.coordinate.latitude * .pi / 180)))
        let c = here.coordinate
        func pair(_ a: Double, _ b: Double) -> String { String(format: "%.6f,%.6f", locale: Locale(identifier: "en_US_POSIX"), a, b) }
        let places: [Place] = try await versioned("map/stops", [
            ("min", pair(c.latitude - dLat, c.longitude + dLon)), ("max", pair(c.latitude + dLat, c.longitude - dLon)), ("language", "de"),
        ])
        var byName: [String: Spot] = [:]
        for spot in places.map(\.spot).sorted(by: { $0.location.distance(from: here) < $1.location.distance(from: here) }) {
            if var known = byName[spot.name] {
                known.modes = Array(Set(known.modes + spot.modes)).sorted()
                byName[spot.name] = known
            } else { byName[spot.name] = spot }
        }
        return byName.values.sorted { $0.location.distance(from: here) < $1.location.distance(from: here) }
    }

    static func search(_ text: String, near: CLLocation?, stopsOnly: Bool) async throws -> [Spot] {
        var query = [("text", text), ("language", "de")]
        if let near { query += [("place", "\(near.coordinate.latitude),\(near.coordinate.longitude)"), ("placeBias", "2")] }
        if stopsOnly { query.append(("type", "STOP")) }
        let matches: [Match] = try await get("v1/geocode", query)
        return matches.map { m in
            let isStop = m.type == "STOP"
            let town = m.areas?.first { $0.default == true }?.name ?? ""
            let street = [m.street, m.houseNumber].compactMap { $0 }.joined(separator: " ")
            let name = m.type == "ADDRESS" && !street.isEmpty ? street : m.name
            return Spot(name: name, detail: town == name ? "" : town, lat: m.lat, lon: m.lon, stopId: isStop ? m.id : nil, modes: m.modes ?? [])
        }
    }

    // MARK: Requests

    private static func versioned<T: Decodable>(_ path: String, _ query: [(String, String)]) async throws -> T {
        do { return try await get("\(version)/\(path)", query) } catch TransitError.server(404) where version == "v6" {
            // The server may still run the release before; map/stops stayed on v1 there.
            let older = path == "map/stops" ? "v1" : "v5"
            let answer: T = try await get("\(older)/\(path)", query)
            if older == "v5" { version = "v5" }
            return answer
        } catch TransitError.server(404) where version == "v5" && path == "map/stops" {
            return try await get("v1/\(path)", query)
        }
    }

    private static func get<T: Decodable>(_ path: String, _ query: [(String, String)]) async throws -> T {
        var parts = URLComponents(string: host + path)!
        parts.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        var request = URLRequest(url: parts.url!, timeoutInterval: 25)
        request.setValue(agent, forHTTPHeaderField: "User-Agent")
        let data: Data, response: URLResponse
        do { (data, response) = try await URLSession.shared.data(for: request) } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw TransitError.offline
        }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 429 || code == 503 { throw TransitError.busy }
        guard code == 200 else { throw TransitError.server(code) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { d in
            let text = try d.singleValueContainer().decode(String.self)
            if let date = stamp.date(from: text) ?? precise.date(from: text) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: d.codingPath, debugDescription: text))
        }
        do { return try decoder.decode(T.self, from: data) } catch let error as DecodingError {
            throw TransitError.unreadable(path + ": " + describe(error))
        }
    }

    private static func describe(_ error: DecodingError) -> String {
        func at(_ c: DecodingError.Context) -> String { c.codingPath.last?.stringValue ?? "top" }
        switch error {
        case .keyNotFound(let key, _): return "missing " + key.stringValue
        case .typeMismatch(_, let c), .valueNotFound(_, let c), .dataCorrupted(let c): return "odd " + at(c)
        @unknown default: return "unknown"
        }
    }

    private static let stamp = ISO8601DateFormatter()
    private static let precise: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}
