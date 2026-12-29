import Foundation
import Security

// MARK: - Models

struct Station: Codable, Identifiable, Hashable {
    let eva: String
    let name: String
    var id: String { eva }
}

struct Departure: Identifiable, Hashable {
    let id: String
    var line: String
    var destination: String
    var planned: Date
    var actual: Date
    var platform: String
    var platformChanged: Bool
    var cancelled: Bool

    var delayMinutes: Int { Int((actual.timeIntervalSince(planned) / 60).rounded()) }
}

enum DBError: LocalizedError {
    case noKey, badKey, tooMany, server(Int), unreadable

    var errorDescription: String? {
        switch self {
        case .noKey: return "Add your DB key in Settings to see live trains."
        case .badKey: return "DB didn't accept the key. Check it in Settings."
        case .tooMany: return "Too many requests to DB. Try again in a minute."
        case .server(let code): return "DB isn't answering properly right now (error \(code))."
        case .unreadable: return "DB sent something the app couldn't read."
        }
    }
}

// MARK: - Key storage

enum KeyStore {
    static func read(_ name: String) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: name,
            kSecReturnData as String: true,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    @discardableResult
    static func save(_ value: String, as name: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: name,
        ]
        SecItemDelete(query as CFDictionary)
        let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty { return true }
        var item = query
        item[kSecValueData as String] = Data(clean.utf8)
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}

// MARK: - DB Timetables API

/// Official Timetables API: planned stops per hour, plus a feed with all known changes.
struct DBTimetables {
    private let base = "https://apis.deutschebahn.com/db-api-marketplace/apis/timetables/v1"

    static var hasKey: Bool {
        !KeyStore.read("clientId").isEmpty && !KeyStore.read("apiKey").isEmpty
    }

    func stations(matching text: String) async throws -> [Station] {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.~")
        let name = text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
        let nodes = try await load("/station/\(name)")
        return nodes.filter { $0.name == "station" }.compactMap { node in
            guard let eva = node.attributes["eva"], let name = node.attributes["name"] else { return nil }
            return Station(eva: eva, name: name)
        }
    }

    func departures(at station: Station, now: Date = Date()) async throws -> [Departure] {
        // The hour before is needed for trains that are running late.
        var planned: [StopNode] = []
        var answered = false
        for offset in -1...2 {
            let hour = now.addingTimeInterval(Double(offset) * 3600)
            do {
                planned += Self.stops(in: try await load("/plan/\(station.eva)/\(Self.day.string(from: hour))/\(Self.hour.string(from: hour))"))
                answered = true
            } catch DBError.server(404) {
                continue // no trains planned in that hour
            }
        }
        guard answered else { return [] }

        let changeList = Self.stops(in: try await load("/fchg/\(station.eva)"))
        let changes = Dictionary(changeList.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })

        var seen = Set<String>()
        return planned.compactMap { stop -> Departure? in
            guard seen.insert(stop.id).inserted,
                  let dp = stop.departure,
                  let time = dp["pt"].flatMap(Self.stamp.date(from:)) else { return nil }
            let change = changes[stop.id]?.departure ?? [:]
            let path = change["cpth"] ?? dp["ppth"] ?? ""
            let plannedPlatform = dp["pp"] ?? ""
            let platform = change["cp"] ?? plannedPlatform
            return Departure(
                id: stop.id,
                line: Self.lineName(trip: stop.trip, line: dp["l"]),
                destination: path.split(separator: "|").last.map(String.init) ?? "",
                planned: time,
                actual: change["ct"].flatMap(Self.stamp.date(from:)) ?? time,
                platform: platform,
                platformChanged: platform != plannedPlatform,
                cancelled: change["cs"] == "c"
            )
        }
        .filter { $0.actual > now.addingTimeInterval(-30) && !$0.destination.isEmpty }
        .sorted { $0.actual < $1.actual }
    }

    // MARK: Helpers

    private func load(_ path: String) async throws -> [XMLNodeItem] {
        guard Self.hasKey else { throw DBError.noKey }
        guard let url = URL(string: base + path) else { throw DBError.unreadable }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue(KeyStore.read("clientId"), forHTTPHeaderField: "DB-Client-Id")
        request.setValue(KeyStore.read("apiKey"), forHTTPHeaderField: "DB-Api-Key")
        request.setValue("application/xml", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch code {
        case 200: break
        case 401, 403: throw DBError.badKey
        case 429: throw DBError.tooMany
        default: throw DBError.server(code)
        }
        return try FlatXML.parse(data)
    }

    private struct StopNode {
        let id: String
        var trip: [String: String] = [:]
        var departure: [String: String]?
    }

    private static func stops(in nodes: [XMLNodeItem]) -> [StopNode] {
        var result: [StopNode] = []
        for node in nodes {
            if node.name == "s", let id = node.attributes["id"] {
                result.append(StopNode(id: id))
            } else if node.parent == "s", !result.isEmpty {
                if node.name == "tl" { result[result.count - 1].trip = node.attributes }
                if node.name == "dp" { result[result.count - 1].departure = node.attributes }
            }
        }
        return result
    }

    private static func lineName(trip: [String: String], line: String?) -> String {
        let category = trip["c"] ?? ""
        guard let line, !line.isEmpty else { return category + " " + (trip["n"] ?? "") }
        return line.first?.isLetter == true ? line : category + line
    }

    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Europe/Berlin")
        f.dateFormat = format
        return f
    }
    private static let stamp = formatter("yyMMddHHmm")
    private static let day = formatter("yyMMdd")
    private static let hour = formatter("HH")
}

// MARK: - Small XML reader

struct XMLNodeItem {
    let name: String
    let parent: String?
    let attributes: [String: String]
}

final class FlatXML: NSObject, XMLParserDelegate {
    private var items: [XMLNodeItem] = []
    private var stack: [String] = []

    static func parse(_ data: Data) throws -> [XMLNodeItem] {
        let reader = FlatXML()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        guard parser.parse() else { throw DBError.unreadable }
        return reader.items
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String] = [:]) {
        items.append(XMLNodeItem(name: name, parent: stack.last, attributes: attributes))
        stack.append(name)
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        stack.removeLast()
    }
}
