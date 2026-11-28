import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// One file or folder inside an archive, as a tree for the preview window.
final class ArchiveNode: Identifiable {
    let id: String          // full path inside the archive
    let name: String
    var isDir: Bool
    var size: Int64 = 0
    var date = ""
    var children: [ArchiveNode]?

    init(path: String, name: String, isDir: Bool) {
        id = path; self.name = name; self.isDir = isDir
        if isDir { children = [] }
    }

    /// Size of a folder = everything inside it.
    var totalSize: Int64 { isDir ? (children ?? []).reduce(0) { $0 + $1.totalSize } : size }
    var fileCount: Int { isDir ? (children ?? []).reduce(0) { $0 + $1.fileCount } : 1 }
}

extension Archiver {
    /// Lists an archive's contents with `tar -tvf` (libarchive reads zip, 7z, rar, tar.* …).
    static func list(_ archive: URL) throws -> [ArchiveNode] {
        let p = Process()
        p.environment = Archiver.utf8Environment
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        p.arguments = ["-tvf", archive.path]
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            let msg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw ConvertError(message: msg.isEmpty ? "無法讀取壓縮檔" : String(msg.prefix(80)))
        }
        let text = String(decoding: data, as: UTF8.self)
        // "-rw-r--r--  0 user  staff   1234 Nov 17 22:11 path/to/file"
        let re = try NSRegularExpression(pattern: #"^(\S+)\s+\d+\s+\S+\s+\S+\s+(\d+)\s+(\S+\s+\d+\s+\S+)\s(.+)$"#)

        let root = ArchiveNode(path: "", name: "", isDir: true)
        var nodes: [String: ArchiveNode] = ["": root]
        func folder(_ path: String) -> ArchiveNode {
            if let n = nodes[path] { n.isDir = true; if n.children == nil { n.children = [] }; return n }
            let parentPath = (path as NSString).deletingLastPathComponent
            let n = ArchiveNode(path: path, name: (path as NSString).lastPathComponent, isDir: true)
            nodes[path] = n
            folder(parentPath).children?.append(n)
            return n
        }
        for line in text.split(separator: "\n") {
            let s = String(line)
            guard let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
                  let permR = Range(m.range(at: 1), in: s), let sizeR = Range(m.range(at: 2), in: s),
                  let dateR = Range(m.range(at: 3), in: s), let nameR = Range(m.range(at: 4), in: s) else { continue }
            var path = String(s[nameR])
            let isDir = s[permR].hasPrefix("d") || path.hasSuffix("/")
            while path.hasSuffix("/") { path.removeLast() }
            // Skip macOS metadata that Finder hides anyway.
            let leaf = (path as NSString).lastPathComponent
            if path.isEmpty || path.hasPrefix("__MACOSX") || leaf.hasPrefix("._") || leaf == ".DS_Store" { continue }
            if isDir {
                folder(path).date = String(s[dateR])
            } else {
                let n = ArchiveNode(path: path, name: leaf, isDir: false)
                n.size = Int64(s[sizeR]) ?? 0
                n.date = String(s[dateR])
                nodes[path] = n
                folder((path as NSString).deletingLastPathComponent).children?.append(n)
            }
        }
        func sort(_ n: ArchiveNode) {
            n.children?.sort { a, b in
                a.isDir != b.isDir ? a.isDir : a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
            n.children?.forEach(sort)
        }
        sort(root)
        return root.children ?? []
    }
}

// MARK: - Thumbnails

/// Pulls one image out of the archive into memory (`tar -xOf`, nothing written to disk)
/// and shrinks it to a thumbnail. One at a time, cached per archive + path.
enum ArchiveThumbnails {
    private static let queue = DispatchQueue(label: "ringdeck.thumbs", qos: .userInitiated, attributes: .concurrent)
    private static let limit = DispatchSemaphore(value: 3)
    private static var cache: [String: NSImage] = [:]
    private static var pixelSizes: [String: CGSize] = [:]
    private static let lock = NSLock()
    static let imageExts: Set<String> = ["jpg", "jpeg", "png", "gif", "heic", "heif", "tif", "tiff", "bmp", "webp", "ico", "icns",
                                         "pdf", "ai", "eps", "svg"]
    /// Skip very large entries: the whole file has to be decompressed to show it.
    static let maxBytes: Int64 = 100 * 1024 * 1024

    static func canPreview(_ node: ArchiveNode) -> Bool {
        !node.isDir && node.size <= maxBytes && imageExts.contains((node.name as NSString).pathExtension.lowercased())
    }

    /// The image's real pixel size, once a thumbnail of it has been made.
    static func pixelSize(_ archive: URL, _ path: String) -> CGSize? {
        lock.lock(); defer { lock.unlock() }
        return pixelSizes[archive.path + "|" + path]
    }

