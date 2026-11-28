import AppKit
import AVFoundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

// File conversion using only what ships with macOS: ImageIO, PDFKit, AVFoundation,
// and the `afconvert` / `textutil` command-line tools.

enum FileKind { case image, video, audio, document }

struct TargetFormat: Equatable {
    let ext: String      // lower-case file extension of the output
    let title: String    // what the wheel shows
}

struct ConvertError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

enum Converter {
    private static let documentExts: Set<String> = ["txt", "rtf", "rtfd", "html", "htm", "doc", "docx", "odt", "webarchive"]

    /// jpeg → jpg and friends, so "already in that format" can be detected.
    static func canonical(_ ext: String) -> String {
        switch ext.lowercased() {
        case "jpeg", "jpe": return "jpg"
        case "tif": return "tiff"
        case "htm": return "html"
        case "aif", "aifc": return "aiff"
        case "heif": return "heic"
        default: return ext.lowercased()
        }
    }

    static func kind(of url: URL) -> FileKind? {
        let ext = url.pathExtension.lowercased()
        if documentExts.contains(ext) { return .document }
        guard let t = UTType(filenameExtension: ext) else { return nil }
        if t.conforms(to: .image) || t.conforms(to: .pdf) { return .image }
        if t.conforms(to: .audio) { return .audio }
        if t.conforms(to: .movie) || t.conforms(to: .video) { return .video }
        return nil
    }

    static func targets(for kind: FileKind, sources: [URL]) -> [TargetFormat] {
        let all: [TargetFormat]
        switch kind {
        case .image:
            all = [("jpg", "JPG"), ("png", "PNG"), ("heic", "HEIC"), ("tiff", "TIFF"),
                   ("gif", "GIF"), ("bmp", "BMP"), ("pdf", "PDF")].map(TargetFormat.init)
        case .video:
            all = [("mp4", "MP4"), ("mov", "MOV"), ("m4v", "M4V"), ("m4a", "只取聲音 M4A")].map(TargetFormat.init)
        case .audio:
            all = [("m4a", "M4A"), ("wav", "WAV"), ("aiff", "AIFF"), ("caf", "CAF")].map(TargetFormat.init)
        case .document:
            all = [("docx", "DOCX"), ("pdf", "PDF"), ("rtf", "RTF"), ("txt", "TXT"),
                   ("html", "HTML"), ("odt", "ODT"), ("doc", "DOC")].map(TargetFormat.init)
        }
        // Leave out a format every dropped file already has.
        let have = Set(sources.map { canonical($0.pathExtension) })
        return all.filter { !(have.count == 1 && have.contains($0.ext)) }
    }

