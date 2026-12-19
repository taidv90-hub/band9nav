import Foundation

// Band 9 fork: destination search over Vietmap Autocomplete v4 and Place v4.
// Autocomplete returns labels and an opaque reference; Place v4 turns the chosen
// reference into coordinates. Both need the Services key (a TileMap key gets HTTP 423).

/// One Autocomplete v4 suggestion. `refID` is an opaque provider token: pass it back verbatim.
public struct PlaceSuggestion: Equatable, Identifiable, Sendable {
    public let refID: String
    public let name: String
    public let address: String
    public let display: String
    /// Distance from the request's focus point; nil when the request had no focus.
    public let distanceMeters: Double?

    public var id: String { refID }

    public init(refID: String, name: String, address: String, display: String, distanceMeters: Double? = nil) {
        self.refID = refID
        self.name = name
        self.address = address
        self.display = display
        self.distanceMeters = distanceMeters
    }
}

public struct ResolvedPlace: Equatable, Sendable {
    public let display: String
    public let coordinate: GeoPoint

    public init(display: String, coordinate: GeoPoint) {
        self.display = display
        self.coordinate = coordinate
    }
}

public struct VietmapPlaceClient: Sendable {
    public enum Error: Swift.Error, Equatable, Sendable {
        case invalidRequest, httpStatus(Int), invalidResponse
    }

    public static let minimumQueryLength = 2
    public static let maximumQueryLength = 200
    public static let maximumSuggestions = 10

    private let transport: any MapHTTPTransport

    public init(transport: any MapHTTPTransport) { self.transport = transport }

    public func suggestions(text: String, focus: GeoPoint?, serviceKey: String) async throws -> [PlaceSuggestion] {
        let request = try Self.autocompleteRequest(text: text, focus: focus, serviceKey: serviceKey)
        let response = try await transport.execute(request)
        // 401 has an empty body and 423 a plain-text one: never parse a non-200 reply.
        guard response.statusCode == 200 else { throw Error.httpStatus(response.statusCode) }
        let parsed = try Self.parseSuggestions(response.body)
        guard focus == nil else { return parsed }
        return parsed.map {
            PlaceSuggestion(refID: $0.refID, name: $0.name, address: $0.address, display: $0.display)
        }
    }

    public func place(refID: String, serviceKey: String) async throws -> ResolvedPlace {
        let request = try Self.placeRequest(refID: refID, serviceKey: serviceKey)
        let response = try await transport.execute(request)
        guard response.statusCode == 200 else { throw Error.httpStatus(response.statusCode) }
        return try Self.parsePlace(response.body)
    }

    public static func autocompleteRequest(text: String, focus: GeoPoint?, serviceKey: String) throws -> MapHTTPRequest {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= minimumQueryLength, query.count <= maximumQueryLength,
              focus.map({ $0.isValid }) ?? true else { throw Error.invalidRequest }
        let apiKey = try key(serviceKey)
        var items = [("apikey", apiKey), ("text", query)]
        if let focus { items.append(("focus", decimal(focus.latitude) + "," + decimal(focus.longitude))) }
        // 1 = the current two-level (province/ward) address format.
        items.append(("display_type", "1"))
        return try request("https://maps.vietmap.vn/api/autocomplete/v4", items, maximumResponseBytes: 256 * 1_024)
    }

    public static func placeRequest(refID: String, serviceKey: String) throws -> MapHTTPRequest {
        guard !refID.isEmpty, refID.utf8.count <= 4_096 else { throw Error.invalidRequest }
        let apiKey = try key(serviceKey)
        return try request(
            "https://maps.vietmap.vn/api/place/v4",
            [("apikey", apiKey), ("refid", refID)],
            maximumResponseBytes: 64 * 1_024
        )
    }

