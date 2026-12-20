import Foundation
import ImageIO
import AVFoundation

enum MediaCreationDateResolver {
    enum Source: Equatable { case embedded, filename, modification, system }

    struct Resolution: Equatable {
        let date: Date?
        let source: Source
    }

    // Compile once. Match complete stems to avoid extracting numbers from arbitrary IDs.
    private static let epochPatterns: [NSRegularExpression] = [
        // Classic WeChat / media / sd / bare timestamps:
        // mmexport1712345678901, wx_camera_1712345678901, microMsg.1712345678901,
        // media_1759831870, sd1787825720_2, 1712345678901_1, 1712345678901 (1)
        try! NSRegularExpression(
            pattern: #"^(?:mmexport|wx_camera_|microMsg\.|media_|sd)?([0-9]{13}|[0-9]{10})(?: *\([0-9]+\)|_[0-9]+)*$"#,
            options: .caseInsensitive),
        // img-1818505061_1753250754805, img156047755_1754489863866, img209331187_1753251394698
        try! NSRegularExpression(
            pattern: #"^img-?[0-9]+_([0-9]{13}|[0-9]{10})(?: *\([0-9]+\)|_[0-9]+)*$"#,
            options: .caseInsensitive),
        // share_<hex><13-digit ms>, e.g. share_38ecda8b80ae9b6014d2f4b9f06ca3991772532449206
        try! NSRegularExpression(
            pattern: #"^share_[0-9a-f]{16,40}([0-9]{13})(?: *\([0-9]+\)|_[0-9]+)*$"#,
            options: .caseInsensitive),
        // <13-digit ms>_<hex>, e.g. 1778907636644_6b2c571f
        try! NSRegularExpression(
            pattern: #"^([0-9]{13})_[0-9a-f]{4,16}(?: *\([0-9]+\)|_[0-9]+)*$"#,
            options: .caseInsensitive)
    ]
    private static let calendarName = try! NSRegularExpression(
        pattern: #"^(?:(?:微信图片|微信视频|IMG|VID|Screenshot|MP4|PXL|DSC|TG)[ _-]?)?([0-9]{4})([-_]?)([0-9]{2})\2([0-9]{2})(?:[ T_-]?([0-9]{2})([-.:]?)([0-9]{2})\6([0-9]{2}))?(.*)$"#,
        options: .caseInsensitive)
    private static let dateSuffix = try! NSRegularExpression(
        pattern: #"^(?: *\([0-9]+\)|_[0-9]{1,2}|[_ -][^\d\s].*)*$"#)
    private static let timeSuffix = try! NSRegularExpression(
        pattern: #"^(?:[0-9]{2,3})?(?:$|[ _.\-\(].*)$"#)
    private static let exifPattern = try! NSRegularExpression(
        pattern: #"^([0-9]{4}):([0-9]{2}):([0-9]{2}) ([0-9]{2}):([0-9]{2}):([0-9]{2})$"#)
    private static let knownMediaExtensions: Set<String> = [
        "jpg", "jpeg", "png", "heic", "heif", "webp", "gif", "bmp", "tif", "tiff",
        "mov", "mp4", "m4v", "mkv", "avi", "webm", "flv", "3gp", "ts", "mts"
    ]
    private static let videoContainerPollutionThresholdSeconds: TimeInterval = 86_400

    static func resolve(_ file: ScannedMediaFile, options: ImportOptions) async -> Resolution {
        // Only read source metadata after the duplicate check and before any conversion.
        let zone = TimeZone.current
        let now = Date()
        return await Task.detached(priority: .utility) {
            var embedded: Date?
            var embeddedFromVideo = file.isVideo
            if file.isVideo {
                embedded = await videoDate(file.fileURL, now: now)
            } else {
                embedded = imageDate(file.fileURL, zone: zone, now: now)
                if embedded == nil, let video = file.pairedVideoURL {
                    embedded = await videoDate(video, now: now)
                    embeddedFromVideo = embedded != nil
                }
            }
            return choose(embedded: embedded, filename: file.fileURL.lastPathComponent,
                          modification: file.modificationDate, options: options,
                          isVideo: embeddedFromVideo, now: now, zone: zone)
        }.value
    }

    static func resolveExportedMediaDate(
        fileURL: URL,
        originalFilename: String,
        isVideo: Bool,
        fallbackAssetDate: Date?,
        now: Date = Date(),
        zone: TimeZone = .current
    ) async -> Date? {
        return await Task.detached(priority: .utility) {
            let embedded: Date? = isVideo
                ? await videoDate(fileURL, now: now)
                : imageDate(fileURL, zone: zone, now: now)
            let parsedFilename = filenameDate(originalFilename, now: now, zone: zone)

            if let embedded {
                if isVideo,
                   let fname = parsedFilename,
                   fname <= now,
                   embedded.timeIntervalSince(fname) >= videoContainerPollutionThresholdSeconds {
                    return fname
                }
                return embedded
            }

            if let fname = parsedFilename, fname <= now {
                if let fallback = fallbackAssetDate {
                    if fallback.timeIntervalSince(fname) >= videoContainerPollutionThresholdSeconds {
                        return fname
                    }
                    return fallback
                }
                return fname
            }

            return fallbackAssetDate
        }.value
    }

    static func choose(embedded: Date?, filename: String, modification: Date?, options: ImportOptions,
                       isVideo: Bool = false, now: Date = Date(), zone: TimeZone = .current) -> Resolution {
        let parsedFilename = options.recognizeFilenameDate ? filenameDate(filename, now: now, zone: zone) : nil
        if let embedded {
            if isVideo,
               let fname = parsedFilename,
               fname <= now,
               embedded.timeIntervalSince(fname) >= videoContainerPollutionThresholdSeconds {
                return Resolution(date: fname, source: .filename)
            }
            return Resolution(date: embedded, source: .embedded)
        }
        if let parsedFilename {
            return Resolution(date: parsedFilename, source: .filename)
        }
        if options.useModificationDateFallback, let modification {
            return Resolution(date: modification, source: .modification)
        }
        return Resolution(date: nil, source: .system)
    }

    private static func normalizedStem(for filename: String) -> String {
        var stem = (filename as NSString).deletingPathExtension
        let innerExt = (stem as NSString).pathExtension.lowercased()
        if !innerExt.isEmpty && knownMediaExtensions.contains(innerExt) {
            let stripped = (stem as NSString).deletingPathExtension
            if !stripped.isEmpty {
                stem = stripped
            }
        }
        return stem
    }

    private static func fields(_ regex: NSRegularExpression, _ input: String) -> [String]? {
        let text = input as NSString
        let range = NSRange(location: 0, length: text.length)
        guard let match = regex.firstMatch(in: input, range: range), match.range == range else { return nil }
        return (0..<match.numberOfRanges).map {
            let part = match.range(at: $0)
            return part.location == NSNotFound ? "" : text.substring(with: part)
        }
    }

    static func filenameDate(_ filename: String, now: Date = Date(), zone: TimeZone = .current) -> Date? {
        let stem = normalizedStem(for: filename)
        for pattern in epochPatterns {
            if let f = fields(pattern, stem), let raw = Double(f[1]) {
                let seconds = raw / (f[1].count == 13 ? 1000 : 1)
                guard seconds >= 1_104_537_600, seconds <= now.timeIntervalSince1970 + 86_400 else { return nil }
                return Date(timeIntervalSince1970: seconds)
            }
        }
        guard let f = fields(calendarName, stem) else { return nil }
        let dateOnly = f[5].isEmpty
        let suffix = f[9]
        if dateOnly {
            // Never downgrade a malformed time to noon.
            guard fields(dateSuffix, suffix) != nil else { return nil }
        } else {
            guard fields(timeSuffix, suffix) != nil else { return nil }
        }
        let values = [f[1], f[3], f[4]] + (dateOnly ? ["12", "00", "00"] : [f[5], f[7], f[8]])
        return strictDate(values, zone: zone, now: now, minimumYear: 2000)
    }

    private static func strictDate(_ values: [String], zone: TimeZone, now: Date, minimumYear: Int) -> Date? {
        let v = values.compactMap { Int($0) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        guard v.count == 6, v[0] >= minimumYear, v[0] <= calendar.component(.year, from: now) + 1,
              (1...12).contains(v[1]), (1...31).contains(v[2]),
              (0...23).contains(v[3]), (0...59).contains(v[4]), (0...59).contains(v[5]) else { return nil }
        let components = DateComponents(year: v[0], month: v[1], day: v[2], hour: v[3], minute: v[4], second: v[5])
        guard let date = calendar.date(from: components) else { return nil }
        // Calendar normalizes impossible dates and times in DST gaps.
        let check = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        guard check.year == v[0], check.month == v[1], check.day == v[2],
              check.hour == v[3], check.minute == v[4], check.second == v[5] else { return nil }
        return date
    }

    static func exifDate(_ raw: String, offset: String?, zone: TimeZone, now: Date) -> Date? {
        guard let f = fields(exifPattern, raw.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        var effective = zone
        if let value = offset?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
            let parts = value.dropFirst().split(separator: ":")
            if value == "Z" {
                effective = TimeZone(secondsFromGMT: 0)!
            } else if (value.first == "+" || value.first == "-"), parts.count == 2,
                      let hours = Int(parts[0]), let minutes = Int(parts[1]),
                      (0...14).contains(hours), (0...59).contains(minutes), hours < 14 || minutes == 0,
                      let parsed = TimeZone(secondsFromGMT: (value.first == "-" ? -1 : 1) * (hours * 3600 + minutes * 60)) {
                effective = parsed
            }
        }
        return strictDate(Array(f.dropFirst()), zone: effective, now: now, minimumYear: 1)
    }

    private static func imageDate(_ url: URL, zone: TimeZone, now: Date) -> Date? {
        let options = [kCGImageSourceShouldCache as String: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [String: Any] else { return nil }
        if let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] {
            let pairs = [(kCGImagePropertyExifDateTimeOriginal, kCGImagePropertyExifOffsetTimeOriginal),
                         (kCGImagePropertyExifDateTimeDigitized, kCGImagePropertyExifOffsetTimeDigitized)]
            for (key, offset) in pairs {
                if let raw = exif[key as String] as? String,
                   let date = exifDate(raw, offset: exif[offset as String] as? String, zone: zone, now: now) {
                    return date
                }
            }
        }
        if let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any],
           let raw = tiff[kCGImagePropertyTIFFDateTime as String] as? String,
           let date = exifDate(raw, offset: nil, zone: zone, now: now) {
            return date
        }
        return nil
    }

    private static func videoDate(_ url: URL, now: Date) async -> Date? {
        let asset = AVURLAsset(url: url)
        let allMetadata = (try? await asset.load(.metadata)) ?? []
        let commonMetadata = (try? await asset.load(.commonMetadata)) ?? []

        // Prefer Apple QuickTime creationdate (preserves original capture time & timezone)
        // over generic container creation_time (often overwritten on re-export).
        var candidates: [AVMetadataItem] = []
        candidates.append(contentsOf: allMetadata.filter {
            $0.identifier == .quickTimeMetadataCreationDate
                || ($0.keySpace == .quickTimeMetadata && ($0.key as? String) == "com.apple.quicktime.creationdate")
        })
        candidates.append(contentsOf: allMetadata.filter {
            $0.identifier == .quickTimeUserDataCreationDate
        })
        candidates.append(contentsOf: commonMetadata.filter {
            $0.identifier == .commonIdentifierCreationDate || $0.commonKey == .commonKeyCreationDate
        })
        if let item = try? await asset.load(.creationDate) {
            candidates.append(item)
        }

        for item in candidates {
            var date = try? await item.load(.dateValue)
            if date == nil, let text = try? await item.load(.stringValue) {
                date = parseVideoDateString(text)
            }
            // Ignore unset QuickTime and Unix epoch placeholders.
            if let date, date.timeIntervalSince1970 > 0, date <= now.addingTimeInterval(366 * 86_400) {
                return date
            }
        }
        return nil
    }

    static func parseVideoDateString(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let iso = ISO8601DateFormatter()
        if let d = iso.date(from: trimmed) { return d }
        iso.formatOptions.insert(.withFractionalSeconds)
        if let d = iso.date(from: trimmed) { return d }

        // Handle colon-free QuickTime timezone offsets like "2025-11-29T08:55:53+0800".
        let formats = [
            "yyyy-MM-dd'T'HH:mm:ssZ",
            "yyyy-MM-dd'T'HH:mm:ss.SSSZ",
            "yyyy-MM-dd HH:mm:ssZ",
            "yyyy-MM-dd HH:mm:ss"
        ]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for format in formats {
            formatter.dateFormat = format
            if let d = formatter.date(from: trimmed) { return d }
        }
        return nil
    }
}
