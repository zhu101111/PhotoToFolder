import Foundation

/// Persists completed direct/browser download history locally in App Support
/// and automatically removes records older than 30 days.
final class DownloadHistoryStore {
    static let retentionDays: Int = 30
    static let retentionInterval: TimeInterval = TimeInterval(retentionDays) * 24 * 60 * 60
    static let maxRecordCount: Int = 500

    private let fileURL: URL
    private let fileManager: FileManager

    init(fileURL: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let baseDir = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? fileManager.temporaryDirectory
            self.fileURL = baseDir
                .appendingPathComponent("PhotoToFolder", isDirectory: true)
                .appendingPathComponent("download-history.json")
        }
    }

    /// Filters out records that have reached or exceeded the 30-day retention window,
    /// keeping records sorted newest-first and capped at `maxRecordCount`.
    static func pruneExpired(
        _ records: [DownloadHistoryRecord],
        now: Date = Date()
    ) -> [DownloadHistoryRecord] {
        let valid = records.filter { record in
            now.timeIntervalSince(record.downloadedAt) < retentionInterval
        }
        let sorted = valid.sorted { $0.downloadedAt > $1.downloadedAt }
        if sorted.count > maxRecordCount {
            return Array(sorted.prefix(maxRecordCount))
        }
        return sorted
    }

    func loadRecords(now: Date = Date()) -> [DownloadHistoryRecord] {
        guard fileManager.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL) else {
            return []
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode([DownloadHistoryRecord].self, from: data) else {
            return []
        }

        let pruned = Self.pruneExpired(decoded, now: now)
        if pruned.count != decoded.count {
            save(pruned)
        }
        return pruned
    }

    @discardableResult
    func append(_ record: DownloadHistoryRecord, now: Date = Date()) -> [DownloadHistoryRecord] {
        appendOrMerge(record, now: now)
    }

    /// Inserts a new history record, or merges into an existing record sharing the same non-empty `batchKey`
    /// so multi-item posts (e.g. 7 Xiaohongshu Live Photos from one link) appear as a single entry.
    @discardableResult
    func appendOrMerge(_ record: DownloadHistoryRecord, now: Date = Date()) -> [DownloadHistoryRecord] {
        var current = loadRecords(now: now)
        if let key = record.batchKey, !key.isEmpty,
           let existingIdx = current.firstIndex(where: { $0.batchKey == key }) {
            let merged = current[existingIdx].merging(record)
            current.remove(at: existingIdx)
            current.insert(merged, at: 0)
        } else {
            current.removeAll { $0.id == record.id }
            current.insert(record, at: 0)
        }
        let pruned = Self.pruneExpired(current, now: now)
        save(pruned)
        return pruned
    }

    @discardableResult
    func delete(id: UUID, now: Date = Date()) -> [DownloadHistoryRecord] {
        var current = loadRecords(now: now)
        current.removeAll { $0.id == id }
        let pruned = Self.pruneExpired(current, now: now)
        save(pruned)
        return pruned
    }

    func clearAll() {
        try? fileManager.removeItem(at: fileURL)
    }

    private func save(_ records: [DownloadHistoryRecord]) {
        let dir = fileURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: dir.path) {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(records) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
