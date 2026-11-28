import ServiceManagement
import AppKit
import SwiftUI
import Combine

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem!
    private var wheel: WheelController!
    private var trigger: TriggerMonitor!
    private var settingsWindow: NSWindow?
    private var bag = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Only one RingDeck at a time: two copies would each draw their own wheel on top of each other.
        let me = ProcessInfo.processInfo.processIdentifier
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .filter { $0.processIdentifier != me }
        if !others.isEmpty, !CommandLine.arguments.dropFirst().contains(where: { $0.hasPrefix("--") && $0 != "--settings" }) {
            others.first?.activate()
            exit(0)
        }
        Log.write("login item status=\(SMAppService.mainApp.status.rawValue)")
        wheel = WheelController()
        trigger = TriggerMonitor(wheel: wheel)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "circle.circle", accessibilityDescription: "RingDeck")
        let menu = NSMenu()
        menu.addItem(withTitle: "設定…", action: #selector(openSettings), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "結束 RingDeck", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
        // Daily, silent update check; a found update shows up in the menu and the settings.
        Updater.shared.$state.receive(on: RunLoop.main).sink { [weak self] st in
            guard let self, let menu = self.statusItem.menu else { return }
            if let old = menu.item(withTag: 77) { menu.removeItem(old) }
            var hasUpdate = false
            if case .available = st { hasUpdate = true }
            self.statusItem.button?.image = Self.menuBarIcon(badge: hasUpdate)
            if case .available(let v, _) = st {
                let item = NSMenuItem(title: "有新版本 \(v)…", action: #selector(self.openSettings), keyEquivalent: "")
                item.target = self
                item.tag = 77
                menu.insertItem(item, at: 0)
            }
        }.store(in: &bag)
        if !CommandLine.arguments.dropFirst().contains(where: { $0.hasPrefix("--") && $0 != "--settings" }) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { Updater.shared.check(quiet: true) }
            // And every 4 hours after that, quietly.
            Timer.scheduledTimer(withTimeInterval: 4 * 3600, repeats: true) { _ in Updater.shared.check(quiet: true) }
        }

        // Live preview from the settings window.
        AppState.shared.$previewing.removeDuplicates().sink { [weak self] on in
            guard let self else { return }
            self.trigger.suspended = on || AppState.shared.recording
            if on {
                self.wheel.show(preview: true)
            } else {
                self.wheel.hide()
            }
        }.store(in: &bag)
        AppState.shared.$recording.removeDuplicates().sink { [weak self] rec in
            self?.trigger.suspended = rec || AppState.shared.previewing
        }.store(in: &bag)
        Store.shared.$config.receive(on: RunLoop.main).sink { [weak self] _ in
            self?.wheel.setNeedsRefresh()
            self?.applySettingsAppearance()
        }.store(in: &bag)

        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--test-convert"), i + 1 < args.count {
            // Self-test: show the wheel as if these files had just been dropped in the middle.
            wheel.show(dragging: true)
            wheel.beginChoosing(args[(i + 1)...].map { URL(fileURLWithPath: $0) })
        }
        if args.contains("--bench") {
            // Times how long one live-preview update takes while the size changes.
            AppState.shared.previewing = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [self] in
                var worst = 0.0, total = 0.0
                let runs = 120
                for i in 0..<runs {
                    let t = CFAbsoluteTimeGetCurrent()
                    Store.shared.config.size = 300 + Double(i * 2)
                    Store.shared.config.thickness = 70 + Double(i % 40)
                    wheel.refresh()
                    CATransaction.flush()
                    let d = (CFAbsoluteTimeGetCurrent() - t) * 1000
                    total += d
                    worst = max(worst, d)
                }
                print(String(format: "refresh avg %.2f ms, worst %.2f ms", total / Double(runs), worst))
                exit(0)
            }
        }
        if args.contains("--test-trigger") {
            // Self-test: pretend the trigger keys are held from 1.0s to 6.0s after launch.
            let t0 = ProcessInfo.processInfo.systemUptime
            trigger.flagsProvider = {
                let t = ProcessInfo.processInfo.systemUptime - t0
                return (1.0...6.0).contains(t) ? NSEvent.ModifierFlags(rawValue: Store.shared.config.modifiers) : []
            }
        }
        if args.contains("--test-update") {
            // Self-test: check GitHub and install whatever newer version is there.
            Updater.shared.$state.receive(on: RunLoop.main).sink { st in
                Log.write("update test: \(st)")
                if case .available(let v, _) = st { Updater.shared.install(version: v) }
            }.store(in: &bag)
            Updater.shared.check()
        }
        if args.contains("--preview") {
            AppState.shared.previewing = true
        } else if Store.shared.config.items.isEmpty || args.contains("--settings") {
            openSettings()
        }
    }

    // Opening the app again (e.g. from Finder) shows the settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings()
        return false
    }

    /// Menu bar icon; with a small red dot when an update is waiting.
    static func menuBarIcon(badge: Bool) -> NSImage? {
        guard let base = NSImage(systemSymbolName: "circle.circle", accessibilityDescription: "RingDeck") else { return nil }
        guard badge else { base.isTemplate = true; return base }
        let size = base.size
        let img = NSImage(size: size, flipped: false) { r in
            // Template look by hand (the dot must stay red, so the image can't be a template).
            NSColor.labelColor.set()
            base.draw(in: r)
            r.fill(using: .sourceAtop)
            let d: CGFloat = 6
            NSColor.systemRed.setFill()
            NSBezierPath(ovalIn: NSRect(x: r.maxX - d, y: r.maxY - d, width: d, height: d)).fill()
            return true
        }
        img.isTemplate = false
        return img
    }

    @objc func openSettings() {
        // Look for a new version whenever the settings are opened.
        Updater.shared.check()
        if settingsWindow == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
            w.title = "一般"
            w.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
            w.toolbarStyle = .unified
            w.titlebarAppearsTransparent = true
            w.toolbar = NSToolbar()
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
            settingsWindow = w
        }
        applySettingsAppearance()
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    /// The settings window follows the wheel's theme (深色 / 淺色 / 自動).
    private func applySettingsAppearance() {
        let a: NSAppearance?
        switch Store.shared.config.theme {
        case .dark: a = NSAppearance(named: .darkAqua)
        case .light: a = NSAppearance(named: .aqua)
        case .system: a = nil
        }
        if settingsWindow?.appearance?.name != a?.name { settingsWindow?.appearance = a }
    }

    func applicationWillTerminate(_ notification: Notification) {
        Store.shared.save()
    }

    func windowWillClose(_ notification: Notification) {
        AppState.shared.previewing = false
        ShortcutRecorder.shared.stop()
    }
}

// Command-line conversion, used to test the converter: RingDeck --convert <ext> <file> …
if let i = CommandLine.arguments.firstIndex(of: "--convert"), i + 2 < CommandLine.arguments.count {
    _ = NSApplication.shared
    let ext = CommandLine.arguments[i + 1]
    for path in CommandLine.arguments[(i + 2)...] {
        do {
            let out = try Converter.convert(URL(fileURLWithPath: path), to: ext)
            print("OK", out.map { $0.lastPathComponent }.joined(separator: ", "))
        } catch {
            print("FAIL", (path as NSString).lastPathComponent, "->", ext + ":", error.localizedDescription)
        }
    }
    exit(0)
}

// One-off import used when setting the app up: RingDeck --import <path> <path> …
if let i = CommandLine.arguments.firstIndex(of: "--import") {
    Store.shared.add(paths: Array(CommandLine.arguments[(i + 1)...]))
    Store.shared.save()
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
