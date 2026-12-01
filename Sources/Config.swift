import AppKit
import Combine

struct Item: Codable, Identifiable, Hashable {
    var id = UUID()
    var path: String

    var url: URL { URL(fileURLWithPath: path) }
    var exists: Bool { FileManager.default.fileExists(atPath: path) }
    var name: String {
        let n = FileManager.default.displayName(atPath: path)
        return isApp && n.hasSuffix(".app") ? String(n.dropLast(4)) : n
    }
    var isApp: Bool { path.hasSuffix(".app") || path.hasSuffix(".app/") }
}

enum WheelPosition: String, Codable, CaseIterable { case screenCenter, atCursor }
enum WheelTheme: String, Codable, CaseIterable { case dark, light, system }
enum WheelMode: String, Codable, CaseIterable { case items, running }
enum WheelStyle: String, Codable, CaseIterable { case glass, frosted, solid }
/// What happens to the rest of the screen while the wheel is up.
enum BackdropStyle: String, Codable, CaseIterable {
    /// snapshot: live Gaussian blur with an adjustable radius (the default; the name is historical).
    /// blur: the system's frosted material.
    case none, blur, snapshot, dim
}
/// How the hovered segment is painted: a solid accent block, or a soft glow in the icon's own colour.
enum HighlightStyle: String, Codable, CaseIterable { case solid, iconGlow }
enum SoundTheme: String, Codable, CaseIterable {
    case glass, droplet, wood, soft, digital, bubble
    var title: String {
        switch self {
        case .glass: return "玻璃"
        case .droplet: return "水滴"
        case .wood: return "木頭"
        case .soft: return "柔和"
        case .digital: return "電子"
        case .bubble: return "泡泡"
        }
    }
}

struct Config: Codable, Equatable {
    var items: [Item] = []
    var size: Double = 400
    var thickness: Double = 94
    var iconSize: Double = 44
    var position: WheelPosition = .screenCenter
    var theme: WheelTheme = .dark
    var mode: WheelMode = .items
    var style: WheelStyle = .frosted
    var backgroundDepth: Double = 0.25
    var showNames = true
    var showRunningDot = true
    var animate = true
    var haptics = true
    var moveCursorToCenter = true
    /// NSEvent.ModifierFlags raw value of the keys that must be held.
    var modifiers: UInt = NSEvent.ModifierFlags([.control, .option]).rawValue
    var holdDelay: Double = 0.12
    /// nil = hold the modifiers only; otherwise a modifiers + key hotkey.
    var keyCode: Int?
    var keyLabel: String?
    /// "RRGGBB"; nil = follow the system accent colour.
    var highlightHex: String?
    var highlightOpacity: Double = 0.62
    var iconShadow: Double = 0.35
    /// How far from the centre (as a fraction of the hole's radius) the pointer must move to select.
    var deadZone: Double = 0.4
    /// Moving further than `outerTolerance` points outside the ring deselects (= cancel on release).
    var cancelOutside = true
    var outerTolerance: Double = 60
    var ringShadow: Double = 0.45
    var highlightStyle: HighlightStyle = .iconGlow
    var soundEnabled = true
    var soundVolume: Double = 0.5
    var soundTheme: SoundTheme = .glass
    var pitchByPosition = true
    var ignoreEnabled = true
    /// Holding the shortcut while dragging a file shows the wheel as a drop target.
    var dragToConvert = true
    var backdropStyle: BackdropStyle = .snapshot
    var backdropStrength: Double = 0.9
    /// Film-grain noise over the blurred / dimmed background, 0 = none.
    var backdropGrain: Double = 0
    /// Blur radius in points for the screenshot blur.
    var backdropRadius: Double = 16
    /// 1 = unchanged colours; a little more makes the blurred background look rich rather than grey.
    var backdropSaturation: Double = 1.4
    /// "RRGGBB" colour wash over the background; nil = none.
    var backdropTintHex: String?
    var backdropTintOpacity: Double = 0.25
    /// App bundle paths; the wheel won't open while one of these is frontmost.
    var ignoredApps: [String] = []
    /// Install a newer GitHub release on its own when a background check finds one.
    var autoInstallUpdates = false
    /// Post a macOS notification when a background check finds a newer release.
    var notifyUpdates = true

    init() {}

