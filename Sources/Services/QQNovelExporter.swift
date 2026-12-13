import Foundation

enum QQNovelExporter {
    struct ExportResult {
        let directoryURL: URL
        let exportedFiles: [URL]
    }

    static var libraryRootDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        return docs.appendingPathComponent("QQ阅读小说", isDirectory: true)
    }

    static func cacheDirectory(for bid: Int) -> URL {
        libraryRootDirectory
            .appendingPathComponent(".cache", isDirectory: true)
            .appendingPathComponent("\(bid)", isDirectory: true)
    }

    static func safeFileName(_ raw: String, fallback: String = "未命名小说") -> String {
        let invalid = CharacterSet(charactersIn: "\\/:*?\"<>|\r\n\t")
        let cleaned = raw
            .components(separatedBy: invalid)
            .joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? fallback : String(cleaned.prefix(80))
    }

    static func exportBook(
        _ book: QQNovelBook,
        chapters: [QQNovelChapterContent],
        format: QQNovelExportFormat,
        vipPolicy: QQNovelVIPPolicy
    ) throws -> ExportResult {
        let fm = FileManager.default
        let folderTitle = book.author.isEmpty
            ? safeFileName(book.title)
            : "\(safeFileName(book.title)) - \(safeFileName(book.author, fallback: "佚名"))"
        let targetDir = libraryRootDirectory.appendingPathComponent(folderTitle, isDirectory: true)
        try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)

        let prepared = prepareChapters(chapters, vipPolicy: vipPolicy)
        let baseName = safeFileName(book.title)
        var outputs: [URL] = []

        if format == .txt || format == .both {
            let txtURL = targetDir.appendingPathComponent("\(baseName).txt")
            let txtContent = buildTXT(book: book, chapters: prepared)
            try txtContent.write(to: txtURL, atomically: true, encoding: .utf8)
            outputs.append(txtURL)
        }

        if format == .epub || format == .both {
            let epubURL = targetDir.appendingPathComponent("\(baseName).epub")
            let epubData = buildEPUBData(book: book, chapters: prepared)
            try epubData.write(to: epubURL, options: .atomic)
            outputs.append(epubURL)
        }

        return ExportResult(directoryURL: targetDir, exportedFiles: outputs)
    }

    static func prepareChapters(_ chapters: [QQNovelChapterContent], vipPolicy: QQNovelVIPPolicy) -> [QQNovelChapterContent] {
        var result: [QQNovelChapterContent] = []
        for var ch in chapters.sorted(by: { $0.cid < $1.cid }) {
            if !ch.isFullAuthorized {
                switch vipPolicy {
                case .skipUnauthorized:
                    continue
                case .keepPreview:
                    if !ch.title.contains("[试读]") {
                        ch.title += " [未订阅仅试读]"
                    }
                    result.append(ch)
                case .stopOnUnauthorized:
                    return result
                }
            } else {
                result.append(ch)
            }
        }
        return result
    }

    static func buildTXT(book: QQNovelBook, chapters: [QQNovelChapterContent]) -> String {
        var lines: [String] = []
        lines.append("书名：\(book.title)")
        if !book.author.isEmpty { lines.append("作者：\(book.author)") }
        if !book.category.isEmpty { lines.append("分类：\(book.category) · \(book.statusLabel)") }
        lines.append("来源：QQ阅读 (BID: \(book.bid))")
        lines.append("导出章节：\(chapters.count) 章")
        if !book.intro.isEmpty {
            lines.append("")
            lines.append("【简介】")
            lines.append(book.intro.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        lines.append("")
        lines.append(String(repeating: "=", count: 32))
        lines.append("")

        for ch in chapters {
            lines.append(ch.title)
            lines.append("")
            let normalized = ch.content
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n\n")
            lines.append(normalized)
            lines.append("")
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    static func buildEPUBData(book: QQNovelBook, chapters: [QQNovelChapterContent]) -> Data {
        let bookUUID = "urn:uuid:\(UUID().uuidString.lowercased())"
        let escTitle = xmlEscape(book.title)
        let escAuthor = xmlEscape(book.author.isEmpty ? "佚名" : book.author)
        let escIntro = xmlEscape(book.intro)

        var entries: [(path: String, data: Data)] = []
        // EPUB spec requires mimetype first and uncompressed
        entries.append(("mimetype", Data("application/epub+zip".utf8)))

        let containerXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles>
            <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
          </rootfiles>
        </container>
        """
        entries.append(("META-INF/container.xml", Data(containerXML.utf8)))

        let css = """
        body { font-family: -apple-system, "PingFang SC", serif; line-height: 1.75; margin: 1.2em; }
        h1, h2 { font-weight: 600; margin-bottom: 0.8em; }
        p { text-indent: 2em; margin: 0.6em 0; }
        """
        entries.append(("OEBPS/style.css", Data(css.utf8)))

        var manifestItems = [
            "<item id=\"css\" href=\"style.css\" media-type=\"text/css\"/>",
            "<item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/>",
            "<item id=\"ncx\" href=\"toc.ncx\" media-type=\"application/x-dtbncx+xml\"/>",
            "<item id=\"intro\" href=\"intro.xhtml\" media-type=\"application/xhtml+xml\"/>"
        ]
        var spineItems = ["<itemref idref=\"intro\"/>"]
        var navLinks = ["<li><a href=\"intro.xhtml\">作品信息</a></li>"]
        var ncxNavPoints = [
            """
            <navPoint id="navPoint-0" playOrder="1">
              <navLabel><text>作品信息</text></navLabel>
              <content src="intro.xhtml"/>
            </navPoint>
            """
        ]

        let introXHTML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="zh-CN">
        <head><meta charset="utf-8"/><title>\(escTitle)</title><link rel="stylesheet" href="style.css"/></head>
        <body>
          <h1>\(escTitle)</h1>
          <p>作者：\(escAuthor)</p>
          <p>分类：\(xmlEscape(book.category)) · \(xmlEscape(book.statusLabel))</p>
          <p>\(escIntro.replacingOccurrences(of: "\n", with: "<br/>"))</p>
        </body>
        </html>
        """
        entries.append(("OEBPS/intro.xhtml", Data(introXHTML.utf8)))

        for (index, ch) in chapters.enumerated() {
            let fileId = "ch\(index + 1)"
            let fileName = "\(fileId).xhtml"
            let escChTitle = xmlEscape(ch.title)
            let paragraphs = ch.content
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .map { "<p>\(xmlEscape($0))</p>" }
                .joined(separator: "\n")

            let xhtml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE html>
            <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="zh-CN">
            <head><meta charset="utf-8"/><title>\(escChTitle)</title><link rel="stylesheet" href="style.css"/></head>
            <body>
              <h2>\(escChTitle)</h2>
              \(paragraphs)
            </body>
            </html>
            """
            entries.append(("OEBPS/\(fileName)", Data(xhtml.utf8)))
            manifestItems.append("<item id=\"\(fileId)\" href=\"\(fileName)\" media-type=\"application/xhtml+xml\"/>")
            spineItems.append("<itemref idref=\"\(fileId)\"/>")
            navLinks.append("<li><a href=\"\(fileName)\">\(escChTitle)</a></li>")
            ncxNavPoints.append("""
            <navPoint id="navPoint-\(index + 1)" playOrder="\(index + 2)">
              <navLabel><text>\(escChTitle)</text></navLabel>
              <content src="\(fileName)"/>
            </navPoint>
            """)
        }

        let navXHTML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="zh-CN">
        <head><meta charset="utf-8"/><title>目录</title></head>
        <body>
          <nav epub:type="toc" id="toc">
            <h1>目录</h1>
            <ol>\(navLinks.joined(separator: "\n"))</ol>
          </nav>
        </body>
        </html>
        """
        entries.append(("OEBPS/nav.xhtml", Data(navXHTML.utf8)))

        let tocNCX = """
        <?xml version="1.0" encoding="UTF-8"?>
        <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
          <head>
            <meta name="dtb:uid" content="\(bookUUID)"/>
            <meta name="dtb:depth" content="1"/>
            <meta name="dtb:totalPageCount" content="0"/>
            <meta name="dtb:maxPageNumber" content="0"/>
          </head>
          <docTitle><text>\(escTitle)</text></docTitle>
          <navMap>\(ncxNavPoints.joined(separator: "\n"))</navMap>
        </ncx>
        """
        entries.append(("OEBPS/toc.ncx", Data(tocNCX.utf8)))

        let opf = """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="BookId">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:identifier id="BookId">\(bookUUID)</dc:identifier>
            <dc:title>\(escTitle)</dc:title>
            <dc:creator>\(escAuthor)</dc:creator>
            <dc:language>zh-CN</dc:language>
            <meta property="dcterms:modified">2026-12-13T00:00:00Z</meta>
          </metadata>
          <manifest>\(manifestItems.joined(separator: "\n"))</manifest>
          <spine toc="ncx">\(spineItems.joined(separator: "\n"))</spine>
        </package>
        """
        entries.append(("OEBPS/content.opf", Data(opf.utf8)))

        return buildStoredZip(entries: entries)
    }

    static func listExportedBooks() -> [QQNovelExportedBook] {
        let fm = FileManager.default
        let root = libraryRootDirectory
        guard let dirs = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var results: [QQNovelExportedBook] = []
        for dir in dirs {
            let rv = try? dir.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
            guard rv?.isDirectory == true else { continue }
            let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles])) ?? []
            let validFiles = files.filter { ["txt", "epub"].contains($0.pathExtension.lowercased()) }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            guard !validFiles.isEmpty else { continue }
            let bytes = validFiles.reduce(Int64(0)) { sum, f in
                let sz = (try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                return sum + Int64(sz)
            }
            results.append(QQNovelExportedBook(
                folderName: dir.lastPathComponent,
                directoryURL: dir,
                files: validFiles,
                updatedAt: rv?.contentModificationDate ?? Date(),
                totalBytes: bytes
            ))
        }
        return results.sorted { $0.updatedAt > $1.updatedAt }
    }

    private static func xmlEscape(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    private static func buildStoredZip(entries: [(path: String, data: Data)]) -> Data {
        var out = Data()
        var central = Data()
        var count: UInt16 = 0

        for entry in entries {
            let nameData = Data(entry.path.utf8)
            let payload = entry.data
            let crc = crc32(payload)
            let size = UInt32(payload.count)
            let offset = UInt32(out.count)

            // Local file header
            out.appendLE(UInt32(0x04034B50))
            out.appendLE(UInt16(20)) // version needed
            out.appendLE(UInt16(0x0800)) // UTF-8 filename flag
            out.appendLE(UInt16(0)) // compression: store (0)
            out.appendLE(UInt16(0)) // mod time
            out.appendLE(UInt16(0)) // mod date
            out.appendLE(crc)
            out.appendLE(size)
            out.appendLE(size)
            out.appendLE(UInt16(nameData.count))
            out.appendLE(UInt16(0)) // extra len
            out.append(nameData)
            out.append(payload)

            // Central directory header
            central.appendLE(UInt32(0x02014B50))
            central.appendLE(UInt16(20)) // version made by
            central.appendLE(UInt16(20)) // version needed
            central.appendLE(UInt16(0x0800)) // UTF-8 flag
            central.appendLE(UInt16(0)) // store
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(crc)
            central.appendLE(size)
            central.appendLE(size)
            central.appendLE(UInt16(nameData.count))
            central.appendLE(UInt16(0)) // extra len
            central.appendLE(UInt16(0)) // comment len
            central.appendLE(UInt16(0)) // disk number
            central.appendLE(UInt16(0)) // internal attrs
            central.appendLE(UInt32(0)) // external attrs
            central.appendLE(offset)
            central.append(nameData)

            count &+= 1
        }

        let centralOffset = UInt32(out.count)
        let centralSize = UInt32(central.count)
        out.append(central)

        // End of central directory
        out.appendLE(UInt32(0x06054B50))
        out.appendLE(UInt16(0))
        out.appendLE(UInt16(0))
        out.appendLE(count)
        out.appendLE(count)
        out.appendLE(centralSize)
        out.appendLE(centralOffset)
        out.appendLE(UInt16(0))

        return out
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                let mask = UInt32(bitPattern: -Int32(crc & 1))
                crc = (crc >> 1) ^ (0xEDB8_8320 & mask)
            }
        }
        return ~crc
    }
}

private extension Data {
    mutating func appendLE(_ value: UInt16) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    mutating func appendLE(_ value: UInt32) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }
}