    static func load(_ archive: URL, _ path: String, maxPixel: Int = 96, done: @escaping (NSImage?) -> Void) {
        let key = "\(archive.path)|\(path)|\(maxPixel)"
        lock.lock(); let hit = cache[key]; lock.unlock()
        if let hit { done(hit); return }
        queue.async {
            limit.wait()
            defer { limit.signal() }
            let p = Process()
            p.environment = Archiver.utf8Environment
            p.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            // --fast-read: stop at the first match instead of scanning the whole archive.
            // tar treats the name as a pattern, so escape * ? [ ] and backslash.
            var pattern = ""
            for ch in path { if "*?[]\\".contains(ch) { pattern.append("\\") }; pattern.append(ch) }
            p.arguments = ["-xOf", archive.path, "--fast-read", pattern]
            let out = Pipe()
            p.standardOutput = out
            p.standardError = Pipe()
            var img: NSImage?
            if (try? p.run()) != nil {
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                let ext = (path as NSString).pathExtension.lowercased()
                if ext == "eps" || ext == "pdf" || ext == "ai" || ext == "svg" {
                    img = VectorThumbnail.make(data, ext: ext, maxPixel: maxPixel)
                } else if let src = CGImageSourceCreateWithData(data as CFData, nil) {
                    if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                       let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int {
                        lock.lock(); pixelSizes[archive.path + "|" + path] = CGSize(width: w, height: h); lock.unlock()
                    }
                    if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                    ] as CFDictionary) {
                        img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                    }
                }
            }
            if let img { lock.lock(); cache[key] = img; lock.unlock() }
            DispatchQueue.main.async { done(img) }
        }
    }
}

/// File icon that turns into the real picture once its thumbnail has been read.
struct ArchiveIconView: View {
    let archive: URL
    let node: ArchiveNode
    let fallback: NSImage
    var side: CGFloat = 28
    var maxPixel = 96
    var onLoad: (() -> Void)?
    @State private var thumb: NSImage?

    var body: some View {
        Group {
            if let thumb {
                Image(nsImage: thumb).resizable().aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: side > 40 ? 4 : 2))
                    .shadow(color: .black.opacity(side > 40 ? 0.25 : 0), radius: 3, y: 1)
            } else {
                Image(nsImage: fallback).resizable().aspectRatio(contentMode: .fit)
            }
        }
        .frame(width: side, height: side)
        .onAppear {
            guard thumb == nil, ArchiveThumbnails.canPreview(node) else { return }
            ArchiveThumbnails.load(archive, node.id, maxPixel: maxPixel) { thumb = $0; onLoad?() }
        }
    }
}

/// Thumbnails for vector files, which ImageIO can't read.
enum VectorThumbnail {
    static func make(_ data: Data, ext: String, maxPixel: Int) -> NSImage? {
        if ext == "eps" {
            if let tiff = dosEPSPreview(data), let img = raster(tiff, maxPixel) { return img }
            return ghostscript(data, maxPixel)
        }
        // SVG icons are often black on transparent, invisible in dark mode: put them on white, like a page.
        if ext == "svg" { return NSImage(data: data).flatMap { scaled($0, maxPixel, onWhite: true) } }
        // PDF, and Illustrator files saved with PDF compatibility (the default).
        if data.starts(with: Array("%PDF".utf8)), let pdf = NSImage(data: data) { return scaled(pdf, maxPixel) }
        // Older .ai files are PostScript inside.
        return ext == "ai" ? ghostscript(data, maxPixel) : nil
    }

