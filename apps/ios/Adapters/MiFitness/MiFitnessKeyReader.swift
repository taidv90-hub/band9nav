// Band 9 fork addition (not part of upstream blueband-map).
// The manifest/keyed-archive reading approach is adapted from Freeband
// (https://github.com/cobanov/freeband, MIT License, Copyright (c) 2026 Mert Cobanov).
// See THIRD_PARTY_NOTICES.md.

import Foundation
import SQLite3

/// One device entry from Mi Fitness's `VirtualDevice_registerList` cache.
struct MiFitnessBandKey: Equatable, Identifiable, Sendable {
    let name: String
    let mac: String?
    let hex: String

    var id: String { hex }

    /// Never shows the key itself, only its last four characters.
    var masked: String { String(repeating: "•", count: 8) + String(hex.suffix(4)) }

    var label: String {
        let title = name.isEmpty ? "Thiết bị không tên" : name
        return "\(title) · \(masked)"
    }
}

enum MiFitnessKeyReader {
    enum Failure: Swift.Error, Equatable {
        case noManifest
        case unreadable
        case noKeys(String)
    }

    /// Accepts the Mi Fitness folder (or any folder above the manifest, or the manifest itself)
    /// and returns every device key found in the `registerList_*` entries.
    static func load(from url: URL) throws -> [MiFitnessBandKey] {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let fileManager = FileManager.default
        var manifests: [URL] = []
        var isDirectory: ObjCBool = false
        _ = fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory)
        if isDirectory.boolValue {
            if let walker = fileManager.enumerator(at: url, includingPropertiesForKeys: nil) {
                for case let file as URL in walker {
                    if file.lastPathComponent == "manifest.sqlite",
                       file.deletingLastPathComponent().lastPathComponent == "VirtualDevice_registerList" {
                        manifests.append(file)
                    }
                }
            }
        } else if url.lastPathComponent == "manifest.sqlite" {
            manifests = [url]
        }
        guard !manifests.isEmpty else { throw Failure.noManifest }