    private enum LegacyKeys: String, CodingKey { case backdropBlur }

    // Lenient decoding so older config files keep working when keys are added.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Config()
        items = try c.decodeIfPresent([Item].self, forKey: .items) ?? d.items
        size = try c.decodeIfPresent(Double.self, forKey: .size) ?? d.size
        thickness = try c.decodeIfPresent(Double.self, forKey: .thickness) ?? d.thickness
        iconSize = try c.decodeIfPresent(Double.self, forKey: .iconSize) ?? d.iconSize
        position = try c.decodeIfPresent(WheelPosition.self, forKey: .position) ?? d.position
        theme = try c.decodeIfPresent(WheelTheme.self, forKey: .theme) ?? d.theme
        mode = try c.decodeIfPresent(WheelMode.self, forKey: .mode) ?? d.mode
        backgroundDepth = try c.decodeIfPresent(Double.self, forKey: .backgroundDepth) ?? d.backgroundDepth
        showNames = try c.decodeIfPresent(Bool.self, forKey: .showNames) ?? d.showNames
        showRunningDot = try c.decodeIfPresent(Bool.self, forKey: .showRunningDot) ?? d.showRunningDot
        animate = try c.decodeIfPresent(Bool.self, forKey: .animate) ?? d.animate
        haptics = try c.decodeIfPresent(Bool.self, forKey: .haptics) ?? d.haptics
        moveCursorToCenter = try c.decodeIfPresent(Bool.self, forKey: .moveCursorToCenter) ?? d.moveCursorToCenter
        modifiers = try c.decodeIfPresent(UInt.self, forKey: .modifiers) ?? d.modifiers
        holdDelay = try c.decodeIfPresent(Double.self, forKey: .holdDelay) ?? d.holdDelay
        style = try c.decodeIfPresent(WheelStyle.self, forKey: .style) ?? d.style
        if style == .glass { style = .frosted }
        iconShadow = try c.decodeIfPresent(Double.self, forKey: .iconShadow) ?? d.iconShadow
        deadZone = try c.decodeIfPresent(Double.self, forKey: .deadZone) ?? d.deadZone
        cancelOutside = try c.decodeIfPresent(Bool.self, forKey: .cancelOutside) ?? d.cancelOutside
        outerTolerance = try c.decodeIfPresent(Double.self, forKey: .outerTolerance) ?? d.outerTolerance
        ringShadow = try c.decodeIfPresent(Double.self, forKey: .ringShadow) ?? d.ringShadow
        keyCode = try c.decodeIfPresent(Int.self, forKey: .keyCode)
        keyLabel = try c.decodeIfPresent(String.self, forKey: .keyLabel)
        highlightHex = try c.decodeIfPresent(String.self, forKey: .highlightHex)
        highlightOpacity = try c.decodeIfPresent(Double.self, forKey: .highlightOpacity) ?? d.highlightOpacity
        highlightStyle = try c.decodeIfPresent(HighlightStyle.self, forKey: .highlightStyle) ?? d.highlightStyle
        soundEnabled = try c.decodeIfPresent(Bool.self, forKey: .soundEnabled) ?? d.soundEnabled
        soundVolume = try c.decodeIfPresent(Double.self, forKey: .soundVolume) ?? d.soundVolume
        soundTheme = (try? c.decodeIfPresent(SoundTheme.self, forKey: .soundTheme)) ?? d.soundTheme
        pitchByPosition = try c.decodeIfPresent(Bool.self, forKey: .pitchByPosition) ?? d.pitchByPosition
        ignoreEnabled = try c.decodeIfPresent(Bool.self, forKey: .ignoreEnabled) ?? d.ignoreEnabled
        dragToConvert = try c.decodeIfPresent(Bool.self, forKey: .dragToConvert) ?? d.dragToConvert
        if let style = try? c.decodeIfPresent(BackdropStyle.self, forKey: .backdropStyle) {
            backdropStyle = style
        } else if let legacy = try? decoder.container(keyedBy: LegacyKeys.self),
                  let on = try? legacy.decodeIfPresent(Bool.self, forKey: .backdropBlur) {
            backdropStyle = on ? .snapshot : .none   // setting from the first version
        }
        backdropGrain = try c.decodeIfPresent(Double.self, forKey: .backdropGrain) ?? d.backdropGrain
        backdropRadius = try c.decodeIfPresent(Double.self, forKey: .backdropRadius) ?? d.backdropRadius
        backdropSaturation = try c.decodeIfPresent(Double.self, forKey: .backdropSaturation) ?? d.backdropSaturation
        backdropTintHex = try c.decodeIfPresent(String.self, forKey: .backdropTintHex)
        backdropTintOpacity = try c.decodeIfPresent(Double.self, forKey: .backdropTintOpacity) ?? d.backdropTintOpacity
        backdropStrength = try c.decodeIfPresent(Double.self, forKey: .backdropStrength) ?? d.backdropStrength
        ignoredApps = try c.decodeIfPresent([String].self, forKey: .ignoredApps) ?? d.ignoredApps
        autoInstallUpdates = try c.decodeIfPresent(Bool.self, forKey: .autoInstallUpdates) ?? d.autoInstallUpdates
        notifyUpdates = try c.decodeIfPresent(Bool.self, forKey: .notifyUpdates) ?? d.notifyUpdates
    }
}