    /// "DOS EPS" files carry a ready-made TIFF preview; its offset and length sit in the header.
    private static func dosEPSPreview(_ d: Data) -> Data? {
        guard d.count > 30, d.starts(with: [0xC5, 0xD0, 0xD3, 0xC6]) else { return nil }
        func u32(_ at: Int) -> Int { d.subdata(in: at..<at + 4).withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) } }
        let off = u32(20), len = u32(24)
        guard off > 0, len > 0, off + len <= d.count else { return nil }
        return d.subdata(in: off..<off + len)
    }

    private static func raster(_ data: Data, _ maxPixel: Int) -> NSImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixel,
              ] as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    private static func scaled(_ image: NSImage, _ maxPixel: Int, onWhite: Bool = false) -> NSImage? {
        let s = image.size
        guard s.width > 0, s.height > 0 else { return nil }
        let k = CGFloat(maxPixel) / max(s.width, s.height)
        let size = NSSize(width: (s.width * k).rounded(), height: (s.height * k).rounded())
        return NSImage(size: size, flipped: false) { r in
            if onWhite { NSColor.white.setFill(); r.fill() }
            image.draw(in: r)
            return true
        }
    }

    /// Ghostscript, if installed (Homebrew or MacPorts): macOS itself no longer reads PostScript.
    static var ghostscriptPath: String? {
        if ProcessInfo.processInfo.environment["RINGDECK_NO_GS"] != nil { return nil }   // for testing the hint
        return ["/opt/homebrew/bin/gs", "/usr/local/bin/gs", "/opt/local/bin/gs"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func ghostscript(_ data: Data, _ maxPixel: Int) -> NSImage? {
        guard let gs = ghostscriptPath else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: gs)
        // Fit the drawing into a maxPixel square, transparent background, read from stdin.
        p.arguments = ["-q", "-dSAFER", "-dBATCH", "-dNOPAUSE", "-sDEVICE=pngalpha", "-dEPSFitPage",
                       "-g\(maxPixel)x\(maxPixel)", "-dTextAlphaBits=4", "-dGraphicsAlphaBits=4",
                       "-sOutputFile=-", "-"]
        let input = Pipe(), output = Pipe()
        p.standardInput = input
        p.standardOutput = output
        p.standardError = Pipe()
        guard (try? p.run()) != nil else { return nil }
        // Don't let one heavy file hold up the rest.
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: killer)
        DispatchQueue.global().async {
            input.fileHandleForWriting.write(data)
            try? input.fileHandleForWriting.close()
        }
        let png = output.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        killer.cancel()
        guard p.terminationStatus == 0, let img = NSImage(data: png) else { return nil }
        return trimmed(img) ?? img
    }

    /// EPSFitPage centres the art in a square; cut the empty margins so it fills its cell.
    private static func trimmed(_ img: NSImage) -> NSImage? {
        guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let data = cg.dataProvider?.data, let ptr = CFDataGetBytePtr(data),
              cg.bitsPerPixel == 32 else { return nil }
        let w = cg.width, h = cg.height, row = cg.bytesPerRow
        let alphaFirst = [.first, .premultipliedFirst, .noneSkipFirst].contains(cg.alphaInfo)
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            for x in 0..<w where ptr[y * row + x * 4 + (alphaFirst ? 0 : 3)] > 8 {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= minX, maxY >= minY,
              let crop = cg.cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1))
        else { return nil }
        return NSImage(cgImage: crop, size: NSSize(width: crop.width, height: crop.height))
    }
}

// MARK: - Window

final class ArchivePreviewWindows {
    static let shared = ArchivePreviewWindows()
    private var windows: [NSWindow] = []

    func show(_ archive: URL) {
        var nodes: [ArchiveNode]
        do { nodes = try Archiver.list(archive) } catch {
            showError(archive, error.localizedDescription)
            return
        }
        // A single top-level folder (the usual case) is opened up so the contents show right away.
        if nodes.count == 1, nodes[0].isDir, let inner = nodes[0].children, !inner.isEmpty {
            nodes = inner
        }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 540),
                         styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        w.title = archive.lastPathComponent
        w.isReleasedWhenClosed = false
        switch Store.shared.config.theme {
        case .dark: w.appearance = NSAppearance(named: .darkAqua)
        case .light: w.appearance = NSAppearance(named: .aqua)
        case .system: break
        }
        w.contentView = NSHostingView(rootView: ArchivePreviewView(archive: archive, nodes: nodes) { [weak w] in w?.close() })
        w.minSize = NSSize(width: 460, height: 320)
        w.center()
        windows.append(w)
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] n in
            self?.windows.removeAll { $0 === n.object as? NSWindow }
        }
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    private func showError(_ archive: URL, _ message: String) {
        let a = NSAlert()
        a.messageText = "無法預覽「\(archive.lastPathComponent)」"
        a.informativeText = message
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }
}

struct ArchivePreviewView: View {
    let archive: URL
    let nodes: [ArchiveNode]
    let close: () -> Void
    @State private var status: String?
    @State private var working = false
    /// List or icon (grid) view; remembered between previews.
    @AppStorage("archivePreviewGrid") private var grid = false
    /// Folders opened in the grid view, outermost first.
    @State private var trail: [ArchiveNode] = []

