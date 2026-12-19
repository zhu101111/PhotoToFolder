import Foundation

struct SyncRecord: Codable, Equatable {
    let albumId: String
    let assetId: String
    let resourceTag: String
    let relativePath: String
    let fileSize: Int64
    let exportedAt: Date
}

struct SyncManifest: Codable, Equatable {
    static let currentVersion = 2
    static let fileName = ".photo-folder-sync.json"
    static let backupFileName = ".photo-folder-sync.json.bak"
    static let walFileName = ".photo-folder-sync.jsonl"

    var version: Int = SyncManifest.currentVersion
    var updatedAt: Date = Date()
    var records: [String: SyncRecord] = [:]
    var albumFolderNames: [String: String] = [:]

    enum CodingKeys: String, CodingKey {
        case version
        case updatedAt
        case records
        case albumFolderNames
    }

    init(
        version: Int = SyncManifest.currentVersion,
        updatedAt: Date = Date(),
        records: [String: SyncRecord] = [:],
        albumFolderNames: [String: String] = [:]
    ) {
        self.version = version
        self.updatedAt = updatedAt
        self.records = records
        self.albumFolderNames = albumFolderNames
    }

    // Backwards-compatible decoding for v1 manifests without albumFolderNames.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        self.updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        self.records = try container.decodeIfPresent([String: SyncRecord].self, forKey: .records) ?? [:]
        self.albumFolderNames = try container.decodeIfPresent([String: String].self, forKey: .albumFolderNames) ?? [:]
    }

    static func recordKey(scopeId: String, assetId: String, resourceTag: String) -> String {
        "\(scopeId)::\(assetId)::\(resourceTag)"
    }

    static func recordKey(albumId: String, assetId: String, resourceTag: String) -> String {
        recordKey(scopeId: albumId, assetId: assetId, resourceTag: resourceTag)
    }

    func existingValidFileURL(
        forKey key: String,
        in rootURL: URL,
        fileManager: FileManager = .default
    ) -> URL? {
        guard let record = records[key] else { return nil }
        return validFileURL(for: record, in: rootURL, fileManager: fileManager)
    }

    /// Looks up an existing valid exported file for `(assetId, resourceTag)` even when previously
    /// exported under a different scope (e.g. "最近保存" / "自选导出" / another album or layout mode).
    func existingValidFileURL(
        matchingAssetId assetId: String,
        resourceTag: String,
        preferredRelativeFolder: String,
        allowAnyFolder: Bool,
        in rootURL: URL,
        fileManager: FileManager = .default
    ) -> SyncRecord? {
        let normalizedPreferred = preferredRelativeFolder
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .lowercased()
        var fallbackMatch: SyncRecord?

        for record in records.values where record.assetId == assetId && record.resourceTag == resourceTag {
            guard validFileURL(for: record, in: rootURL, fileManager: fileManager) != nil else {
                continue
            }
            let recordFolder = Self.parentRelativeFolder(of: record.relativePath).lowercased()
            if recordFolder == normalizedPreferred {
                return record
            }
            if allowAnyFolder && fallbackMatch == nil {
                fallbackMatch = record
            }
        }
        return fallbackMatch
    }

    private func validFileURL(
        for record: SyncRecord,
        in rootURL: URL,
        fileManager: FileManager
    ) -> URL? {
        let fileURL = rootURL.appendingPathComponent(record.relativePath)
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: fileURL.path, isDirectory: &isDir), !isDir.boolValue else {
            return nil
        }
        if let attrs = try? fileManager.attributesOfItem(atPath: fileURL.path),
           let size = attrs[.size] as? NSNumber,
           size.int64Value > 0 {
            return fileURL
        }
        return nil
    }

    private static func parentRelativeFolder(of relativePath: String) -> String {
        let trimmed = relativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let slashIndex = trimmed.lastIndex(of: "/") else { return "" }
        return String(trimmed[..<slashIndex])
    }

    mutating func upsert(_ record: SyncRecord) {
        let key = Self.recordKey(
            albumId: record.albumId,
            assetId: record.assetId,
            resourceTag: record.resourceTag
        )
        records[key] = record
        updatedAt = Date()
    }
}

private struct WALEntry: Codable {
    let record: SyncRecord
    let folderMappingAlbumId: String?
    let folderMappingName: String?
}

enum SyncManifestStore {
    static func manifestURL(in rootURL: URL) -> URL {
        rootURL.appendingPathComponent(SyncManifest.fileName)
    }

    static func backupURL(in rootURL: URL) -> URL {
        rootURL.appendingPathComponent(SyncManifest.backupFileName)
    }

    static func walURL(in rootURL: URL) -> URL {
        rootURL.appendingPathComponent(SyncManifest.walFileName)
    }

    static func load(from rootURL: URL, fileManager: FileManager = .default) -> SyncManifest {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        var manifest = decodeManifest(at: manifestURL(in: rootURL), decoder: decoder, fileManager: fileManager)
            ?? decodeManifest(at: backupURL(in: rootURL), decoder: decoder, fileManager: fileManager)
            ?? SyncManifest()

        // Replay per-file WAL entries so files written right before a crash are never re-exported.
        let walFile = walURL(in: rootURL)
        if fileManager.fileExists(atPath: walFile.path),
           let walData = try? Data(contentsOf: walFile),
           let content = String(data: walData, encoding: .utf8) {
            for line in content.split(whereSeparator: \.isNewline) {
                guard let lineData = line.data(using: .utf8),
                      let entry = try? decoder.decode(WALEntry.self, from: lineData) else {
                    continue
                }
                manifest.upsert(entry.record)
                if let albumId = entry.folderMappingAlbumId, let folderName = entry.folderMappingName {
                    manifest.albumFolderNames[albumId] = folderName
                }
            }
        }

        return manifest
    }

    static func appendWALRecord(
        _ record: SyncRecord,
        folderMapping: (albumId: String, folderName: String)? = nil,
        to rootURL: URL,
        fileManager: FileManager = .default
    ) throws {
        let entry = WALEntry(
            record: record,
            folderMappingAlbumId: folderMapping?.albumId,
            folderMappingName: folderMapping?.folderName
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var lineData = try encoder.encode(entry)
        lineData.append(0x0A) // newline

        let url = walURL(in: rootURL)
        if !fileManager.fileExists(atPath: url.path) {
            fileManager.createFile(atPath: url.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: url)
        defer {
            try? handle.close()
        }
        try handle.seekToEnd()
        try handle.write(contentsOf: lineData)
        try? handle.synchronize()
    }

    static func save(_ manifest: SyncManifest, to rootURL: URL, fileManager: FileManager = .default) throws {
        let primary = manifestURL(in: rootURL)
        let backup = backupURL(in: rootURL)

        var updated = manifest
        updated.version = SyncManifest.currentVersion
        updated.updatedAt = Date()

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(updated)

        if fileManager.fileExists(atPath: primary.path) {
            try? fileManager.removeItem(at: backup)
            try? fileManager.copyItem(at: primary, to: backup)
        }

        try data.write(to: primary, options: .atomic)
        // WAL has been folded into the primary manifest; clear it safely.
        try? fileManager.removeItem(at: walURL(in: rootURL))
    }

    private static func decodeManifest(
        at url: URL,
        decoder: JSONDecoder,
        fileManager: FileManager
    ) -> SyncManifest? {
        guard fileManager.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        return try? decoder.decode(SyncManifest.self, from: data)
    }
}