    public static func parseSuggestions(_ data: Data) throws -> [PlaceSuggestion] {
        struct Item: Decodable {
            let refID: String?
            let name: String
            let address: String
            let display: String
            let distance: Double?

            enum CodingKeys: String, CodingKey {
                case name, address, display, distance
                case refID = "ref_id"
            }

            // Only the reference is essential; a field of an unexpected type must not drop the whole list.
            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                refID = try? container.decode(String.self, forKey: .refID)
                name = (try? container.decode(String.self, forKey: .name)) ?? ""
                address = (try? container.decode(String.self, forKey: .address)) ?? ""
                display = (try? container.decode(String.self, forKey: .display)) ?? ""
                distance = try? container.decode(Double.self, forKey: .distance)
            }
        }
        guard data.count <= 256 * 1_024,
              let items = try? JSONDecoder().decode([Item].self, from: data) else { throw Error.invalidResponse }
        var result: [PlaceSuggestion] = []
        for item in items {
            guard let refID = item.refID, !refID.isEmpty else { continue }
            let name = tidy(item.name), address = tidy(item.address)
            let display = label(display: item.display, name: name, address: address)
            guard !display.isEmpty else { continue }
            var meters: Double?
            if let kilometers = item.distance, kilometers.isFinite, kilometers >= 0 { meters = kilometers * 1_000 }
            result.append(PlaceSuggestion(refID: refID, name: name, address: address, display: display, distanceMeters: meters))
            if result.count == maximumSuggestions { break }
        }
        return result
    }

    public static func parsePlace(_ data: Data) throws -> ResolvedPlace {
        struct Response: Decodable {
            let display: String
            let name: String
            let address: String
            let lat: Double
            let lng: Double

            enum CodingKeys: String, CodingKey { case display, name, address, lat, lng }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                display = (try? container.decode(String.self, forKey: .display)) ?? ""
                name = (try? container.decode(String.self, forKey: .name)) ?? ""
                address = (try? container.decode(String.self, forKey: .address)) ?? ""
                lat = try container.decode(Double.self, forKey: .lat)
                lng = try container.decode(Double.self, forKey: .lng)
            }
        }
        guard data.count <= 64 * 1_024,
              let response = try? JSONDecoder().decode(Response.self, from: data) else { throw Error.invalidResponse }
        let coordinate = GeoPoint(latitude: response.lat, longitude: response.lng)
        guard coordinate.isValid else { throw Error.invalidResponse }
        return ResolvedPlace(
            display: label(display: response.display, name: tidy(response.name), address: tidy(response.address)),
            coordinate: coordinate
        )
    }

    private static func key(_ serviceKey: String) throws -> String {
        let key = serviceKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.utf8.count <= 512 else { throw Error.invalidRequest }
        return key
    }

    /// Vietmap joins address parts with a bare comma; show them as "a, b, c".
    private static func tidy(_ value: String) -> String {
        value.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    private static func label(display: String, name: String, address: String) -> String {
        let text = tidy(display)
        if !text.isEmpty { return text }
        return [name, address].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    // RFC 3986 unreserved characters. Everything else is percent-encoded, so "+", "&", "=" or "%"
    // inside an opaque reference reach the provider unchanged on every Foundation implementation.
    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    private static func request(
        _ endpoint: String,
        _ items: [(String, String)],
        maximumResponseBytes: Int
    ) throws -> MapHTTPRequest {
        var parts: [String] = []
        for (name, value) in items {
            guard let encoded = value.addingPercentEncoding(withAllowedCharacters: unreserved) else {
                throw Error.invalidRequest
            }
            parts.append(name + "=" + encoded)
        }
        guard var components = URLComponents(string: endpoint) else { throw Error.invalidRequest }
        components.percentEncodedQuery = parts.joined(separator: "&")
        guard let url = components.url else { throw Error.invalidRequest }
        return MapHTTPRequest(
            method: "GET",
            url: url,
            headers: ["Accept": "application/json"],
            body: Data(),
            maximumResponseBytes: maximumResponseBytes
        )
    }

    private static func decimal(_ value: Double) -> String {
        var result = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), value)
        while result.last == "0" { result.removeLast() }
        if result.last == "." { result.removeLast() }
        return result
    }
}
