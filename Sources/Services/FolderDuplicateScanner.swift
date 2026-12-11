import CryptoKit
import Foundation

enum FolderDuplicateScanner {
    enum Mode: String, CaseIterable, Identifiable {
        case exact = "完全重复"
        case resized = "同图不同尺寸"

        var id: Self { self }
    }

    struct Item: Identifiable {
        let relativePath: String
        let size: Int64
        let kind: DetectedMediaKind

        var id: String { relativePath }
    }

    struct Group: Identifiable {
        let digests: [Item.ID: SHA256.Digest]
        var resolutions: [Item.ID: String] = [:]

        var isResized: Bool { !resolutions.isEmpty }
        let items: [Item]

        var id: String { items[0].id }
    }

    struct Scan {
        let groups: [Group]
        let checkedCount: Int
        let skippedCount: Int
    }

    struct Cleanup {
        var removedCount = 0
        var skippedCount = 0
    }

    static func scan(folder: URL, mode: Mode = .exact) throws -> Scan {
        let access = folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }

        let root = folder.standardizedFileURL
        let manager = FileManager.default
        guard try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw CocoaError(.fileReadNoSuchFile)
        }

        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        var skippedCount = 0
        guard let entries = manager.enumerator(
            at: root,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { _, _ in
                skippedCount += 1
                return true
            }
        ) else {
            throw CocoaError(.fileReadNoPermission)
        }

        struct PairKey: Hashable {
            let parent: String
            let stem: String

            init(_ url: URL) {
                parent = url.deletingLastPathComponent().path
                stem = url.deletingPathExtension().lastPathComponent.lowercased()
            }
        }

        let rootDepth = root.pathComponents.count
        var files: [(url: URL, item: Item)] = []
        var imageStems = Set<PairKey>()
        var movieStems = Set<PairKey>()
        for case let url as URL in entries {
            try Task.checkCancellation()
            guard let kind = MediaFileClassifier.classifyForFolderSync(fileURL: url) else { continue }
            do {
                let values = try url.resourceValues(forKeys: keys)
                guard values.isSymbolicLink != true, values.isRegularFile == true else { continue }
                let relativePath = url.pathComponents.dropFirst(rootDepth).joined(separator: "/")
                let item = Item(relativePath: relativePath, size: Int64(values.fileSize ?? 0), kind: kind)
                files.append((url, item))
                if kind == .image {
                    imageStems.insert(PairKey(url))
                } else if url.pathExtension.lowercased() == "mov" {
                    movieStems.insert(PairKey(url))
                }
            } catch {
                skippedCount += 1
            }
        }

        let protectedPairs = imageStems.intersection(movieStems)
        if mode == .resized {
            let resizedCandidates: [(url: URL, item: Item, isProtected: Bool)] = files.compactMap { file in
                guard file.item.size > 0, file.item.kind == .image else { return nil }
                return (file.url, file.item, protectedPairs.contains(PairKey(file.url)))
            }
            let nonImageOrEmptyCount = files.count - resizedCandidates.count
            let photos = try scanResizedPhotos(resizedCandidates)
            return Scan(
                groups: photos.groups,
                checkedCount: files.count,
                skippedCount: skippedCount + nonImageOrEmptyCount + photos.skippedCount
            )
        }

        let candidates = files.filter { file in
            file.item.size > 0 && !protectedPairs.contains(PairKey(file.url))
        }
        skippedCount += files.count - candidates.count

        // Separate media types even if an extension was changed.
        let buckets = Dictionary(grouping: candidates) { file in
            file.item.kind == .image ? file.item.size : -file.item.size
        }

        var groups: [Group] = []
        for bucket in buckets.values where bucket.count > 1 {
            var matches: [SHA256.Digest: [Item]] = [:]
            for (url, item) in bucket {
                try Task.checkCancellation()
                do {
                    let digest = try readDigest(at: url, size: item.size)
                    matches[digest, default: []].append(item)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    skippedCount += 1
                }
            }
            for (digest, items) in matches where items.count > 1 {
                let sorted = items.sorted { first, second in
                    let firstDepth = first.relativePath.filter { $0 == "/" }.count
                    let secondDepth = second.relativePath.filter { $0 == "/" }.count
                    if firstDepth != secondDepth { return firstDepth < secondDepth }
                    return first.relativePath < second.relativePath
                }
                groups.append(Group(digests: Dictionary(uniqueKeysWithValues: sorted.map { ($0.id, digest) }), items: sorted))
            }
        }

        return Scan(
            groups: groups.sorted { $0.id < $1.id },
            checkedCount: files.count,
            skippedCount: skippedCount
        )
    }

    private static func scanResizedPhotos(_ candidates: [(url: URL, item: Item, isProtected: Bool)]) throws -> (groups: [Group], skippedCount: Int) {
        struct Photo {
            let url: URL
            let item: Item
            let isProtected: Bool
            let appearance: FolderPhotoAppearance
        }

        var photos: [Photo] = []
        var skippedCount = 0
        for (url, item, isProtected) in candidates {
            try Task.checkCancellation()
            if let appearance = try? coordinateRead(at: url, { FolderPhotoAppearance.read(at: $0) }) {
                photos.append(Photo(url: url, item: item, isProtected: isProtected, appearance: appearance))
            } else {
                skippedCount += 1
            }
        }

        // Compare each candidate with a higher-resolution representative, never with a chain of matches.
        photos.sort {
            if $0.appearance.area != $1.appearance.area { return $0.appearance.area > $1.appearance.area }
            if $0.item.size != $1.item.size { return $0.item.size > $1.item.size }
            return $0.item.id < $1.item.id
        }

        var representativesByAspect: [Int: [Int]] = [:]
        var nonSquareRepresentatives: [Int] = []
        var matches: [Int: [Int]] = [:]
        for (index, photo) in photos.enumerated() {
            try Task.checkCancellation()
            let aspect = photo.appearance.aspectBand
            var leader: Int?

            if !photo.isProtected {
                for nearbyAspect in (aspect - 2)...(aspect + 2) {
                    if let candidate = representativesByAspect[nearbyAspect]?.first(where: {
                        photo.appearance.matchesResizedVersion(of: photos[$0].appearance)
                    }) {
                        leader = min(leader ?? candidate, candidate)
                    }
                }

                if leader == nil && photo.appearance.isNearSquare {
                    if let candidate = nonSquareRepresentatives.first(where: {
                        photo.appearance.matchesResizedVersion(of: photos[$0].appearance)
                    }) {
                        leader = candidate
                    }
                }
            }

            if let leader {
                matches[leader, default: []].append(index)
            } else {
                representativesByAspect[aspect, default: []].append(index)
                if photo.appearance.centerSquare != nil {
                    nonSquareRepresentatives.append(index)
                }
            }
        }

        var groups: [Group] = []
        for leader in matches.keys.sorted() {
            var items: [Item] = []
            var digests: [Item.ID: SHA256.Digest] = [:]
            var resolutions: [Item.ID: String] = [:]
            for index in [leader] + (matches[leader] ?? []) {
                try Task.checkCancellation()
                let photo = photos[index]
                let verified = try? coordinateRead(at: photo.url) { url -> SHA256.Digest? in
                    guard FolderPhotoAppearance.read(at: url) == photo.appearance else { return nil }
                    return try digest(at: url, size: photo.item.size)
                }
                guard let verified else {
                    skippedCount += 1
                    if index == leader { break }
                    continue
                }
                items.append(photo.item)
                digests[photo.item.id] = verified
                resolutions[photo.item.id] = photo.appearance.resolution
            }
            if items.count > 1 {
                groups.append(Group(digests: digests, resolutions: resolutions, items: items))
            }
        }
        try Task.checkCancellation()
        return (groups, skippedCount)
    }

    static func clean(folder: URL, groups: [Group], selected: Set<Item.ID>) -> Cleanup {
        let access = folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }

        let root = folder.standardizedFileURL
        let canonicalRoot = root.resolvingSymlinksInPath()
        var result = Cleanup()
        for group in groups {
            let targets = group.items.filter { selected.contains($0.id) }
            guard !targets.isEmpty else { continue }
            let retained = group.isResized ? group.items.first : group.items.first(where: { !selected.contains($0.id) })
            guard let keeper = retained, !selected.contains(keeper.id),
                  let keeperDigest = group.digests[keeper.id] else {
                result.skippedCount += targets.count
                continue
            }

            for target in targets {
                guard let targetDigest = group.digests[target.id] else {
                    result.skippedCount += 1
                    continue
                }
                let keeperURL = root.appendingPathComponent(keeper.relativePath)
                let targetURL = root.appendingPathComponent(target.relativePath)
                var coordinatorError: NSError?
                var removed = false
                NSFileCoordinator().coordinate(
                    readingItemAt: keeperURL,
                    options: [],
                    writingItemAt: targetURL,
                    options: .forDeleting,
                    error: &coordinatorError
                ) { readURL, writeURL in
                    guard isExpectedLocation(readURL, item: keeper, root: canonicalRoot),
                          isExpectedLocation(writeURL, item: target, root: canonicalRoot),
                          readURL.standardizedFileURL != writeURL.standardizedFileURL,
                          (try? digest(at: readURL, size: keeper.size)) == keeperDigest,
                          (try? digest(at: writeURL, size: target.size)) == targetDigest,
                          (try? hasLivePhotoCompanion(at: writeURL, kind: target.kind)) == false else {
                        return
                    }
                    do {
                        try FileManager.default.removeItem(at: writeURL)
                        removed = true
                    } catch {
                        // Treat provider refusal or errors as a skipped file.
                    }
                }
                if removed {
                    result.removedCount += 1
                } else {
                    result.skippedCount += 1
                }
            }
        }
        return result
    }

    private static func isExpectedLocation(_ url: URL, item: Item, root: URL) -> Bool {
        let expected = root.appendingPathComponent(item.relativePath).standardizedFileURL
        return url.resolvingSymlinksInPath().path == expected.path
    }

    private static func hasLivePhotoCompanion(at url: URL, kind: DetectedMediaKind) throws -> Bool {
        guard kind == .image || url.pathExtension.lowercased() == "mov" else { return false }
        let baseName = url.deletingPathExtension().lastPathComponent.lowercased()
        let siblings = try FileManager.default.contentsOfDirectory(
            at: url.deletingLastPathComponent(),
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        return siblings.contains { sibling in
            guard sibling.deletingPathExtension().lastPathComponent.lowercased() == baseName else { return false }
            if kind == .image {
                return sibling.pathExtension.lowercased() == "mov"
            }
            return MediaFileClassifier.classifyForFolderSync(fileURL: sibling) == .image
        }
    }

    private static func readDigest(at url: URL, size: Int64) throws -> SHA256.Digest {
        try coordinateRead(at: url) { try digest(at: $0, size: size) }
    }

    private static func coordinateRead<Value>(at url: URL, _ read: (URL) throws -> Value) throws -> Value {
        var error: NSError?
        var result: Result<Value, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { readURL in
            result = Result { try read(readURL) }
        }
        if let error { throw error }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }

    private static func digest(at url: URL, size: Int64) throws -> SHA256.Digest {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw CocoaError(.fileReadUnknown)
        }

        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hasher = SHA256()
        var count: Int64 = 0
        while let chunk = try file.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            hasher.update(data: chunk)
            count += Int64(chunk.count)
            if count > size { throw CocoaError(.fileReadUnknown) }
        }
        guard count == size else { throw CocoaError(.fileReadUnknown) }
        return hasher.finalize()
    }
}
