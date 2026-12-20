import Foundation

enum FilenameSanitizer {
    static let tempFilePrefix = ".tmp_p2f_"
    private static let forbiddenCharacters = CharacterSet(charactersIn: "/\\:*?\"<>|\0\r\n\t")

    static func sanitizeFolderName(_ rawName: String, fallback: String = "未命名相簿") -> String {
        let cleaned = sanitizeComponent(rawName)
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
            return fallback
        }
        return cleaned
    }

    static func yearMonthFolderName(for date: Date?, timeZone: TimeZone = .current) -> String {
        guard let date else { return "未知日期" }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let comps = calendar.dateComponents([.year, .month], from: date)
        guard let year = comps.year, let month = comps.month else { return "未知日期" }
        return String(format: "%04d-%02d", year, month)
    }

    static func sanitizeFileName(
        _ rawName: String,
        fallbackStem: String,
        fallbackExtension: String
    ) -> String {
        let nsName = rawName as NSString
        let rawExt = nsName.pathExtension
        let rawStem = rawExt.isEmpty ? rawName : nsName.deletingPathExtension

        let cleanStem = sanitizeComponent(rawStem)
        let cleanExt = sanitizeComponent(rawExt).replacingOccurrences(of: ".", with: "")

        let finalStem = (cleanStem.isEmpty || cleanStem == "." || cleanStem == "..") ? fallbackStem : cleanStem
        let finalExt = cleanExt.isEmpty ? fallbackExtension : cleanExt

        if finalExt.isEmpty {
            return finalStem
        }
        return "\(finalStem).\(finalExt)"
    }

    static func numberedFileName(_ fileName: String, oneBasedIndex: Int, totalCount: Int) -> String {
        let digits = max(4, String(max(1, totalCount)).count)
        let prefix = String(format: "%0*d_", digits, max(1, oneBasedIndex))
        return "\(prefix)\(fileName)"
    }

    static func uniqueDestinationURL(
        in directory: URL,
        preferredFileName: String,
        fileManager: FileManager = .default
    ) -> URL {
        let candidate = directory.appendingPathComponent(preferredFileName)
        if !fileManager.fileExists(atPath: candidate.path) {
            return candidate
        }

        let nsName = preferredFileName as NSString
        let ext = nsName.pathExtension
        let stem = ext.isEmpty ? preferredFileName : nsName.deletingPathExtension

        var suffix = 2
        while true {
            let nextName = ext.isEmpty ? "\(stem)_\(suffix)" : "\(stem)_\(suffix).\(ext)"
            let nextURL = directory.appendingPathComponent(nextName)
            if !fileManager.fileExists(atPath: nextURL.path) {
                return nextURL
            }
            suffix += 1
        }
    }

    /// Removes orphaned temporary files left behind by interrupted exports (.tmp_p2f_* and legacy v1 .tmp_<UUID>_*).
    @discardableResult
    static func cleanupOrphanedTempFiles(
        in rootURL: URL,
        fileManager: FileManager = .default
    ) -> Int {
        guard let enumerator = fileManager.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: []
        ) else {
            return 0
        }

        var removedCount = 0
        for case let fileURL as URL in enumerator {
            let name = fileURL.lastPathComponent
            guard isManagedTempFileName(name) else { continue }
            if (try? fileManager.removeItem(at: fileURL)) != nil {
                removedCount += 1
            }
        }
        return removedCount
    }

    static func isManagedTempFileName(_ name: String) -> Bool {
        if name.hasPrefix(tempFilePrefix) {
            return true
        }
        // Legacy v1 pattern: ".tmp_<36-char-UUID>_<filename>"
        if name.hasPrefix(".tmp_"), name.count > 42 {
            let start = name.index(name.startIndex, offsetBy: 5)
            let end = name.index(start, offsetBy: 36)
            let uuidCandidate = String(name[start..<end])
            let separator = name[end]
            return separator == "_" && UUID(uuidString: uuidCandidate) != nil
        }
        return false
    }

    private static func sanitizeComponent(_ input: String) -> String {
        let scalars = input.unicodeScalars.map { scalar -> Character in
            if forbiddenCharacters.contains(scalar) || CharacterSet.controlCharacters.contains(scalar) {
                return "_"
            }
            return Character(scalar)
        }
        var result = String(scalars)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        while result.hasSuffix(".") {
            result.removeLast()
        }
        while result.hasPrefix(".") && result.count > 1 {
            result.removeFirst()
        }
        result = result.trimmingCharacters(in: .whitespacesAndNewlines)

        if result.count > 120 {
            result = String(result.prefix(120)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return result
    }
}