    private var fileCount: Int { nodes.reduce(0) { $0 + $1.fileCount } }
    private var totalSize: Int64 { nodes.reduce(0) { $0 + $1.totalSize } }
    private var current: [ArchiveNode] { trail.last?.children ?? nodes }
    /// EPS needs Ghostscript unless the file carries its own preview, so say so when it's missing.
    private var needsGhostscriptHint: Bool {
        guard VectorThumbnail.ghostscriptPath == nil else { return false }
        func hasEPS(_ a: [ArchiveNode]) -> Bool {
            a.contains { ["eps", "ai"].contains(($0.name as NSString).pathExtension.lowercased()) || hasEPS($0.children ?? []) }
        }
        return hasEPS(nodes)
    }
    @State private var copied = false

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider()
            if nodes.isEmpty {
                Spacer()
                Text("壓縮檔是空的").foregroundStyle(.secondary)
                Spacer()
            } else if grid {
                gridView
            } else {
                List(nodes, children: \.children) { node in
                    HStack(spacing: 8) {
                        ArchiveIconView(archive: archive, node: node, fallback: icon(node))
                        Text(node.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(node.isDir ? "\(node.fileCount) 個項目" : bytes(node.size))
                            .foregroundStyle(.secondary).monospacedDigit()
                            .frame(width: 90, alignment: .trailing)
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
            if needsGhostscriptHint {
                Divider()
                HStack(spacing: 8) {
                    Image(systemName: "info.circle").foregroundStyle(.secondary)
                    Text("部分 EPS 檔需要安裝 Ghostscript 才能顯示縮圖，在終端機執行：")
                        .font(.callout).foregroundStyle(.secondary)
                    Text("brew install ghostscript").font(.callout.monospaced()).textSelection(.enabled)
                    Button(copied ? "已拷貝" : "拷貝") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString("brew install ghostscript", forType: .string)
                        copied = true
                    }
                    .controlSize(.small)
                    Spacer()
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
            }
            Divider()
            HStack {
                Text(status ?? "\(fileCount) 個檔案 · 解壓縮後約 \(bytes(totalSize))")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("關閉", action: close).keyboardShortcut(.cancelAction)
                Button("解壓縮檔案") { extract() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(working || nodes.isEmpty)
            }
            .padding(12)
        }
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            if grid {
                Button { _ = trail.popLast() } label: { Image(systemName: "chevron.left") }
                    .disabled(trail.isEmpty).help("上一層")
                Text(trail.isEmpty ? "最上層" : trail.map(\.name).joined(separator: " › "))
                    .lineLimit(1).truncationMode(.head).foregroundStyle(.secondary)
            }
            Spacer()
            Picker("", selection: $grid) {
                Image(systemName: "list.bullet").tag(false).help("列表")
                Image(systemName: "square.grid.2x2").tag(true).help("圖像")
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private var gridView: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 128, maximum: 170), spacing: 14)], spacing: 18) {
                ForEach(current) { node in GridCell(archive: archive, node: node, fallback: icon(node), bytes: bytes) }
            }
            .padding(16)
        }
        .id(trail.last?.id ?? "")
        .environment(\.openFolder, { trail.append($0) })
    }

    private func extract() {
        working = true
        status = "解壓縮中…"
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let out = try Archiver.extract(archive)
                DispatchQueue.main.async {
                    NSWorkspace.shared.activateFileViewerSelecting([out])
                    close()
                }
            } catch {
                DispatchQueue.main.async {
                    status = "失敗：\(error.localizedDescription)"
                    working = false
                }
            }
        }
    }

    private func icon(_ node: ArchiveNode) -> NSImage {
        if node.isDir { return NSWorkspace.shared.icon(for: .folder) }
        let ext = (node.name as NSString).pathExtension
        return NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .data)
    }

    private func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }
}

private struct OpenFolderKey: EnvironmentKey {
    static let defaultValue: (ArchiveNode) -> Void = { _ in }
}
extension EnvironmentValues {
    var openFolder: (ArchiveNode) -> Void {
        get { self[OpenFolderKey.self] }
        set { self[OpenFolderKey.self] = newValue }
    }
}

/// One item in the icon view: big thumbnail, name, and pixel size (images) or file size.
private struct GridCell: View {
    let archive: URL
    let node: ArchiveNode
    let fallback: NSImage
    let bytes: (Int64) -> String
    @Environment(\.openFolder) private var openFolder
    @State private var detail: String?

    var body: some View {
        VStack(spacing: 6) {
            ArchiveIconView(archive: archive, node: node, fallback: fallback, side: 96, maxPixel: 256) {
                if let s = ArchiveThumbnails.pixelSize(archive, node.id) {
                    detail = "\(Int(s.width)) × \(Int(s.height)) · \(bytes(node.size))"
                }
            }
            Text(node.name)
                .font(.callout).lineLimit(2).truncationMode(.middle)
                .multilineTextAlignment(.center)
            Text(detail ?? (node.isDir ? "\(node.fileCount) 個項目" : bytes(node.size)))
                .font(.caption).foregroundStyle(Color.accentColor)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { if node.isDir { openFolder(node) } }
        .help(node.isDir ? "按兩下打開資料夾" : node.name)
    }
}