extension NSColor {
    convenience init?(hex: String) {
        guard hex.count == 6, let v = UInt32(hex, radix: 16) else { return nil }
        self.init(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                  blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }

    var hexString: String? {
        guard let c = usingColorSpace(.sRGB) else { return nil }
        return String(format: "%02X%02X%02X", Int((c.redComponent * 255).rounded()),
                      Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded()))
    }
}

extension Config {
    /// True when the frontmost app is on the ignore list.
    var frontmostIsIgnored: Bool {
        guard ignoreEnabled, !ignoredApps.isEmpty,
              let front = NSWorkspace.shared.frontmostApplication else { return false }
        if let path = front.bundleURL?.path, ignoredApps.contains(path) { return true }
        guard let id = front.bundleIdentifier else { return false }
        return ignoredApps.contains { IconCache.bundleID($0) == id }
    }

    var highlightColor: NSColor { highlightHex.flatMap { NSColor(hex: $0) } ?? .controlAccentColor }
}

final class Store: ObservableObject {
    static let shared = Store()

    @Published var config: Config { didSet { if config != oldValue { scheduleSave() } } }
    private var saveWork: DispatchWorkItem?

    /// Writes are debounced so dragging a slider doesn't hit the disk on every tick.
    private func scheduleSave() {
        saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.save() }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
    }

    private static var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RingDeck", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("config.json")
    }

    private init() {
        if let data = try? Data(contentsOf: Self.fileURL),
           let c = try? JSONDecoder().decode(Config.self, from: data) {
            config = c
        } else {
            config = Config()
        }
    }

    func save() {
        saveWork?.cancel()
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(config) { try? data.write(to: Self.fileURL, options: .atomic) }
    }

    func add(paths: [String]) {
        let existing = Set(config.items.map { $0.path })
        let new = paths.map { $0.count > 1 && $0.hasSuffix("/") ? String($0.dropLast()) : $0 }
            .filter { !existing.contains($0) }
        config.items.append(contentsOf: new.map { Item(path: $0) })
    }
}

enum IconCache {
    private static var cache: [String: NSImage] = [:]
    private static var bundleIDs: [String: String] = [:]
    private static var contents: [String: Any] = [:]

    /// Layer-ready icon bitmap, cached per size so rebuilding the wheel is cheap.
    static func layerContents(_ path: String, points: CGFloat, scale: CGFloat) -> Any {
        let key = "\(path)|\(Int(points.rounded()))|\(scale)"
        if let c = contents[key] { return c }
        if contents.count > 400 { contents.removeAll() }
        let img = icon(path).copy() as! NSImage
        img.size = NSSize(width: points, height: points)
        let c = img.layerContents(forContentsScale: scale)
        contents[key] = c
        return c
    }

    static func icon(_ path: String) -> NSImage {
        if let i = cache[path] { return i }
        let img: NSImage
        if FileManager.default.fileExists(atPath: path) {
            img = NSWorkspace.shared.icon(forFile: path)
        } else {
            img = NSImage(systemSymbolName: "questionmark.app.dashed", accessibilityDescription: nil) ?? NSImage()
        }
        cache[path] = img
        return img
    }

