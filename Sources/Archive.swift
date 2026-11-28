import Foundation

/// Compress to ZIP / extract archives with the tools that ship with macOS (`ditto`, `tar`).
enum Archiver {
    /// Format keys used on the wheel.
    static let compressKey = "compress"
    static let extractKey = "extract"

    /// First-level slot: opens the list of archive formats.
    static let compressFormat = TargetFormat(ext: compressKey, title: "建立壓縮檔")
    static let extractFormat = TargetFormat(ext: extractKey, title: "解壓縮檔案")
    static let previewKey = "preview"
    static let previewFormat = TargetFormat(ext: previewKey, title: "預覽壓縮檔內容")

    /// Second level, after choosing "壓縮…".
    static let archiveFormats: [TargetFormat] = [
        TargetFormat(ext: "zip", title: "ZIP · 最通用"),
        TargetFormat(ext: "7z", title: "7Z · 壓縮率高"),
        TargetFormat(ext: "tar.gz", title: "TAR.GZ · Linux 常用"),
        TargetFormat(ext: "tar.xz", title: "TAR.XZ · 壓縮率最高"),
        TargetFormat(ext: "tar.bz2", title: "TAR.BZ2"),
        TargetFormat(ext: "tar", title: "TAR · 只打包"),
    ]
    static func isArchiveFormat(_ ext: String) -> Bool { archiveFormats.contains { $0.ext == ext } }

    /// Archive endings, longest first so "x.tar.gz" is recognised as a whole.
    private static let endings = ["tar.gz", "tar.bz2", "tar.xz", "zip", "tar", "tgz", "tbz", "tbz2", "txz",
                                  "gz", "bz2", "xz", "7z", "rar", "cpio", "xar"]

    static func isArchive(_ url: URL) -> Bool { ending(of: url) != nil }

