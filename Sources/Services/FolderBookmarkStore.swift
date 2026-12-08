import Foundation

final class FolderBookmarkStore {
    private let defaults: UserDefaults
    private let bookmarkKey: String

    init(
        defaults: UserDefaults = .standard,
        bookmarkKey: String = "com.local.phototofolder.destinationBookmark"
    ) {
        self.defaults = defaults
        self.bookmarkKey = bookmarkKey
    }

    func saveFolderURL(_ url: URL) throws {
        let didStart = url.startAccessingSecurityScopedResource()
        defer {
            if didStart {
                url.stopAccessingSecurityScopedResource()
            }
        }
        // iOS uses empty bookmark options to persist security-scoped access for Files URLs.
        let data = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        defaults.set(data, forKey: bookmarkKey)
    }

    func restoreFolderURL() -> URL? {
        guard let data = defaults.data(forKey: bookmarkKey) else { return nil }
        var isStale = false
        guard let url = try? URL(
            resolvingBookmarkData: data,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) else {
            return nil
        }
        if isStale {
            try? saveFolderURL(url)
        }
        return url
    }

    func clear() {
        defaults.removeObject(forKey: bookmarkKey)
    }
}