    static func bundleID(_ path: String) -> String? {
        // Only look inside app bundles: opening e.g. the Downloads folder here would
        // block on a macOS privacy prompt.
        guard path.hasSuffix(".app") else { return nil }
        if let b = bundleIDs[path] { return b.isEmpty ? nil : b }
        let b = Bundle(path: path)?.bundleIdentifier ?? ""
        bundleIDs[path] = b
        return b.isEmpty ? nil : b
    }
}

/// Tiny diagnostic log (Application Support/RingDeck/debug.log), restarted at each launch.
enum Log {
    private static let url: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RingDeck", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let u = dir.appendingPathComponent("debug.log")
        try? Data().write(to: u)
        return u
    }()
    private static var lines = 0

    static func write(_ text: String) {
        guard lines < 2000 else { return }
        lines += 1
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        guard let h = try? FileHandle(forWritingTo: url) else { return }
        h.seekToEndOfFile()
        h.write(Data("\(f.string(from: Date())) \(text)\n".utf8))
        try? h.close()
    }
}

/// Finds the dominant colour of an icon, for the glow behind the hovered segment.
enum IconColor {
    private static var cache: [String: NSColor?] = [:]

    /// nil = the icon has no clear colour (black/white/grey artwork).
    static func dominant(path: String) -> NSColor? {
        if let c = cache[path] { return c }
        let c = dominant(of: IconCache.icon(path))
        cache[path] = c
        return c
    }

    static func dominant(of image: NSImage) -> NSColor? {
        let side = 40
        var px = [UInt8](repeating: 0, count: side * side * 4)
        let ok: Bool = px.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            var rect = CGRect(x: 0, y: 0, width: side, height: side)
            guard let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(cg, in: rect)
            return true
        }
        guard ok else { return nil }

        let bins = 36
        var weight = [Double](repeating: 0, count: bins)
        var sumR = weight, sumG = weight, sumB = weight
        var opaque = 0.0
        for i in stride(from: 0, to: px.count, by: 4) {
            let a = Double(px[i + 3]) / 255
            guard a > 0.5 else { continue }
            let r = Double(px[i]) / 255 / a, g = Double(px[i + 1]) / 255 / a, b = Double(px[i + 2]) / 255 / a
            opaque += 1
            let mx = max(r, g, b), mn = min(r, g, b)
            let s = mx > 0 ? (mx - mn) / mx : 0
            guard s > 0.25, mx > 0.25 else { continue }
            var h: Double
            if mx == r { h = (g - b) / (mx - mn) } else if mx == g { h = 2 + (b - r) / (mx - mn) } else { h = 4 + (r - g) / (mx - mn) }
            h = (h / 6).truncatingRemainder(dividingBy: 1); if h < 0 { h += 1 }
            let k = min(Int(h * Double(bins)), bins - 1)
            let w = s * mx * a
            weight[k] += w; sumR[k] += r * w; sumG[k] += g * w; sumB[k] += b * w
        }
        let total = weight.reduce(0, +)
        guard opaque > 0, total > opaque * 0.05 else { return nil }
        // Strongest hue, counting its two neighbours so a gradient isn't split across bins.
        var best = 0, bestScore = -1.0
        for k in 0..<bins {
            let score = weight[k] + 0.6 * (weight[(k + 1) % bins] + weight[(k + bins - 1) % bins])
            if score > bestScore { bestScore = score; best = k }
        }
        var w = 0.0, r = 0.0, g = 0.0, b = 0.0
        for k in [best, (best + 1) % bins, (best + bins - 1) % bins] {
            w += weight[k]; r += sumR[k]; g += sumG[k]; b += sumB[k]
        }
        guard w > 0 else { return nil }
        let c = NSColor(srgbRed: r / w, green: g / w, blue: b / w, alpha: 1)
        // Keep it luminous: a glow from a dark or washed-out colour just looks muddy.
        var hh: CGFloat = 0, ss: CGFloat = 0, bb: CGFloat = 0, aa: CGFloat = 0
        c.usingColorSpace(.sRGB)?.getHue(&hh, saturation: &ss, brightness: &bb, alpha: &aa)
        return NSColor(hue: hh, saturation: min(max(ss, 0.5), 0.95), brightness: max(bb, 0.85), alpha: 1)
    }
}
