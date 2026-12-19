import XCTest
@testable import BlueBandMapCore

// Band 9 fork: place search over Vietmap Autocomplete v4 and Place v4.
// Every payload below is a hand-written fixture in the documented shape, not a provider capture.
final class VietmapPlaceSearchTests: XCTestCase {
    func testBuildsBoundedAutocompleteV4RequestWithFocusAndNewAddressFormat() throws {
        let request = try VietmapPlaceClient.autocompleteRequest(
            text: "  197 tran phu ",
            focus: GeoPoint(latitude: 10.759157, longitude: 106.675859),
            serviceKey: " key-1\n"
        )

        XCTAssertEqual(request.method, "GET")
        XCTAssertEqual(request.headers["Accept"], "application/json")
        XCTAssertTrue(request.body.isEmpty)
        XCTAssertEqual(request.maximumResponseBytes, 256 * 1_024)
        XCTAssertEqual(
            request.url.absoluteString,
            "https://maps.vietmap.vn/api/autocomplete/v4?apikey=key-1&text=197%20tran%20phu" +
                "&focus=10.759157%2C106.675859&display_type=1"
        )
    }

    func testAutocompleteRequestSurvivesVietnameseTextAndOmitsUnknownFocus() throws {
        let request = try VietmapPlaceClient.autocompleteRequest(
            text: "chợ Bến Thành & quận 1", focus: nil, serviceKey: "key-1"
        )

        let components = try XCTUnwrap(URLComponents(url: request.url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.host, "maps.vietmap.vn")
        XCTAssertEqual(components.path, "/api/autocomplete/v4")
        let query = try XCTUnwrap(components.queryItems)
        XCTAssertEqual(query.map(\.name), ["apikey", "text", "display_type"])
        XCTAssertEqual(query.first { $0.name == "text" }?.value, "chợ Bến Thành & quận 1")
        XCTAssertFalse(query.contains { $0.name == "focus" })
    }

    func testAutocompleteRejectsShortTextMissingKeyAndInvalidFocus() {
        let focus = GeoPoint(latitude: 10, longitude: 106)
        XCTAssertThrowsError(try VietmapPlaceClient.autocompleteRequest(text: " a ", focus: focus, serviceKey: "key")) {
            XCTAssertEqual($0 as? VietmapPlaceClient.Error, .invalidRequest)
        }
        XCTAssertThrowsError(try VietmapPlaceClient.autocompleteRequest(text: "cho", focus: focus, serviceKey: "  "))
        XCTAssertThrowsError(try VietmapPlaceClient.autocompleteRequest(
            text: String(repeating: "a", count: 201), focus: focus, serviceKey: "key"))
        XCTAssertThrowsError(try VietmapPlaceClient.autocompleteRequest(
            text: "cho", focus: GeoPoint(latitude: 91, longitude: 106), serviceKey: "key"))
    }

    func testParsesSuggestionsTidiesLabelsAndConvertsKilometers() throws {
        let body = Data(#"""
        [{"ref_id":"auto:AAA","distance":0.0691,"address":"Phường Chợ Quán,Thành Phố Hồ Chí Minh",
          "name":"197 Trần Phú","display":"197 Trần Phú Phường Chợ Quán,Thành Phố Hồ Chí Minh",
          "boundaries":[{"type":2,"id":18700,"name":"Chợ Quán","prefix":"Phường"}],
          "categories":[],"entry_points":[],"data_old":null,"data_new":null},
         {"ref_id":"auto:BBB","address":"","name":"Chợ Bến Thành","display":""},
         {"distance":1.5,"name":"Thiếu mã tham chiếu","display":"Thiếu mã tham chiếu"},
         {"ref_id":"auto:CCC","name":"","address":"","display":""}]
        """#.utf8)

        let suggestions = try VietmapPlaceClient.parseSuggestions(body)

        XCTAssertEqual(suggestions.map(\.refID), ["auto:AAA", "auto:BBB"])
        XCTAssertEqual(suggestions[0].name, "197 Trần Phú")
        XCTAssertEqual(suggestions[0].address, "Phường Chợ Quán, Thành Phố Hồ Chí Minh")
        XCTAssertEqual(suggestions[0].display, "197 Trần Phú Phường Chợ Quán, Thành Phố Hồ Chí Minh")
        XCTAssertEqual(try XCTUnwrap(suggestions[0].distanceMeters), 69.1, accuracy: 0.01)
        XCTAssertEqual(suggestions[0].id, "auto:AAA")
        XCTAssertEqual(suggestions[1].display, "Chợ Bến Thành", "fall back to the name when the label is empty")
        XCTAssertNil(suggestions[1].distanceMeters)
    }

    func testSuggestionListIsBoundedAndToleratesUnexpectedFieldTypes() throws {
        let many = (0..<14).map { #"{"ref_id":"auto:\#($0)","name":"Điểm \#($0)","distance":"gần","address":7}"# }
        let body = Data(("[" + many.joined(separator: ",") + "]").utf8)

        let suggestions = try VietmapPlaceClient.parseSuggestions(body)

        XCTAssertEqual(suggestions.count, 10)
        XCTAssertEqual(suggestions.first?.display, "Điểm 0")
        XCTAssertEqual(suggestions.first?.address, "")
        XCTAssertNil(suggestions.first?.distanceMeters)
    }

    func testEmptyArrayMeansNoMatchAndOtherShapesAreRejected() throws {
        XCTAssertEqual(try VietmapPlaceClient.parseSuggestions(Data("[]".utf8)), [])
        for invalid in [#"{"code":"ERROR"}"#, "Your request is limited", "", "null"] {
            XCTAssertThrowsError(try VietmapPlaceClient.parseSuggestions(Data(invalid.utf8)), invalid) {
                XCTAssertEqual($0 as? VietmapPlaceClient.Error, .invalidResponse)
            }
        }
    }

    func testPlaceRequestKeepsTheOpaqueReferenceVerbatim() throws {
        let reference = "auto:Ab+/9= x&y%z"
        let request = try VietmapPlaceClient.placeRequest(refID: reference, serviceKey: "key-1")

        XCTAssertEqual(request.method, "GET")
        XCTAssertEqual(request.maximumResponseBytes, 64 * 1_024)
        XCTAssertEqual(
            request.url.absoluteString,
            "https://maps.vietmap.vn/api/place/v4?apikey=key-1&refid=auto%3AAb%2B%2F9%3D%20x%26y%25z"
        )
        let query = try XCTUnwrap(URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(query.map(\.name), ["apikey", "refid"])
        XCTAssertEqual(query.last?.value, reference)
    }

    func testPlaceRequestRejectsEmptyReferenceAndMissingKey() {
        XCTAssertThrowsError(try VietmapPlaceClient.placeRequest(refID: "", serviceKey: "key"))
        XCTAssertThrowsError(try VietmapPlaceClient.placeRequest(refID: "auto:AAA", serviceKey: ""))
        XCTAssertThrowsError(try VietmapPlaceClient.placeRequest(
            refID: String(repeating: "a", count: 4_097), serviceKey: "key"))
    }

    func testParsesPlaceV4CoordinatesAndLabel() throws {
        let body = Data(#"""
        {"display":"197 Đường Trần Phú,Phường Chợ Quán,Thành Phố Hồ Chí Minh","name":"","hs_num":"197",
         "street":"Đường Trần Phú","address":"197 Đường Trần Phú","city_id":12,"city":"Thành Phố Hồ Chí Minh",
         "district_id":0,"district":"","ward_id":18700,"ward":"Phường Chợ Quán","lat":10.759223,"lng":106.675903}
        """#.utf8)

        let place = try VietmapPlaceClient.parsePlace(body)

        XCTAssertEqual(place.display, "197 Đường Trần Phú, Phường Chợ Quán, Thành Phố Hồ Chí Minh")
        XCTAssertEqual(place.coordinate, GeoPoint(latitude: 10.759223, longitude: 106.675903))
    }

    func testPlaceWithoutLabelFallsBackToNameAndAddress() throws {
        let named = Data(#"{"display":"","name":"Chợ Bến Thành","address":"Đường Lê Lợi","lat":10.7725,"lng":106.698}"#.utf8)
        let bare = Data(#"{"lat":10.5,"lng":106.5}"#.utf8)

        XCTAssertEqual(try VietmapPlaceClient.parsePlace(named).display, "Chợ Bến Thành, Đường Lê Lợi")
        XCTAssertEqual(try VietmapPlaceClient.parsePlace(bare).display, "")
        XCTAssertEqual(try VietmapPlaceClient.parsePlace(bare).coordinate, GeoPoint(latitude: 10.5, longitude: 106.5))
    }

    func testPlaceRejectsMissingOrImpossibleCoordinates() {
        for invalid in [#"{"display":"x","lat":10.5}"#, #"{"display":"x","lat":95,"lng":106}"#,
                        #"{"display":"x","lat":"10.5","lng":"106.5"}"#, "[]", "Your request is limited"] {
            XCTAssertThrowsError(try VietmapPlaceClient.parsePlace(Data(invalid.utf8)), invalid) {
                XCTAssertEqual($0 as? VietmapPlaceClient.Error, .invalidResponse)
            }
        }
    }

    func testSuggestionsUseAutocompleteV4AndHideDistanceWithoutFocus() async throws {
        let transport = PlaceFixtureTransport(statusCode: 200, body:
            #"[{"ref_id":"auto:AAA","distance":2.5,"name":"Chợ Bến Thành","display":"Chợ Bến Thành","address":""}]"#)
        let client = VietmapPlaceClient(transport: transport)

        let biased = try await client.suggestions(
            text: "cho ben thanh", focus: GeoPoint(latitude: 10.77, longitude: 106.69), serviceKey: "key-1")
        let unbiased = try await client.suggestions(text: "cho ben thanh", focus: nil, serviceKey: "key-1")

        XCTAssertEqual(try XCTUnwrap(biased.first?.distanceMeters), 2_500, accuracy: 0.01)
        XCTAssertNil(unbiased.first?.distanceMeters, "a distance without a focus point is not a distance from the user")
        let requests = await transport.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests.first?.url.path, "/api/autocomplete/v4")
    }

    func testProviderStatusIsReportedBeforeAnyBodyIsParsed() async {
        for status in [401, 423, 429, 500] {
            let client = VietmapPlaceClient(transport: PlaceFixtureTransport(statusCode: status, body: "Your request is limited"))
            do {
                _ = try await client.suggestions(text: "cho ben thanh", focus: nil, serviceKey: "key-1")
                XCTFail("status \(status) must not parse as suggestions")
            } catch {
                XCTAssertEqual(error as? VietmapPlaceClient.Error, .httpStatus(status))
            }
            do {
                _ = try await client.place(refID: "auto:AAA", serviceKey: "key-1")
                XCTFail("status \(status) must not parse as a place")
            } catch {
                XCTAssertEqual(error as? VietmapPlaceClient.Error, .httpStatus(status))
            }
        }
    }

    func testPlaceLookupUsesPlaceV4AndReturnsCoordinates() async throws {
        let transport = PlaceFixtureTransport(statusCode: 200, body:
            #"{"display":"Chợ Bến Thành,Phường Bến Thành","name":"Chợ Bến Thành","lat":10.7725,"lng":106.698}"#)

        let place = try await VietmapPlaceClient(transport: transport).place(refID: "auto:AAA", serviceKey: "key-1")

        XCTAssertEqual(place.display, "Chợ Bến Thành, Phường Bến Thành")
        XCTAssertEqual(place.coordinate, GeoPoint(latitude: 10.7725, longitude: 106.698))
        let requests = await transport.requests
        XCTAssertEqual(requests.map(\.url.path), ["/api/place/v4"])
    }
}

private actor PlaceFixtureTransport: MapHTTPTransport {
    private(set) var requests: [MapHTTPRequest] = []
    private let statusCode: Int
    private let body: String

    init(statusCode: Int, body: String) {
        self.statusCode = statusCode
        self.body = body
    }

    func execute(_ request: MapHTTPRequest) async throws -> MapHTTPResponse {
        requests.append(request)
        return MapHTTPResponse(statusCode: statusCode, headers: ["Content-Type": "application/json"], body: Data(body.utf8))
    }
}
