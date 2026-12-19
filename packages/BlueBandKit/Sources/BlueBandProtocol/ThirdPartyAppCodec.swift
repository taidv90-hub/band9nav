import Foundation

public struct ThirdPartyAppIdentity: Equatable, Sendable {
    public let packageName: String
    public let fingerprint: Data

    public init(packageName: String, fingerprint: Data) {
        self.packageName = packageName
        self.fingerprint = fingerprint
    }
}

/// One entry of the Band's installed quick-app list (Gadgetbridge `Rpk.rpkList`, command 20/0).
/// `identity.fingerprint` is the entry's `sha`, which the Band also reports in 20/6.
public struct ThirdPartyAppListEntry: Equatable, Sendable {
    public let identity: ThirdPartyAppIdentity
    public let name: String?

    public init(identity: ThirdPartyAppIdentity, name: String?) {
        self.identity = identity
        self.name = name
    }
}

public enum ThirdPartyAppPacket: Equatable, Sendable {
    case statusRequest(ThirdPartyAppIdentity)
    case wearMessage(identity: ThirdPartyAppIdentity, content: Data)
}

public enum ThirdPartyAppCodec {
    public enum Error: Swift.Error, Equatable {
        case unexpectedCommand
        case missingField
        case invalidPackage
        case invalidFingerprint
    }

    public static func decode(_ command: BandCommand) throws -> ThirdPartyAppPacket {
        guard command.type == 20, command.bodyField == 22, let body = command.body else {
            throw Error.unexpectedCommand
        }
        let fields = try ProtoReader(data: body).allFields()
        switch command.subtype {
        case 6:
            guard let basicInfo = fields.firstBytes(field: 5) else { throw Error.missingField }
            return .statusRequest(try decodeIdentity(basicInfo))
        case 9:
            guard let rawMessage = fields.firstBytes(field: 9) else { throw Error.missingField }
            let message = try ProtoReader(data: rawMessage).allFields()
            guard let basicInfo = message.firstBytes(field: 1),
                  let content = message.firstBytes(field: 2) else {
                throw Error.missingField
            }
            return .wearMessage(identity: try decodeIdentity(basicInfo), content: content)
        default:
            throw Error.unexpectedCommand
        }
    }

    /// 20/0 with no body: asks the Band for its installed quick apps.
    public static let appListRequest = BandCommand(type: 20, subtype: 0)

    /// Decodes the 20/0 answer: `Rpk.rpkList(1)` holding repeated `RpkInfoList(1)` entries
    /// `{id(1), sha(2), name(5)}`. Entries without an id or sha are skipped.
    public static func decodeAppList(_ command: BandCommand) throws -> [ThirdPartyAppListEntry] {
        guard command.type == 20, command.subtype == 0 else { throw Error.unexpectedCommand }
        guard command.bodyField == 22, let body = command.body,
              let rawList = try ProtoReader(data: body).allFields().firstBytes(field: 1) else { return [] }
        var entries: [ThirdPartyAppListEntry] = []
        for case let .bytes(number, rawEntry) in try ProtoReader(data: rawList).allFields() where number == 1 {
            guard let identity = try? decodeIdentity(rawEntry) else { continue }
            let nameData = try ProtoReader(data: rawEntry).allFields().firstBytes(field: 5)
            let name = nameData.flatMap { String(data: $0, encoding: .utf8) }
            entries.append(ThirdPartyAppListEntry(identity: identity, name: name))
        }
        return entries
    }

    /// 20/4 `Rpk.rpkLaunch(6) = {app(1): {id, sha}, wearPackage(2): id}`: opens the quick app on
    /// the Band. The Band answers with 20/6 for the app, the same packet the app sends when the
    /// user opens it by hand. Layout from Gadgetbridge `XiaomiRpkService.buildLaunchCommand`.
    public static func launch(identity: ThirdPartyAppIdentity) -> BandCommand {
        var launch = ProtoWriter()
        launch.putBytes(field: 1, value: encodeIdentity(identity))
        launch.putString(field: 2, value: identity.packageName)

        var thirdPartyApp = ProtoWriter()
        thirdPartyApp.putBytes(field: 6, value: launch.data)
        return BandCommand(type: 20, subtype: 4, bodyField: 22, body: thirdPartyApp.data)
    }

    public static func status(identity: ThirdPartyAppIdentity, connected: Bool) -> BandCommand {
        var phoneStatus = ProtoWriter()
        phoneStatus.putBytes(field: 1, value: encodeIdentity(identity))
        phoneStatus.putVarint(field: 2, value: connected ? 1 : 2)

        var thirdPartyApp = ProtoWriter()
        thirdPartyApp.putBytes(field: 8, value: phoneStatus.data)
        return BandCommand(type: 20, subtype: 7, bodyField: 22, body: thirdPartyApp.data)
    }

    public static func phoneMessage(identity: ThirdPartyAppIdentity, content: Data) -> BandCommand {
        var message = ProtoWriter()
        message.putBytes(field: 1, value: encodeIdentity(identity))
        message.putBytes(field: 2, value: content)

        var thirdPartyApp = ProtoWriter()
        thirdPartyApp.putBytes(field: 9, value: message.data)
        return BandCommand(type: 20, subtype: 8, bodyField: 22, body: thirdPartyApp.data)
    }

    private static func encodeIdentity(_ identity: ThirdPartyAppIdentity) -> Data {
        var writer = ProtoWriter()
        writer.putString(field: 1, value: identity.packageName)
        writer.putBytes(field: 2, value: identity.fingerprint)
        return writer.data
    }

    private static func decodeIdentity(_ data: Data) throws -> ThirdPartyAppIdentity {
        let fields = try ProtoReader(data: data).allFields()
        guard let packageData = fields.firstBytes(field: 1),
              let packageName = String(data: packageData, encoding: .utf8),
              !packageName.isEmpty else {
            throw Error.invalidPackage
        }
        guard let fingerprint = fields.firstBytes(field: 2), !fingerprint.isEmpty else {
            throw Error.invalidFingerprint
        }
        return ThirdPartyAppIdentity(packageName: packageName, fingerprint: fingerprint)
    }
}
