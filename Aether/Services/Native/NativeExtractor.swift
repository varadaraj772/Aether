import AppKit
import CryptoKit
import Foundation
import PDFKit
import Vision

struct ExtractedDocument {
    let text: String
    let fileKind: String
    let extractionStatus: String
    let sha256: String
    let sizeBytes: Int64
    let modifiedAt: TimeInterval
    /// Per-page text for PDFs (1-based page numbers); nil for other formats.
    var pages: [(page: Int, text: String)]? = nil
}

enum NativeExtractor {
    static let maxTextBytes = 10 * 1024 * 1024
    static let chunkSize = 1200
    static let chunkOverlap = 200

    static let defaultIgnoredDirs: Set<String> = [
        ".git", ".hg", ".svn", "node_modules", ".venv", "venv", "__pycache__",
        ".build", "build", "DerivedData", ".DS_Store", ".Trash",
    ]

    static let textExtensions: Set<String> = [
        "txt", "md", "markdown", "rst", "log", "csv", "tsv", "json", "jsonl",
        "yaml", "yml", "toml", "xml", "html", "htm", "css", "scss", "sql",
        "py", "swift", "js", "jsx", "ts", "tsx", "rs", "go", "java", "kt",
        "c", "cpp", "cc", "h", "hpp", "m", "mm", "rb", "php", "sh", "zsh",
        "bash", "r", "scala", "vue", "svelte", "eml", "tex", "ini", "cfg",
        "conf", "env", "gitignore",
    ]

