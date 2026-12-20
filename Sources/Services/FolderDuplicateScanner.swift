import AVFoundation
import CryptoKit
import Foundation

enum FolderDuplicateScanner {
    enum Mode: String, CaseIterable, Identifiable {
        case exact = "完全重复"
        case firstFrame = "视频首帧查重"
        case resized = "同图不同尺寸"

        var id: Self { self }
    }

    struct Item: Identifiable {
        let fileURL: URL
        let relativePath: String
        let size: Int64
        let kind: DetectedMediaKind

        var id: String { relativePath }
    }

    struct Group: Identifiable {
        var digests: [Item.ID: SHA256.Digest]
        var resolutions: [Item.ID: String] = [:]

        var isFrameMatch: Bool { isResized && items.first?.kind == .video }
        var isResized: Bool { !resolutions.isEmpty }
        var items: [Item]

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
        var removedIDs: Set<Item.ID> = []
    }

    static func scan(folder: URL, mode: Mode = .exact) throws -> Scan {
        Diagnostics.record("开始文件夹扫描 · \(mode.rawValue)")
        do {
            let scan = try performScan(folder: folder, mode: mode)
            Diagnostics.record("扫描完成 \(scan.checkedCount) 项，\(scan.groups.count) 组，跳过 \(scan.skippedCount) 项")
            return scan
        } catch {
            Diagnostics.record(Task.isCancelled ? "扫描取消" : "扫描失败 \((error as NSError).domain) \((error as NSError).code)")
            throw error
        }
    }

    private static func performScan(folder: URL, mode: Mode) throws -> Scan {
        let access = folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }

        let root = folder.standardizedFileURL.resolvingSymlinksInPath()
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
                let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
                parent = resolved.deletingLastPathComponent().path.precomposedStringWithCanonicalMapping
                stem = resolved.deletingPathExtension().lastPathComponent.precomposedStringWithCanonicalMapping.lowercased()
            }
        }

        let rootPathPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        let rootDepth = root.pathComponents.count
        var files: [(url: URL, item: Item)] = []
        var imageStems = Set<PairKey>()
        var movieStems = Set<PairKey>()
        var seen = Set<String>()
        while let url = autoreleasepool(invoking: { entries.nextObject() as? URL }) {
            try Task.checkCancellation()
            autoreleasepool {
                guard let kind = MediaFileClassifier.classifyForFolderSync(fileURL: url) else { return }
                do {
                    let values = try url.resourceValues(forKeys: keys)
                    guard values.isSymbolicLink != true, values.isRegularFile == true else { return }
                    let resolvedURL = url.standardizedFileURL.resolvingSymlinksInPath()
                    let relativePath: String
                    if resolvedURL.path.hasPrefix(rootPathPrefix) {
                        relativePath = String(resolvedURL.path.dropFirst(rootPathPrefix.count))
                    } else {
                        relativePath = resolvedURL.pathComponents.dropFirst(rootDepth).joined(separator: "/")
                    }
                    guard !relativePath.isEmpty, seen.insert(relativePath).inserted else {
                        skippedCount += 1
                        return
                    }
                    let item = Item(fileURL: resolvedURL, relativePath: relativePath, size: Int64(values.fileSize ?? 0), kind: kind)
                    files.append((url, item))
                    if files.count % 200 == 0 { Diagnostics.record("枚举文件 \(files.count) 项") }
                    if kind == .image {
                        imageStems.insert(PairKey(resolvedURL))
                    } else if isLivePhotoVideoCandidate(url: resolvedURL, fileSize: item.size) {
                        movieStems.insert(PairKey(resolvedURL))
                    }
                } catch {
                    skippedCount += 1
                }
            }
        }

        Diagnostics.record("枚举完成 \(files.count) 项，开始比对")
        seen.removeAll()
        let protectedPairs = imageStems.intersection(movieStems)
        imageStems.removeAll()
        movieStems.removeAll()
        if mode == .resized {
            let resizedCandidates: [(url: URL, item: Item, isProtected: Bool)] = files.compactMap { file in
                guard file.item.size > 0, file.item.kind == .image else { return nil }
                return (file.url, file.item, protectedPairs.contains(PairKey(file.item.fileURL)))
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
            file.item.size > 0 && !protectedPairs.contains(PairKey(file.item.fileURL))
        }
        skippedCount += files.count - candidates.count

        if mode == .firstFrame {
            return try scanFrames(candidates, total: files.count, skipped: skippedCount)
        }

        // Separate media types even if an extension was changed.
        let totalFiles = files.count
        files.removeAll()
        let buckets = Dictionary(grouping: candidates) { file in
            file.item.kind == .image ? file.item.size : -file.item.size
        }

        var groups: [Group] = []
        var checked = 0
        for bucket in buckets.values where bucket.count > 1 {
            var matches: [SHA256.Digest: [Item]] = [:]
            for (url, item) in bucket {
                try Task.checkCancellation()
                do {
                    checked += 1
                    if checked % 100 == 0 { Diagnostics.record("文件哈希 \(checked) 项") }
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
            checkedCount: totalFiles,
            skippedCount: skippedCount
        )
    }

    static func firstFrame(at url: URL) throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 320, height: 320)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return try generator.copyCGImage(at: .zero, actualTime: nil)
    }

    private static func scanFrames(_ files: [(url: URL, item: Item)], total: Int, skipped: Int) throws -> Scan {
        var skippedCount = skipped
        var videos: [(item: Item, url: URL, appearance: FolderPhotoAppearance)] = []
        for (url, item) in files where item.kind == .video {
            try Task.checkCancellation()
            let appearance = try? coordinateRead(at: url) { source -> FolderPhotoAppearance? in
                let frame = try firstFrame(at: source)
                return FolderPhotoAppearance.make(frame, width: frame.width, height: frame.height)
            }
            if let appearance {
                videos.append((item, url, appearance))
                if videos.count % 200 == 0 { Diagnostics.record("视频首帧 \(videos.count) 项") }
            } else {
                skippedCount += 1
            }
        }

        var groups: [Int: Group] = [:]
        Diagnostics.record("首帧提取完成 \(videos.count) 项")
        var checkedImages = 0
        for (url, item) in files where item.kind == .image {
            checkedImages += 1
            if checkedImages % 200 == 0 { Diagnostics.record("首帧比对 \(checkedImages) 张") }
            try Task.checkCancellation()
            guard let photo = try? coordinateRead(at: url, { source -> FolderPhotoAppearance? in
                guard LivePhotoAssembler.extractAppleMakerNoteAssetId(from: source) == nil else {
                    return nil
                }
                return FolderPhotoAppearance.read(at: source)
            }) else {
                skippedCount += 1
                continue
            }
            guard let index = videos.firstIndex(where: { photo.matchesFrame($0.appearance) }) else { continue }
            let video = videos[index]
            do {
                if groups[index] == nil {
                    let hash = try coordinateRead(at: video.url) { source -> SHA256.Digest in
                        let frame = try firstFrame(at: source)
                        guard let current = FolderPhotoAppearance.make(frame, width: frame.width, height: frame.height),
                              photo.matchesFrame(current) else { throw CocoaError(.fileReadUnknown) }
                        return try digest(at: source, size: video.item.size)
                    }
                    groups[index] = Group(digests: [video.item.id: hash],
                                          resolutions: [video.item.id: "视频首帧"], items: [video.item])
                }
                let hash = try coordinateRead(at: url) { source -> SHA256.Digest in
                    guard FolderPhotoAppearance.read(at: source) == photo else { throw CocoaError(.fileReadUnknown) }
                    return try digest(at: source, size: item.size)
                }
                groups[index]?.items.append(item)
                groups[index]?.digests[item.id] = hash
                groups[index]?.resolutions[item.id] = photo.resolution
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                skippedCount += 1
            }
        }
        let results = groups.values.filter { $0.items.count > 1 }.sorted { $0.id < $1.id }
        return Scan(groups: results, checkedCount: total, skippedCount: skippedCount)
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
                if photos.count % 200 == 0 { Diagnostics.record("照片特征 \(photos.count) 项") }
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

        let canonicalRoot = folder.standardizedFileURL.resolvingSymlinksInPath()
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

            let keeperURL = canonicalRoot.appendingPathComponent(keeper.relativePath)
            let keeperVerified: Bool = (try? coordinateRead(at: keeperURL) { readURL in
                guard isExpectedLocation(readURL, item: keeper, root: canonicalRoot) else { return false }
                return (try? digest(at: readURL, size: keeper.size)) == keeperDigest
            }) ?? false

            guard keeperVerified else {
                Diagnostics.record("保留原件校验失败，跳过整组：\(keeper.relativePath)")
                result.skippedCount += targets.count
                continue
            }

            let keeperCanonicalPath = normalizedCanonicalPath(keeperURL)

            for target in targets {
                guard !group.isFrameMatch || target.kind == .image,
                      let targetDigest = group.digests[target.id] else {
                    result.skippedCount += 1
                    continue
                }
                let targetURL = canonicalRoot.appendingPathComponent(target.relativePath)
                guard normalizedCanonicalPath(targetURL) != keeperCanonicalPath else {
                    result.skippedCount += 1
                    continue
                }

                var coordinatorError: NSError?
                var removed = false
                NSFileCoordinator().coordinate(
                    writingItemAt: targetURL,
                    options: .forDeleting,
                    error: &coordinatorError
                ) { writeURL in
                    guard isExpectedLocation(writeURL, item: target, root: canonicalRoot),
                          normalizedCanonicalPath(writeURL) != keeperCanonicalPath,
                          (try? digest(at: writeURL, size: target.size)) == targetDigest,
                          (try? hasLivePhotoCompanion(at: writeURL, kind: target.kind)) == false else {
                        return
                    }
                    do {
                        try FileManager.default.removeItem(at: writeURL)
                        removed = true
                    } catch {
                        Diagnostics.record("删除失败 \(target.relativePath): \((error as NSError).domain) \((error as NSError).code)")
                    }
                }
                if let coordinatorError {
                    Diagnostics.record("协调删除失败 \(target.relativePath): \(coordinatorError.domain) \(coordinatorError.code)")
                }
                if removed {
                    result.removedCount += 1
                    result.removedIDs.insert(target.id)
                } else {
                    result.skippedCount += 1
                }
            }
        }
        Diagnostics.record("清理完成，删除 \(result.removedCount) 项，跳过 \(result.skippedCount) 项")
        return result
    }

    private static func normalizedCanonicalPath(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path.precomposedStringWithCanonicalMapping
    }

    private static func isExpectedLocation(_ url: URL, item: Item, root: URL) -> Bool {
        let expected = root.appendingPathComponent(item.relativePath)
        return normalizedCanonicalPath(url) == normalizedCanonicalPath(expected)
    }

    private static func isLivePhotoVideoCandidate(url: URL, fileSize: Int64) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ext == "mov" {
            return true
        }
        if ext == "mp4" {
            return fileSize > 0 && fileSize <= PhotoImportService.maxLivePhotoVideoBytes
        }
        return false
    }

    private static func hasLivePhotoCompanion(at url: URL, kind: DetectedMediaKind) throws -> Bool {
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        let selfSize = Int64((try? resolved.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        guard kind == .image || isLivePhotoVideoCandidate(url: resolved, fileSize: selfSize) else { return false }
        let baseName = resolved.deletingPathExtension().lastPathComponent.precomposedStringWithCanonicalMapping.lowercased()
        let siblings = try FileManager.default.contentsOfDirectory(
            at: resolved.deletingLastPathComponent(),
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        )
        return siblings.contains { sibling in
            guard sibling.deletingPathExtension().lastPathComponent.precomposedStringWithCanonicalMapping.lowercased() == baseName else {
                return false
            }
            if kind == .image {
                let siblingSize = Int64((try? sibling.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                return isLivePhotoVideoCandidate(url: sibling, fileSize: siblingSize)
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
            result = autoreleasepool { Result { try read(readURL) } }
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
        while let chunk = try autoreleasepool(invoking: { try file.read(upToCount: 1024 * 1024) }), !chunk.isEmpty {
            try Task.checkCancellation()
            hasher.update(data: chunk)
            count += Int64(chunk.count)
            if count > size { throw CocoaError(.fileReadUnknown) }
        }
        guard count == size else { throw CocoaError(.fileReadUnknown) }
        return hasher.finalize()
    }
}
