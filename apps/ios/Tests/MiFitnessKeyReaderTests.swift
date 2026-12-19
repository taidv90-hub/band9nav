import Foundation
import XCTest
@testable import BlueBandMap

// Synthetic fixture, not a real AuthKey. It is assembled at run time ("0011…eeff") so
// secret scanners do not mistake a literal for a credential.
final class MiFitnessKeyReaderTests: XCTestCase {
    private let fixtureHex = (0..<16).map { String(format: "%02x", $0 * 17) }.joined()

    func testParsesKeyedArchiveOfDeviceDictionaries() throws {
        let devices: NSArray = [
            ["name": "Xiaomi Smart Band 9 1A2B", "mac": "AA:BB:CC:DD:1A:2B", "encryptKey": fixtureHex] as NSDictionary
        ]
        let blob = try NSKeyedArchiver.archivedData(withRootObject: devices, requiringSecureCoding: false)

        let keys = MiFitnessKeyReader.parseRegisterList(blob)

        XCTAssertEqual(keys.count, 1)
        XCTAssertEqual(keys.first?.hex, fixtureHex)
        XCTAssertEqual(keys.first?.name, "Xiaomi Smart Band 9 1A2B")
        XCTAssertEqual(keys.first?.mac, "AA:BB:CC:DD:1A:2B")
    }

    func testParsesJSONAndNormalizesUppercaseKeyAndFieldSpelling() throws {
        let json = #"{"list":[{"deviceName":"Band","detail":{"encrypt_key":"\#(fixtureHex.uppercased())"}}]}"#

        let keys = MiFitnessKeyReader.parseRegisterList(Data(json.utf8))

        XCTAssertEqual(keys.map(\.hex), [fixtureHex])
    }

    func testRejectsMalformedKeysAndGarbage() {
        let short = #"{"encryptKey":"0011"}"#
        let malformed = "zz" + fixtureHex.dropFirst(2)
        let nonHex = #"{"encryptKey":"\#(malformed)"}"#

        XCTAssertTrue(MiFitnessKeyReader.parseRegisterList(Data(short.utf8)).isEmpty)
        XCTAssertTrue(MiFitnessKeyReader.parseRegisterList(Data(nonHex.utf8)).isEmpty)
        XCTAssertTrue(MiFitnessKeyReader.parseRegisterList(Data([0x00, 0x01, 0x02])).isEmpty)
        XCTAssertTrue(MiFitnessKeyReader.parseRegisterList(Data()).isEmpty)
    }

    func testMaskedLabelNeverContainsTheFullKey() {
        let key = MiFitnessBandKey(name: "Band", mac: nil, hex: fixtureHex)

        XCTAssertFalse(key.label.contains(fixtureHex))
        XCTAssertTrue(key.label.hasSuffix("eeff"))
    }

    func testFolderWithoutManifestReportsNoManifest() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        XCTAssertThrowsError(try MiFitnessKeyReader.load(from: folder)) { error in
            XCTAssertEqual(error as? MiFitnessKeyReader.Failure, .noManifest)
        }
    }
}
