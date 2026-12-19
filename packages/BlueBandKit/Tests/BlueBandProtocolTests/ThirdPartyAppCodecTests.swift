import XCTest
@testable import BlueBandProtocol

final class ThirdPartyAppCodecTests: XCTestCase {
    private let identity = ThirdPartyAppIdentity(
        packageName: "demo",
        fingerprint: Data([0x01, 0x02, 0x03, 0x04])
    )

    func testDecodesStatusRequestWithPackageAndFingerprint() throws {
        let command = try BandCommand.decode(
            Data(testHex: "08141006b2010e2a0c0a0464656d6f120401020304")
        )

        XCTAssertEqual(try ThirdPartyAppCodec.decode(command), .statusRequest(identity))
    }

    func testDecodesWearMessageWithOpaqueContent() throws {
        let command = try BandCommand.decode(
            Data(testHex: "08141009b201164a140a0c0a0464656d6f120401020304120450494e47")
        )

        XCTAssertEqual(
            try ThirdPartyAppCodec.decode(command),
            .wearMessage(identity: identity, content: Data("PING".utf8))
        )
    }

    func testEncodesConnectedStatusExactly() {
        XCTAssertEqual(
            ThirdPartyAppCodec.status(identity: identity, connected: true).encode(),
            Data(testHex: "08141007b2011242100a0c0a0464656d6f1204010203041001")
        )
    }

    func testEncodesPhoneMessageExactly() {
        XCTAssertEqual(
            ThirdPartyAppCodec.phoneMessage(identity: identity, content: Data("PING".utf8)).encode(),
            Data(testHex: "08141008b201164a140a0c0a0464656d6f120401020304120450494e47")
        )
    }

    func testEncodesAppListRequestExactly() {
        XCTAssertEqual(ThirdPartyAppCodec.appListRequest.encode(), Data(testHex: "08141000"))
    }

    func testEncodesLaunchWithListedShaAndWearPackageExactly() {
        XCTAssertEqual(
            ThirdPartyAppCodec.launch(identity: identity).encode(),
            Data(testHex: "08141004b20116" + "3214" + "0a0c0a0464656d6f120401020304" + "120464656d6f")
        )
    }

    func testDecodesInstalledAppListWithShaAndNameAndSkipsEntriesWithoutSha() throws {
        // rpkList{ {id "demo", sha 01020304, unknown3 1, name "Demo"}, {id "other"} }
        let command = try BandCommand.decode(Data(testHex:
            "08141000b20121" + "0a1f" + "0a14" + "0a0464656d6f" + "120401020304" + "1801" + "2a0444656d6f"
            + "0a07" + "0a056f74686572"))

        XCTAssertEqual(
            try ThirdPartyAppCodec.decodeAppList(command),
            [ThirdPartyAppListEntry(identity: identity, name: "Demo")]
        )
    }

    func testEmptyAppListAnswerHasNoEntriesAndOtherSubtypesAreRejected() throws {
        XCTAssertEqual(try ThirdPartyAppCodec.decodeAppList(BandCommand(type: 20, subtype: 0)), [])
        XCTAssertThrowsError(try ThirdPartyAppCodec.decodeAppList(BandCommand(type: 20, subtype: 6)))
    }

    func testRejectsWrongTypeAndMalformedIdentity() throws {
        XCTAssertThrowsError(
            try ThirdPartyAppCodec.decode(BandCommand(type: 2, subtype: 6, bodyField: 22, body: Data()))
        )
        let emptyFingerprint = try BandCommand.decode(
            Data(testHex: "08141006b2010a2a080a0464656d6f1200")
        )
        XCTAssertThrowsError(try ThirdPartyAppCodec.decode(emptyFingerprint))
    }
}
