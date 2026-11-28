import AppKit
import Carbon.HIToolbox

// MARK: - Naming

private let specialKeys: [Int: String] = [
    49: "Space", 36: "↩", 76: "⌤", 48: "⇥", 51: "⌫", 117: "⌦", 53: "Esc",
    123: "←", 124: "→", 125: "↓", 126: "↑", 115: "Home", 119: "End", 116: "PgUp", 121: "PgDn",
    122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
    101: "F9", 109: "F10", 103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15",
    106: "F16", 64: "F17", 79: "F18", 80: "F19", 90: "F20",
]
/// Keys that are safe to use on their own, without a modifier.
private let standaloneKeys: Set<Int> = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111,
                                        105, 107, 113, 106, 64, 79, 80, 90]

func modifierSymbols(_ raw: UInt) -> String {
    let f = NSEvent.ModifierFlags(rawValue: raw)
    var s = ""
    if f.contains(.function) { s += "fn " }
    if f.contains(.control) { s += "⌃" }
    if f.contains(.option) { s += "⌥" }
    if f.contains(.shift) { s += "⇧" }
    if f.contains(.command) { s += "⌘" }
    return s
}

func shortcutLabel(_ c: Config) -> String {
    let s = modifierSymbols(c.modifiers) + (c.keyCode != nil ? (c.keyLabel ?? "?") : "")
    return s.isEmpty ? "（未設定）" : s
}

// MARK: - Global hotkey (modifier + key), needs no special permission

final class HotKey {
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    var onPress: (() -> Void)?
    var onRelease: (() -> Void)?

    init() {
        var specs = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return noErr }
            let me = Unmanaged<HotKey>.fromOpaque(userData).takeUnretainedValue()
            if GetEventKind(event) == UInt32(kEventHotKeyPressed) { me.onPress?() } else { me.onRelease?() }
            return noErr
        }, 2, &specs, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    @discardableResult
    func register(keyCode: Int, modifiers: NSEvent.ModifierFlags) -> Bool {
        unregister()
        var m: UInt32 = 0
        if modifiers.contains(.command) { m |= UInt32(cmdKey) }
        if modifiers.contains(.shift) { m |= UInt32(shiftKey) }
        if modifiers.contains(.option) { m |= UInt32(optionKey) }
        if modifiers.contains(.control) { m |= UInt32(controlKey) }
        let id = EventHotKeyID(signature: OSType(0x5244_4B31), id: 1)
        let status = RegisterEventHotKey(UInt32(keyCode), m, id, GetApplicationEventTarget(), 0, &ref)
        return status == noErr
    }

    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
    }
}

// MARK: - Recorder used by the settings window

final class ShortcutRecorder: ObservableObject {
    static let shared = ShortcutRecorder()
    @Published var recording = false
    @Published var message: String?
    private var monitor: Any?
    private var peak: NSEvent.ModifierFlags = []

    func toggle() { if recording { stop() } else { start() } }

    func start() {
        guard !recording else { return }
        peak = []
        message = nil
        recording = true
        AppState.shared.recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] e in
            self?.handle(e)
            return nil
        }
    }

    func stop() {
        guard recording else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
        AppState.shared.recording = false
    }

    private func handle(_ e: NSEvent) {
        let store = Store.shared
        if e.type == .keyDown {
            if e.isARepeat { return }
            let code = Int(e.keyCode)
            let mods = e.modifierFlags.intersection([.control, .option, .shift, .command])
            if code == 53 && mods.isEmpty {   // Esc cancels
                stop()
                return
            }
            if mods.isEmpty && !standaloneKeys.contains(code) {
                message = "一般按鍵要搭配至少一個修飾鍵（⌃ ⌥ ⇧ ⌘）；功能鍵 F1–F20 可以單獨使用。"
                return
            }
            var c = store.config
            c.keyCode = code
            c.keyLabel = specialKeys[code] ?? e.charactersIgnoringModifiers?.uppercased() ?? "Key \(code)"
            c.modifiers = mods.rawValue
            store.config = c
            stop()
        } else {
            let f = e.modifierFlags.intersection(TriggerMonitor.relevant)
            if !f.isEmpty {
                peak.formUnion(f)
            } else if !peak.isEmpty {
                // All modifiers released without any other key: a hold-the-modifiers shortcut.
                var c = store.config
                c.keyCode = nil
                c.keyLabel = nil
                c.modifiers = peak.rawValue
                store.config = c
                stop()
            }
        }
    }
}