        var keys: [MiFitnessBandKey] = []
        var diagnostics: [String] = []
        for manifest in manifests {
            let result = try readManifest(manifest)
            diagnostics.append(result.notes)
            for key in result.keys where !keys.contains(where: { $0.hex == key.hex }) {
                keys.append(key)
            }
        }
        guard !keys.isEmpty else {
            throw Failure.noKeys("\(manifests.count) manifest; " + diagnostics.joined(separator: " | "))
        }
        return keys
    }

    /// The manifest is a YYKVStorage cache: a value sits in `inline_data`, or, when it is large,
    /// in `data/<filename>` next to manifest.sqlite. The database is copied together with its
    /// WAL files to a temporary folder before it is opened, so Mi Fitness's copy is never
    /// modified. Diagnostics never contain key material.
    private static func readManifest(_ manifest: URL) throws -> (keys: [MiFitnessBandKey], notes: String) {
        let fileManager = FileManager.default
        let work = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try fileManager.createDirectory(at: work, withIntermediateDirectories: true)
        } catch { throw Failure.unreadable }
        defer { try? fileManager.removeItem(at: work) }

        for suffix in ["", "-wal", "-shm"] {
            let source = URL(fileURLWithPath: manifest.path + suffix)
            guard fileManager.fileExists(atPath: source.path) else { continue }
            do {
                try fileManager.copyItem(at: source, to: work.appendingPathComponent("manifest.sqlite" + suffix))
            } catch {
                if suffix.isEmpty { throw Failure.unreadable }
            }
        }

        var database: OpaquePointer?
        guard sqlite3_open(work.appendingPathComponent("manifest.sqlite").path, &database) == SQLITE_OK else {
            sqlite3_close(database)
            throw Failure.unreadable
        }
        defer { sqlite3_close(database) }

        let entries = try rows(
            database,
            "select key, inline_data, filename from manifest where key like 'registerList%'"
        )
        guard !entries.isEmpty else { return ([], "no registerList entry") }

        var keys: [MiFitnessBandKey] = []
        var notes: [String] = []
        for entry in entries {
            let name = entry[0] as? String ?? "?"
            var blob = entry[1] as? Data ?? Data()
            var source = "inline \(blob.count)B"
            if blob.isEmpty, let file = entry[2] as? String, !file.isEmpty {
                let path = manifest.deletingLastPathComponent()
                    .appendingPathComponent("data").appendingPathComponent(file)
                blob = (try? Data(contentsOf: path)) ?? Data()
                source = "data file \(blob.count)B"
            }
            let found = parseRegisterList(blob)
            keys.append(contentsOf: found)
            notes.append("\(name): \(source), keys=\(found.count)")
        }
        return (keys, notes.joined(separator: "; "))
    }

    private static func rows(_ database: OpaquePointer?, _ sql: String) throws -> [[Any?]] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
            throw Failure.unreadable
        }
        defer { sqlite3_finalize(statement) }
        var output: [[Any?]] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            var row: [Any?] = []
            for column in 0..<sqlite3_column_count(statement) {
                switch sqlite3_column_type(statement, column) {
                case SQLITE_TEXT:
                    if let text = sqlite3_column_text(statement, column) {
                        row.append(String(cString: text))
                    } else {
                        row.append(nil)
                    }
                case SQLITE_BLOB:
                    if let bytes = sqlite3_column_blob(statement, column) {
                        row.append(Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, column))))
                    } else {
                        row.append(Data())
                    }
                default:
                    row.append(nil)
                }
            }
            output.append(row)
        }
        return output
    }

    /// Finds device dictionaries with an `encryptKey` in a keyed archive (custom class objects or
    /// NSDictionary), a plain property list, or JSON.
    static func parseRegisterList(_ blob: Data) -> [MiFitnessBandKey] {
        guard !blob.isEmpty else { return [] }
        let plist: Any? = try? PropertyListSerialization.propertyList(from: blob, options: [], format: nil)
        let json: Any? = try? JSONSerialization.jsonObject(with: blob, options: [])
        guard let root = json ?? plist else { return [] }

        let objects = (root as? [String: Any])?["$objects"] as? [Any]

        func deref(_ value: Any?) -> Any? {
            guard let value else { return nil }
            if let objects, let index = uidIndex(value) {
                guard index < objects.count else { return nil }
                if let marker = objects[index] as? String, marker == "$null" { return nil }
                return objects[index]
            }
            return value
        }

        func text(_ value: Any?) -> String? {
            guard let resolved = deref(value) else { return nil }
            if let string = resolved as? String { return string }
            if let data = resolved as? Data { return data.map { String(format: "%02x", $0) }.joined() }
            if let wrapped = resolved as? [String: Any] {
                return text(wrapped["NS.string"]) ?? text(wrapped["NS.bytes"]) ?? text(wrapped["NS.data"])
            }
            return nil
        }

        var dictionaries: [[String: Any]] = []
        if let objects {
            for element in objects {
                guard let object = element as? [String: Any] else { continue }
                if let names = object["NS.keys"] as? [Any], let values = object["NS.objects"] as? [Any] {
                    var dictionary: [String: Any] = [:]
                    for (name, value) in zip(names, values) {
                        if let name = text(name) { dictionary[name] = value }
                    }
                    dictionaries.append(dictionary)
                } else {
                    dictionaries.append(object)
                }
            }
        } else {
            var pending: [Any] = [root]
            while let node = pending.popLast() {
                if let dictionary = node as? [String: Any] {
                    dictionaries.append(dictionary)
                    pending.append(contentsOf: dictionary.values)
                } else if let list = node as? [Any] {
                    pending.append(contentsOf: list)
                }
            }
        }

        var keys: [MiFitnessBandKey] = []
        for dictionary in dictionaries {
            guard let field = dictionary.keys.first(where: {
                $0.lowercased().replacingOccurrences(of: "_", with: "") == "encryptkey"
            }) else { continue }
            guard var hex = text(dictionary[field])?.lowercased() else { continue }
            if hex.hasPrefix("0x") { hex.removeFirst(2) }
            guard hex.count == 32, hex.allSatisfy({ $0.isHexDigit }) else { continue }
            let name = text(dictionary["name"]) ?? text(dictionary["deviceName"]) ?? ""
            let mac = text(dictionary["mac"]) ?? text(dictionary["randomMac"]) ?? text(dictionary["bleMac"])
            if !keys.contains(where: { $0.hex == hex }) {
                keys.append(MiFitnessBandKey(name: name, mac: mac, hex: hex))
            }
        }
        return keys
    }

    /// NSKeyedArchiver references are CFKeyedArchiverUID values, which Swift only exposes
    /// through their description: "<CFKeyedArchiverUID 0x…>{value = 12}".
    private static func uidIndex(_ value: Any) -> Int? {
        if value is String || value is Data || value is NSNumber || value is [Any] || value is [String: Any] {
            return nil
        }
        let description = String(describing: value)
        guard description.contains("CFKeyedArchiverUID"),
              let range = description.range(of: #"value = (\d+)"#, options: .regularExpression) else { return nil }
        return Int(description[range].dropFirst("value = ".count))
    }
}