    /// tar only prints and writes non-ASCII names (e.g. Chinese) correctly in a UTF-8 locale;
    /// an app launched from Finder has none, so it falls back to "\\346\\231…" escapes.
    static var utf8Environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"
        env["LANG"] = "en_US.UTF-8"
        return env
    }

    private static func ending(of url: URL) -> String? {
        let name = url.lastPathComponent.lowercased()
        return endings.first { name.hasSuffix("." + $0) }
    }

    /// Unique "name" / "name 2"… inside `dir`. Never overwrites.
    private static func unique(_ dir: URL, _ base: String, ext: String = "") -> URL {
        func make(_ b: String) -> URL {
            let u = dir.appendingPathComponent(b)
            return ext.isEmpty ? u : u.appendingPathExtension(ext)
        }
        var c = make(base), n = 2
        while FileManager.default.fileExists(atPath: c.path) { c = make("\(base) \(n)"); n += 1 }
        return c
    }

    private static func run(_ tool: String, _ args: [String]) throws {
        let p = Process()
        p.environment = Archiver.utf8Environment
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let err = Pipe()
        p.standardError = err
        p.standardOutput = Pipe()
        try p.run()
        let data = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            let msg = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw ConvertError(message: msg.isEmpty ? "處理失敗" : String(msg.prefix(80)))
        }
    }

    /// `tool -dc archive > out` for a single gzip/bzip2-compressed file.
    private static func decompress(_ tool: String, _ archive: URL, to out: URL) throws {
        FileManager.default.createFile(atPath: out.path, contents: nil)
        let h = try FileHandle(forWritingTo: out)
        defer { try? h.close() }
        let p = Process()
        p.environment = Archiver.utf8Environment
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = ["-dc", archive.path]
        p.standardOutput = h
        p.standardError = Pipe()
        try p.run()
        p.waitUntilExit()
        if p.terminationStatus != 0 { throw ConvertError(message: "解壓縮失敗") }
    }

    /// Packs all `sources` (files and folders) into one archive next to the first one.
    /// One item → "name.<ext>"; several → "封存.<ext>".
    static func compress(_ sources: [URL], as ext: String) throws -> URL {
        guard ext != "zip" else { return try zip(sources) }
        guard let first = sources.first else { throw ConvertError(message: "沒有檔案") }
        let dir = first.deletingLastPathComponent()
        let base = sources.count == 1
            ? (first.hasDirectoryPath ? first.lastPathComponent : first.deletingPathExtension().lastPathComponent)
            : "封存"
        let out = unique(dir, base, ext: ext)
        var args: [String]
        switch ext {
        case "7z": args = ["--format", "7zip", "-cf"]
        case "tar.gz": args = ["-czf"]
        case "tar.xz": args = ["-cJf"]
        case "tar.bz2": args = ["-cjf"]
        default: args = ["-cf"]
        }
        // --no-mac-metadata: no "._name" AppleDouble files for other systems to trip over.
        args = ["--no-mac-metadata"] + args + [out.path]
        // Items from different folders all go in at the top level of the archive.
        for s in sources { args += ["-C", s.deletingLastPathComponent().path, s.lastPathComponent] }
        do { try run("/usr/bin/tar", args) } catch { try? FileManager.default.removeItem(at: out); throw error }
        return out
    }

    static func zip(_ sources: [URL]) throws -> URL {
        guard let first = sources.first else { throw ConvertError(message: "沒有檔案") }
        let dir = first.deletingLastPathComponent()
        if sources.count == 1 {
            let base = first.hasDirectoryPath ? first.lastPathComponent : first.deletingPathExtension().lastPathComponent
            let out = unique(dir, base, ext: "zip")
            // --keepParent keeps a folder's own name inside the zip; for a single file it would
            // wrap it in the parent folder instead, so leave it off there.
            var args = ["-c", "-k", "--sequesterRsrc"]
            if first.hasDirectoryPath { args.append("--keepParent") }
            try run("/usr/bin/ditto", args + [first.path, out.path])
            return out
        }
        // Several items: stage clones (instant on APFS) in a temp folder, then zip its contents.
        let fm = FileManager.default
        let stage = fm.temporaryDirectory.appendingPathComponent("RingDeck-zip-\(UUID().uuidString)")
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stage) }
        for s in sources {
            try fm.copyItem(at: s, to: unique(stage, s.deletingPathExtension().lastPathComponent, ext: s.pathExtension))
        }
        let out = unique(dir, "封存", ext: "zip")
        try run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", stage.path, out.path])
        return out
    }

    /// Extracts next to the archive. Like Archive Utility: a single top-level item is placed
    /// directly beside the archive, otherwise everything goes into a folder named after it.
    static func extract(_ archive: URL) throws -> URL {
        guard let end = ending(of: archive) else { throw ConvertError(message: "不是壓縮檔") }
        let fm = FileManager.default
        let dir = archive.deletingLastPathComponent()
        let name = archive.lastPathComponent
        let base = String(name.dropLast(end.count + 1))
        let temp = unique(dir, ".\(base)-解壓縮中")
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        do {
            if end == "zip" {
                try run("/usr/bin/ditto", ["-x", "-k", archive.path, temp.path])
            } else if end == "gz" || end == "bz2" {
                // Usually one compressed file rather than a tarball; try tar first anyway.
                do {
                    try run("/usr/bin/tar", ["-xf", archive.path, "-C", temp.path])
                } catch {
                    let out = temp.appendingPathComponent(base)
                    try decompress(end == "gz" ? "/usr/bin/gzip" : "/usr/bin/bzip2", archive, to: out)
                }
            } else {
                try run("/usr/bin/tar", ["-xf", archive.path, "-C", temp.path])
            }
        } catch {
            try? fm.removeItem(at: temp)
            throw error
        }
        let items = ((try? fm.contentsOfDirectory(atPath: temp.path)) ?? [])
            .filter { $0 != "__MACOSX" && $0 != ".DS_Store" }
        try? fm.removeItem(at: temp.appendingPathComponent("__MACOSX"))
        if items.count == 1 {
            let only = temp.appendingPathComponent(items[0])
            let ext = only.pathExtension
            let stem = ext.isEmpty ? only.lastPathComponent : only.deletingPathExtension().lastPathComponent
            let dest = unique(dir, stem, ext: ext)
            try fm.moveItem(at: only, to: dest)
            try? fm.removeItem(at: temp)
            return dest
        }
        if items.isEmpty {
            try? fm.removeItem(at: temp)
            throw ConvertError(message: "壓縮檔是空的")
        }
        let dest = unique(dir, base)
        try fm.moveItem(at: temp, to: dest)
        return dest
    }
}
