import Foundation
import MuralCore

struct TranslationHistoryFile {
    enum IntegrityError: Error { case duplicateID }
    static let limit = 200
    static let legacyKey = "translation.records.v1"
    let directory: URL

    private var file: URL { directory.appendingPathComponent("history-v1.json") }

    private func source(defaults: UserDefaults) throws -> (bytes: Data, legacy: Bool)? {
        do { return (try Data(contentsOf: file), false) }
        catch let error as CocoaError where [.fileReadNoSuchFile, .fileNoSuchFile].contains(error.code) {
            guard let legacy = defaults.object(forKey: Self.legacyKey) else { return nil }
            guard let bytes = legacy as? Data else { throw CocoaError(.fileReadCorruptFile) }
            return (bytes, true)
        }
    }

    func load(defaults: UserDefaults) throws -> [TranslationRecord] {
        guard let source = try source(defaults: defaults) else { return [] }
        let records = try decode(source.bytes)
        if source.legacy { try replace(with: records) }
        defaults.removeObject(forKey: Self.legacyKey)
        return records
    }

    struct Recovery: Decodable {
        let records: [TranslationRecord]
        let skipped: Int

        init(from decoder: Decoder) throws {
            var rows = try decoder.unkeyedContainer()
            var readable: [TranslationRecord] = []
            var skipped = 0
            while !rows.isAtEnd && rows.currentIndex < TranslationHistoryFile.limit {
                let row = try rows.superDecoder()
                do { readable.append(try TranslationRecord(from: row)) }
                catch is DecodingError { skipped += 1 }
            }
            self.records = readable
            self.skipped = skipped
        }
    }

    func recovery(defaults: UserDefaults) throws -> Recovery {
        guard let source = try source(defaults: defaults) else { throw CocoaError(.fileReadNoSuchFile) }
        return try JSONDecoder().decode(Recovery.self, from: source.bytes)
    }

    func replace(with records: [TranslationRecord]) throws {
        try validateIDs(records)
        let data = try JSONEncoder().encode(records)
        var isDirectory: ObjCBool = false
        if !FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory) || !isDirectory.boolValue {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.protectionKey: FileProtectionType.complete])
            var folder = directory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
        }
        try data.write(to: file, options: [.atomic, .completeFileProtection])
    }

    func erase(defaults: UserDefaults) throws {
        try replace(with: [])
        defaults.removeObject(forKey: Self.legacyKey)
    }

    private func decode(_ data: Data) throws -> [TranslationRecord] {
        let records = Array(try JSONDecoder().decode([TranslationRecord].self, from: data).prefix(Self.limit))
        try validateIDs(records)
        return records
    }

    private func validateIDs(_ records: [TranslationRecord]) throws {
        var seen = Set<UUID>()
        for record in records where !seen.insert(record.id).inserted { throw IntegrityError.duplicateID }
    }
}
