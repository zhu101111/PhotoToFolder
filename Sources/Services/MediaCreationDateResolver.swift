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
    private static let epoch = try! NSRegularExpression(
        pattern: #"^(?:mmexport|wx_camera_|microMsg\.)?([0-9]{13}|[0-9]{10})(?: *\([0-9]+\)|_[0-9]+)*$"#,
        options: .caseInsensitive)
    private static let calendarName = try! NSRegularExpression(
        pattern: #"^(?:(?:微信图片|微信视频|IMG|VID|Screenshot|MP4|PXL|DSC)[ _-]?)?([0-9]{4})([-_]?)([0-9]{2})\2([0-9]{2})(?:[ T_-]?([0-9]{2})([-.:]?)([0-9]{2})\6([0-9]{2}))?(.*)$"#,
        options: .caseInsensitive)
    private static let dateSuffix = try! NSRegularExpression(
        pattern: #"^(?: *\([0-9]+\)|_[0-9]{1,2}|[_ -][^\d\s].*)*$"#)
    private static let exifPattern = try! NSRegularExpression(
        pattern: #"^([0-9]{4}):([0-9]{2}):([0-9]{2}) ([0-9]{2}):([0-9]{2}):([0-9]{2})$"#)

    static func resolve(_ file: ScannedMediaFile, options: ImportOptions) async -> Resolution {
        // Only read source metadata after the duplicate check and before any conversion.
        let zone = TimeZone.current
        let now = Date()
        return await Task.detached(priority: .utility) {
            var embedded: Date?
            if file.isVideo {
                embedded = await videoDate(file.fileURL, now: now)
            } else {
                embedded = imageDate(file.fileURL, zone: zone, now: now)
                if embedded == nil, let video = file.pairedVideoURL {
                    embedded = await videoDate(video, now: now)
                }
            }
            return choose(embedded: embedded, filename: file.fileURL.lastPathComponent,
                          modification: file.modificationDate, options: options, now: now, zone: zone)
        }.value
    }

    static func choose(embedded: Date?, filename: String, modification: Date?, options: ImportOptions,
                       now: Date = Date(), zone: TimeZone = .current) -> Resolution {
        if let embedded { return Resolution(date: embedded, source: .embedded) }
        if options.recognizeFilenameDate, let date = filenameDate(filename, now: now, zone: zone) {
            return Resolution(date: date, source: .filename)
        }
        if options.useModificationDateFallback, let modification {
            return Resolution(date: modification, source: .modification)
        }
        return Resolution(date: nil, source: .system)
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
        let stem = (filename as NSString).deletingPathExtension
        if let f = fields(epoch, stem), let raw = Double(f[1]) {
            let seconds = raw / (f[1].count == 13 ? 1000 : 1)
            guard seconds >= 1_104_537_600, seconds <= now.timeIntervalSince1970 + 86_400 else { return nil }
            return Date(timeIntervalSince1970: seconds)
        }
        guard let f = fields(calendarName, stem) else { return nil }
        let dateOnly = f[5].isEmpty
        let suffix = f[9]
        if dateOnly {
            // Never downgrade a malformed time to noon.
            guard fields(dateSuffix, suffix) != nil else { return nil }
        } else if let first = suffix.first, !"_-. (".contains(first) {
            return nil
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
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [String: Any],
              let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] else { return nil }
        let pairs = [(kCGImagePropertyExifDateTimeOriginal, kCGImagePropertyExifOffsetTimeOriginal),
                     (kCGImagePropertyExifDateTimeDigitized, kCGImagePropertyExifOffsetTimeDigitized)]
        for (key, offset) in pairs {
            if let raw = exif[key as String] as? String,
               let date = exifDate(raw, offset: exif[offset as String] as? String, zone: zone, now: now) {
                return date
            }
        }
        return nil
    }

    private static func videoDate(_ url: URL, now: Date) async -> Date? {
        let asset = AVURLAsset(url: url)
        let metadata = (try? await asset.load(.commonMetadata)) ?? []
        var candidates = metadata.filter {
            $0.identifier == .commonIdentifierCreationDate || $0.commonKey == .commonKeyCreationDate
        }
        if let item = try? await asset.load(.creationDate) { candidates.append(item) }
        for item in candidates {
            var date = try? await item.load(.dateValue)
            if date == nil, let text = try? await item.load(.stringValue) {
                let parser = ISO8601DateFormatter()
                date = parser.date(from: text)
                if date == nil {
                    parser.formatOptions.insert(.withFractionalSeconds)
                    date = parser.date(from: text)
                }
            }
            // Ignore unset QuickTime and Unix epoch placeholders.
            if let date, date.timeIntervalSince1970 > 0, date <= now.addingTimeInterval(366 * 86_400) {
                return date
            }
        }
        return nil
    }
}