    static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "tiff", "tif", "bmp", "gif", "heic",
    ]

    static let officeExtensions: Set<String> = ["docx", "xlsx", "pptx"]

    static func isSupportedFile(at url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ext == "pdf" || ext == "rtf" { return true }
        if textExtensions.contains(ext) || imageExtensions.contains(ext) || officeExtensions.contains(ext) {
            return true
        }
        return false
    }

    static func extract(url: URL) -> ExtractedDocument? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
              values.isRegularFile == true
        else { return nil }

        let size = Int64(values.fileSize ?? 0)
        let mtime = values.contentModificationDate?.timeIntervalSince1970 ?? 0
        guard let hash = sha256Hex(url: url) else { return nil }

        let ext = url.pathExtension.lowercased()
        var text = ""
        var kind = "text"
        var status = "ok"
        var pdfPages: [(page: Int, text: String)]?

        if ext == "pdf" {
            kind = "pdf"
            let (pages, ocrUsed) = extractPDFPages(url: url)
            pdfPages = pages
            text = pages.map(\.text).joined(separator: "\n\n")
            status = ocrUsed ? "ocr" : "ok"
        } else if ext == "rtf" {
            kind = "rtf"
            text = extractRTF(url: url)
        } else if officeExtensions.contains(ext) {
            kind = ext
            guard size <= 50 * 1024 * 1024 else { return nil }
            text = extractOffice(url: url, ext: ext)
        } else if imageExtensions.contains(ext) {
            kind = "image"
            text = ocrImage(url: url)
            status = "ocr"
        } else if textExtensions.contains(ext) {
            kind = "text"
            guard size <= maxTextBytes, let raw = extractPlainText(url: url) else {
                return nil
            }
            text = raw
        } else {
            return nil
        }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty && kind != "image" {
            return nil
        }

        // For images with no OCR text, keep filename searchable.
        let finalText = trimmed.isEmpty ? url.lastPathComponent : text

        return ExtractedDocument(
            text: finalText,
            fileKind: kind,
            extractionStatus: status,
            sha256: hash,
            sizeBytes: size,
            modifiedAt: mtime,
            pages: pdfPages
        )
    }

    /// Chunks that never span pages. Non-paged documents use page 0 (unknown).
    static func chunkTextWithPages(_ doc: ExtractedDocument) -> [(chunk: String, page: Int)] {
        guard let pages = doc.pages, !pages.isEmpty else {
            return chunkText(doc.text).map { ($0, 0) }
        }
        let result = pages.flatMap { entry in chunkText(entry.text).map { (chunk: $0, page: entry.page) } }
        return result.isEmpty ? chunkText(doc.text).map { ($0, 0) } : result
    }

    static func chunkText(_ text: String) -> [String] {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return [] }
        if cleaned.count <= chunkSize { return [cleaned] }

        var chunks: [String] = []
        var start = cleaned.startIndex
        while start < cleaned.endIndex {
            let end = cleaned.index(start, offsetBy: chunkSize, limitedBy: cleaned.endIndex) ?? cleaned.endIndex
            let slice = String(cleaned[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !slice.isEmpty {
                chunks.append(slice)
            }
            if end == cleaned.endIndex { break }
            let step = max(1, chunkSize - chunkOverlap)
            start = cleaned.index(start, offsetBy: step, limitedBy: cleaned.endIndex) ?? cleaned.endIndex
        }
        return chunks
    }

    static func sha256Hex(url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let data = handle.readData(ofLength: 262_144)
            if data.isEmpty { break }
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func extractPlainText(url: URL) -> String? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        if data.prefix(8192).contains(0) { return nil } // Reject binary files
        return String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .utf16)
            ?? String(data: data, encoding: .isoLatin1)
    }

    private static func extractRTF(url: URL) -> String {
        guard let attr = try? NSAttributedString(
            url: url,
            options: [.documentType: NSAttributedString.DocumentType.rtf],
            documentAttributes: nil
        ) else { return "" }
        return attr.string
    }

    private static func extractPDFPages(url: URL) -> ([(page: Int, text: String)], Bool) {
        guard let doc = PDFDocument(url: url) else { return ([], false) }
        var pages: [(page: Int, text: String)] = []
        var usedOCR = false
        var ocrPages = 0
        let maxOCRPages = 40
        let fastOCR = doc.pageCount > 10

        for index in 0..<doc.pageCount {
            autoreleasepool {
                guard let page = doc.page(at: index) else { return }
                let raw = (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if raw.count >= 20 {
                    pages.append((index + 1, raw))
                } else if ocrPages < maxOCRPages, let ocr = ocrPDFPage(page, fast: fastOCR), !ocr.isEmpty {
                    pages.append((index + 1, ocr))
                    usedOCR = true
                    ocrPages += 1
                } else if !raw.isEmpty {
                    pages.append((index + 1, raw))
                }
            }
        }
        return (pages, usedOCR)
    }

    private static func ocrPDFPage(_ page: PDFPage, fast: Bool) -> String? {
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let scale: CGFloat = fast ? 1.25 : 2.0
        let width = Int(bounds.width * scale)
        let height = Int(bounds.height * scale)
        guard width > 0, height > 0, width < 8000, height < 8000 else { return nil }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: ctx)

        guard let cgImage = ctx.makeImage() else { return nil }
        return recognizeText(in: cgImage, fast: fast)
    }

    private static func ocrImage(url: URL) -> String {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return "" }
        return recognizeText(in: cgImage, fast: false) ?? ""
    }

    private static func recognizeText(in cgImage: CGImage, fast: Bool) -> String? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = fast ? .fast : .accurate
        request.usesLanguageCorrection = !fast
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try? handler.perform([request])
        let observations = request.results ?? []
        let lines = observations.compactMap { $0.topCandidates(1).first?.string }
        let joined = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return joined.isEmpty ? nil : joined
    }

    private static func extractOffice(url: URL, ext: String) -> String {
        switch ext {
        case "docx":
            guard let data = unzipEntry(zipPath: url.path, entry: "word/document.xml") else { return "" }
            return XMLTextExtractor.extract(data: data)
        case "pptx":
            let entries = listZipEntries(zipPath: url.path)
                .filter { $0.hasPrefix("ppt/slides/slide") && $0.hasSuffix(".xml") }
                .sorted()
            return entries.compactMap { entry in
                unzipEntry(zipPath: url.path, entry: entry).map { XMLTextExtractor.extract(data: $0) }
            }.joined(separator: "\n\n")
        case "xlsx":
            let entries = listZipEntries(zipPath: url.path)
            var parts: [String] = []
            if entries.contains("xl/sharedStrings.xml"),
               let shared = unzipEntry(zipPath: url.path, entry: "xl/sharedStrings.xml")
            {
                parts.append(XMLTextExtractor.extract(data: shared))
            }
            let sheets = entries.filter { $0.hasPrefix("xl/worksheets/sheet") && $0.hasSuffix(".xml") }.sorted()
            for sheet in sheets {
                if let data = unzipEntry(zipPath: url.path, entry: sheet) {
                    parts.append(XMLTextExtractor.extract(data: data))
                }
            }
            return parts.joined(separator: "\n")
        default:
            return ""
        }
    }

    private static func listZipEntries(zipPath: String) -> [String] {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        proc.arguments = ["-Z1", zipPath]
        proc.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        guard (try? proc.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0, let out = String(data: data, encoding: .utf8) else { return [] }
        return out.components(separatedBy: .newlines).filter { !$0.isEmpty }
    }

    private static func unzipEntry(zipPath: String, entry: String) -> Data? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        proc.arguments = ["-p", zipPath, entry]
        proc.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        guard (try? proc.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        return proc.terminationStatus == 0 ? data : nil
    }
}

private final class XMLTextExtractor: NSObject, XMLParserDelegate {
    private var buffer = ""
    private var current = ""

    static func extract(data: Data) -> String {
        let extractor = XMLTextExtractor()
        let parser = XMLParser(data: data)
        parser.delegate = extractor
        parser.parse()
        return extractor.buffer.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        current += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            if !buffer.isEmpty { buffer += " " }
            buffer += trimmed
        }
        current = ""
        if elementName == "w:p" || elementName == "a:p" || elementName == "row" || elementName == "si" {
            if !buffer.hasSuffix("\n") { buffer += "\n" }
        }
    }
}
