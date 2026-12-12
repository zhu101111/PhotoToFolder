import Foundation

struct ImportSyncRecord: Codable, Equatable {
    let fingerprintKey: String
    let assetLocalIdentifier: String
    let relativePath: String
    let fileSize: Int64
    let importedAt: Date
    var batchID: UUID? = nil
    var sourceFolder: String? = nil

    var folderName: String {
        if let sourceFolder { return sourceFolder }
        let marker = "::" + relativePath + "::"
        guard let range = fingerprintKey.range(of: marker, options: .backwards) else { return "未知文件夹" }
        return String(fingerprintKey[..<range.lowerBound])
    }
}

struct ImportSyncManifest: Codable, Equatable {
    static let currentVersion = 1

    var version: Int = ImportSyncManifest.currentVersion
    var updatedAt: Date = Date()
    var records: [String: ImportSyncRecord] = [:]

    static func fingerprintKey(
        rootFolderName: String,
        relativePath: String,
        fileSize: Int64,
        modificationDate: Date?
    ) -> String {
        let modSec = Int64((modificationDate?.timeIntervalSince1970 ?? 0).rounded())
        return "\(rootFolderName)::\(relativePath)::\(fileSize)::\(modSec)"
    }

    static func normalizedFileNameSizeKey(fileName: String, fileSize: Int64) -> String {
        let normalizedName = fileName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "\(normalizedName)::\(fileSize)"
    }

    func existingAssetIdentifier(
        forKey key: String,
        assetExists: (String) -> Bool
    ) -> String? {
        guard let record = records[key] else { return nil }
        return assetExists(record.assetLocalIdentifier) ? record.assetLocalIdentifier : nil
    }

    /// Builds a fast O(1) lookup set of `(lowercasedFileName::fileSize)` for records whose
    /// Apple Photos assets still exist, resilient to USB drive rename or FAT32/exFAT mtime drift.
    func activeNameSizeKeys(existingAssetIds: Set<String>) -> Set<String> {
        var result = Set<String>()
        result.reserveCapacity(records.count)
        for record in records.values where record.fileSize > 0 {
            guard existingAssetIds.contains(record.assetLocalIdentifier) else { continue }
            let fileName = (record.relativePath as NSString).lastPathComponent
            result.insert(Self.normalizedFileNameSizeKey(fileName: fileName, fileSize: record.fileSize))
        }
        return result
    }

    mutating func upsert(_ record: ImportSyncRecord) {
        // Keep earlier creations addressable even when incremental skip is off.
        if let old = records[record.fingerprintKey], old.assetLocalIdentifier != record.assetLocalIdentifier {
            records["history:" + UUID().uuidString] = old
        }
        records[record.fingerprintKey] = record
        updatedAt = Date()
    }
}

enum ImportSyncManifestStore {
    static let fileName = "import-sync-manifest.json"

    static func defaultStorageURL(fileManager: FileManager = .default) -> URL {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        let dir = appSupport.appendingPathComponent("PhotoToFolder", isDirectory: true)
        try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(fileName)
    }

    private static let journalLock = NSLock()

    // A short atomic journal closes the gap between full manifest checkpoints.
    static func stage(_ records: [ImportSyncRecord], at url: URL) throws {
        journalLock.lock()
        defer { journalLock.unlock() }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(records).write(to: url.appendingPathExtension("pending"), options: .atomic)
    }

    static func checkpoint(_ manifest: ImportSyncManifest, at url: URL) throws {
        journalLock.lock()
        defer { journalLock.unlock() }
        try save(manifest, to: url)
        let journal = url.appendingPathExtension("pending")
        do { try FileManager.default.removeItem(at: journal) }
        catch CocoaError.fileNoSuchFile {}
    }

    static func recoverPending(_ manifest: ImportSyncManifest, at url: URL) throws {
        if FileManager.default.fileExists(atPath: url.appendingPathExtension("pending").path) {
            try checkpoint(manifest, at: url)
        }
    }

    private static func readIfPresent<T: Decodable>(_ type: T.Type, at url: URL) throws -> T? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do { return try decoder.decode(type, from: Data(contentsOf: url)) }
        catch CocoaError.fileReadNoSuchFile { return nil }
        catch { throw ImportUndoError.unreadable }
    }

    static func checkedLoad(from url: URL? = nil) throws -> ImportSyncManifest {
        journalLock.lock()
        defer { journalLock.unlock() }
        let location = url ?? defaultStorageURL()
        var value = try readIfPresent(ImportSyncManifest.self, at: location) ?? ImportSyncManifest()
        guard value.version == ImportSyncManifest.currentVersion else { throw ImportUndoError.unreadable }
        if let pending = try readIfPresent([ImportSyncRecord].self, at: location.appendingPathExtension("pending")) {
            var known = Set(value.records.values.map(\.assetLocalIdentifier))
            for record in pending where known.insert(record.assetLocalIdentifier).inserted {
                value.upsert(record)
            }
        }
        return value
    }

    static func load(from url: URL? = nil, fileManager: FileManager = .default) -> ImportSyncManifest {
        (try? checkedLoad(from: url ?? defaultStorageURL(fileManager: fileManager))) ?? ImportSyncManifest()
    }

    static func save(
        _ manifest: ImportSyncManifest,
        to url: URL? = nil,
        fileManager: FileManager = .default
    ) throws {
        let fileURL = url ?? defaultStorageURL(fileManager: fileManager)
        let parent = fileURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: parent.path) {
            try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        var updated = manifest
        updated.updatedAt = Date()

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(updated)
        try data.write(to: fileURL, options: .atomic)
    }
}
