import Foundation

final class AppPreferencesStore {
    private let defaults: UserDefaults
    private let optionsKey = "com.local.phototofolder.exportOptions.v1"
    private let importOptionsKey = "com.local.phototofolder.importOptions.v1"
    private let downloadOptionsKey = "com.local.phototofolder.downloadOptions.v1"
    private let selectedAlbumsKey = "com.local.phototofolder.selectedAlbumIds.v1"
    private let pendingSessionKey = "com.local.phototofolder.pendingSession.v1"
    private let bgKeepAliveDefaultMigrationKey = "com.local.phototofolder.migration.bgKeepAliveDefaultOn.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        migrateBackgroundKeepAliveDefaultIfNeeded()
    }

    /// One-time migration for users upgrading from v3.5 or earlier (where background keep-alive defaulted to false)
    /// so long-running background downloads and folder transfers work out of the box. Subsequent manual toggles are respected.
    private func migrateBackgroundKeepAliveDefaultIfNeeded() {
        guard !defaults.bool(forKey: bgKeepAliveDefaultMigrationKey) else { return }
        defaults.set(true, forKey: bgKeepAliveDefaultMigrationKey)

        if let data = defaults.data(forKey: optionsKey),
           var opts = try? JSONDecoder().decode(ExportOptions.self, from: data),
           !opts.experimentalBackgroundKeepAlive {
            opts.experimentalBackgroundKeepAlive = true
            saveOptions(opts)
        }
        if let data = defaults.data(forKey: importOptionsKey),
           var opts = try? JSONDecoder().decode(ImportOptions.self, from: data),
           !opts.experimentalBackgroundKeepAlive {
            opts.experimentalBackgroundKeepAlive = true
            saveImportOptions(opts)
        }
        if let data = defaults.data(forKey: downloadOptionsKey),
           var opts = try? JSONDecoder().decode(DownloadOptions.self, from: data),
           !opts.experimentalBackgroundKeepAlive {
            opts.experimentalBackgroundKeepAlive = true
            saveDownloadOptions(opts)
        }
    }

    func loadOptions() -> ExportOptions {
        guard let data = defaults.data(forKey: optionsKey),
              let decoded = try? JSONDecoder().decode(ExportOptions.self, from: data) else {
            return ExportOptions()
        }
        return decoded
    }

    func saveOptions(_ options: ExportOptions) {
        if let data = try? JSONEncoder().encode(options) {
            defaults.set(data, forKey: optionsKey)
        }
    }

    func loadImportOptions() -> ImportOptions {
        guard let data = defaults.data(forKey: importOptionsKey),
              let decoded = try? JSONDecoder().decode(ImportOptions.self, from: data) else {
            return ImportOptions()
        }
        return decoded
    }

    func saveImportOptions(_ options: ImportOptions) {
        if let data = try? JSONEncoder().encode(options) {
            defaults.set(data, forKey: importOptionsKey)
        }
    }

    func loadDownloadOptions() -> DownloadOptions {
        guard let data = defaults.data(forKey: downloadOptionsKey),
              let decoded = try? JSONDecoder().decode(DownloadOptions.self, from: data) else {
            return DownloadOptions()
        }
        return decoded
    }

    func saveDownloadOptions(_ options: DownloadOptions) {
        if let data = try? JSONEncoder().encode(options) {
            defaults.set(data, forKey: downloadOptionsKey)
        }
    }

    func loadSelectedAlbumIds() -> Set<String>? {
        guard let array = defaults.stringArray(forKey: selectedAlbumsKey) else {
            return nil
        }
        return Set(array)
    }

    func saveSelectedAlbumIds(_ ids: Set<String>) {
        defaults.set(Array(ids), forKey: selectedAlbumsKey)
    }

    func loadPendingSession() -> PendingExportSession? {
        guard let data = defaults.data(forKey: pendingSessionKey) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(PendingExportSession.self, from: data)
    }

    func savePendingSession(_ session: PendingExportSession) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(session) {
            defaults.set(data, forKey: pendingSessionKey)
        }
    }

    func clearPendingSession() {
        defaults.removeObject(forKey: pendingSessionKey)
    }
}