    /// Icon for a format slot on the wheel: a tile with the extension in large type,
    /// readable at a glance (the system document icons only carry a tiny label).
    static func icon(for ext: String) -> NSImage {
        // Compress / extract get a symbol instead of text: a zipped document, and a box being unpacked.
        let symbol: String? = ext == Archiver.compressKey ? "doc.zipper"
            : ext == Archiver.extractKey ? "shippingbox.and.arrow.backward.fill"
            : ext == Archiver.previewKey ? "eye" : nil
        let text = ext.uppercased()
        return NSImage(size: NSSize(width: 128, height: 128), flipped: false) { rect in
            let tile = rect.insetBy(dx: 10, dy: 10)
            let path = NSBezierPath(roundedRect: tile, xRadius: 26, yRadius: 26)
            NSGradient(starting: NSColor(white: 1, alpha: 1), ending: NSColor(white: 0.88, alpha: 1))?.draw(in: path, angle: -90)
            NSColor(white: 0, alpha: 0.12).setStroke()
            path.lineWidth = 1
            path.stroke()
            if let symbol, let sym = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 46, weight: .bold)
                    .applying(.init(paletteColors: [NSColor(white: 0.13, alpha: 1)]))) {
                let sz = sym.size
                sym.draw(in: NSRect(x: rect.midX - sz.width / 2, y: rect.midY - sz.height / 2,
                                    width: sz.width, height: sz.height))
                return true
            }
            // Start big and shrink until the label fits the tile (CJK and "TAR.GZ" are wide).
            var size: CGFloat = 40
            var str = NSAttributedString()
            repeat {
                str = NSAttributedString(string: text, attributes: [
                    .font: NSFont.systemFont(ofSize: size, weight: .heavy),
                    .foregroundColor: NSColor(white: 0.13, alpha: 1),
                    .kern: -0.5,
                ])
                size -= 1
            } while str.size().width > tile.width - 18 && size > 12
            let s = str.size()
            str.draw(at: NSPoint(x: rect.midX - s.width / 2, y: rect.midY - s.height / 2))
            return true
        }
    }

    /// "name.ext" next to the source; "name 2.ext", "name 3.ext"… if that is taken. Never overwrites.
    static func outputURL(for source: URL, ext: String, suffix: String = "") -> URL {
        let dir = source.deletingLastPathComponent()
        let base = source.deletingPathExtension().lastPathComponent + suffix
        var candidate = dir.appendingPathComponent(base).appendingPathExtension(ext)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(base) \(n)").appendingPathExtension(ext)
            n += 1
        }
        return candidate
    }

    /// Converts one file. Returns the files written. Safe to call off the main thread.
    static func convert(_ source: URL, to ext: String) throws -> [URL] {
        guard let kind = kind(of: source) else { throw ConvertError(message: "不支援的檔案類型") }
        switch kind {
        case .image: return try convertImage(source, to: ext)
        case .video: return [try convertVideo(source, to: ext)]
        case .audio: return [try convertAudio(source, to: ext)]
        case .document: return [try convertDocument(source, to: ext)]
        }
    }

    // MARK: Images

    private static func convertImage(_ source: URL, to ext: String) throws -> [URL] {
        var pages: [CGImage] = []
        if canonical(source.pathExtension) == "svg" {
            // ImageIO can't read SVG, but AppKit can (macOS 14+).
            guard let svg = NSImage(contentsOf: source), svg.size.width > 0, svg.size.height > 0 else {
                throw ConvertError(message: "無法讀取 SVG")
            }
            if ext == "pdf" { return [try svgToPDF(svg, source)] }   // stays vector
            guard let img = rasterize(svg) else { throw ConvertError(message: "無法繪製 SVG") }
            pages.append(img)
        } else if canonical(source.pathExtension) == "pdf" {
            guard let doc = PDFDocument(url: source), doc.pageCount > 0 else {
                throw ConvertError(message: "無法讀取 PDF")
            }
            for i in 0..<doc.pageCount {
                guard let page = doc.page(at: i), let img = render(page) else { continue }
                pages.append(img)
            }
        } else {
            guard let src = CGImageSourceCreateWithURL(source as CFURL, nil) else {
                throw ConvertError(message: "無法讀取圖片")
            }
            // Decoding through the thumbnail API at full size bakes in the EXIF rotation.
            let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
            let w = props?[kCGImagePropertyPixelWidth] as? Int ?? 0
            let h = props?[kCGImagePropertyPixelHeight] as? Int ?? 0
            let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                         kCGImageSourceCreateThumbnailWithTransform: true,
                                         kCGImageSourceThumbnailMaxPixelSize: max(w, h, 1)]
            guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
                    ?? CGImageSourceCreateImageAtIndex(src, 0, nil) else {
                throw ConvertError(message: "無法解碼圖片")
            }
            pages.append(img)
        }
        guard !pages.isEmpty else { throw ConvertError(message: "沒有可轉換的內容") }
        guard let type = UTType(filenameExtension: ext) else { throw ConvertError(message: "未知的格式") }

        var written: [URL] = []
        let noAlpha = ["jpg", "bmp", "pdf"].contains(ext)
        for (i, page) in pages.enumerated() {
            let img = noAlpha ? flattenOnWhite(page) : page
            let out = outputURL(for: source, ext: ext, suffix: pages.count > 1 ? "-\(i + 1)" : "")
            guard let dest = CGImageDestinationCreateWithURL(out as CFURL, type.identifier as CFString, 1, nil) else {
                throw ConvertError(message: "這台 Mac 無法輸出 \(ext.uppercased())")
            }
            CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { throw ConvertError(message: "寫入 \(ext.uppercased()) 失敗") }
            written.append(out)
        }
        return written
    }

    /// SVG → bitmap: 4× its own size, long side kept between 1024 and 4096 px. Transparent background.
    private static func rasterize(_ svg: NSImage) -> CGImage? {
        let s = svg.size
        let long = max(s.width, s.height)
        let scale = min(max(4, 1024 / long), 4096 / long)
        let w = Int((s.width * scale).rounded()), h = Int((s.height * scale).rounded())
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        svg.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    /// SVG → PDF without rasterising, so it stays sharp at any size.
    private static func svgToPDF(_ svg: NSImage, _ source: URL) throws -> URL {
        let out = outputURL(for: source, ext: "pdf")
        var box = CGRect(origin: .zero, size: svg.size)
        guard let ctx = CGContext(out as CFURL, mediaBox: &box, nil) else { throw ConvertError(message: "寫入 PDF 失敗") }
        ctx.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        svg.draw(in: box)
        NSGraphicsContext.restoreGraphicsState()
        ctx.endPDFPage()
        ctx.closePDF()
        return out
    }

    private static func render(_ page: PDFPage) -> CGImage? {
        let box = page.bounds(for: .mediaBox)
        let scale: CGFloat = 2   // 144 dpi
        let w = Int((box.width * scale).rounded()), h = Int((box.height * scale).rounded())
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(.white)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: ctx)
        return ctx.makeImage()
    }

    private static func flattenOnWhite(_ img: CGImage) -> CGImage {
        switch img.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return img
        default: break
        }
        guard let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return img }
        let r = CGRect(x: 0, y: 0, width: img.width, height: img.height)
        ctx.setFillColor(.white)
        ctx.fill(r)
        ctx.draw(img, in: r)
        return ctx.makeImage() ?? img
    }

    // MARK: Video

    private static func convertVideo(_ source: URL, to ext: String) throws -> URL {
        let asset = AVURLAsset(url: source)
        let fileType: AVFileType
        var presets: [String]
        switch ext {
        case "mp4": fileType = .mp4; presets = [AVAssetExportPresetPassthrough, AVAssetExportPresetHighestQuality]
        case "mov": fileType = .mov; presets = [AVAssetExportPresetPassthrough, AVAssetExportPresetHighestQuality]
        case "m4v": fileType = .m4v; presets = [AVAssetExportPresetHighestQuality]
        case "m4a": fileType = .m4a; presets = [AVAssetExportPresetAppleM4A]
        default: throw ConvertError(message: "未知的影片格式")
        }
        if ext == "m4a", asset.tracks(withMediaType: .audio).isEmpty {
            throw ConvertError(message: "這個影片沒有聲音")
        }
        var lastError = "無法轉換這個影片"
        // Passthrough (no re-encoding) first where the container allows it, then a real re-encode.
        for preset in presets {
            guard let session = AVAssetExportSession(asset: asset, presetName: preset),
                  session.supportedFileTypes.contains(fileType) else { continue }
            let out = outputURL(for: source, ext: ext)
            session.outputURL = out
            session.outputFileType = fileType
            let done = DispatchSemaphore(value: 0)
            session.exportAsynchronously { done.signal() }
            done.wait()
            if session.status == .completed { return out }
            lastError = session.error?.localizedDescription ?? lastError
            try? FileManager.default.removeItem(at: out)
        }
        throw ConvertError(message: lastError)
    }

    // MARK: Audio

    private static func convertAudio(_ source: URL, to ext: String) throws -> URL {
        let args: [String]
        switch ext {
        case "m4a": args = ["-f", "m4af", "-d", "aac"]
        case "wav": args = ["-f", "WAVE", "-d", "LEI16"]
        case "aiff": args = ["-f", "AIFF", "-d", "BEI16"]
        case "caf": args = ["-f", "caff", "-d", "LEI16"]
        default: throw ConvertError(message: "未知的聲音格式")
        }
        let out = outputURL(for: source, ext: ext)
        try run("/usr/bin/afconvert", args + [source.path, out.path], cleanup: out)
        return out
    }

    // MARK: Documents

    private static func convertDocument(_ source: URL, to ext: String) throws -> URL {
        let out = outputURL(for: source, ext: ext)
        if ext == "pdf" {
            var failure: Error?
            let work = {
                do { try printToPDF(source, out) } catch { failure = error }
            }
            if Thread.isMainThread { work() } else { DispatchQueue.main.sync(execute: work) }
            if let failure { throw failure }
            return out
        }
        try run("/usr/bin/textutil", ["-convert", ext, "-output", out.path, source.path], cleanup: out)
        return out
    }

    /// Lays the document out on A4 pages and saves it as PDF. Main thread only.
    private static func printToPDF(_ source: URL, _ out: URL) throws {
        let text = try NSAttributedString(url: source, options: [:], documentAttributes: nil)
        let info = NSPrintInfo()
        info.paperSize = NSSize(width: 595, height: 842)
        info.topMargin = 56; info.bottomMargin = 56; info.leftMargin = 56; info.rightMargin = 56
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = out
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 595 - 112, height: 842 - 112))
        view.textStorage?.setAttributedString(text)
        view.sizeToFit()
        let op = NSPrintOperation(view: view, printInfo: info)
        op.showsPrintPanel = false
        op.showsProgressPanel = false
        guard op.run(), FileManager.default.fileExists(atPath: out.path) else {
            throw ConvertError(message: "無法輸出 PDF")
        }
    }

    // MARK: Helpers

    private static func run(_ tool: String, _ args: [String], cleanup: URL) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let err = Pipe()
        p.standardError = err
        p.standardOutput = Pipe()
        try p.run()
        let data = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        if p.terminationStatus != 0 || !FileManager.default.fileExists(atPath: cleanup.path) {
            try? FileManager.default.removeItem(at: cleanup)
            let msg = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw ConvertError(message: msg.isEmpty ? "轉換失敗" : String(msg.prefix(80)))
        }
    }
}
