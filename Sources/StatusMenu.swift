import AppKit
import Combine
import ServiceManagement

/// The menu bar menu: quick switches for the common settings, update check, settings, quit.
/// Rebuilt every time it opens so the check marks always match the current settings.
final class StatusMenu: NSObject, NSMenuDelegate {
    let menu = NSMenu()
    private let openSettings: () -> Void
    private var updateWatch: AnyCancellable?
    private var store: Store { .shared }

    init(openSettings: @escaping () -> Void) {
        self.openSettings = openSettings
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let c = store.config

        if case .available(let v, _) = Updater.shared.state {
            menu.addItem(action("有新版本 \(v) — 下載並安裝", symbol: "arrow.down.circle.fill") {
                Updater.shared.install(version: v)
            })
            menu.addItem(.separator())
        }

        menu.addItem(toggle("在螢幕上預覽轉盤", on: AppState.shared.previewing) {
            AppState.shared.previewing.toggle()
        })
        menu.addItem(.separator())

        menu.addItem(choices("轉盤內容", [("自訂項目", WheelMode.items), ("執行中的 App", .running)],
                             current: c.mode) { self.store.config.mode = $0 })
        menu.addItem(choices("主題", [("深色", WheelTheme.dark), ("淺色", .light), ("自動", .system)],
                             current: c.theme) { self.store.config.theme = $0 })
        menu.addItem(choices("背景", [("模糊", BackdropStyle.snapshot), ("系統霧面", .blur), ("只調暗", .dim), ("不變", .none)],
                             current: c.backdropStyle) { self.store.config.backdropStyle = $0 })
        menu.addItem(choices("選取樣式", [("圖示主色光暈", HighlightStyle.iconGlow), ("實色色塊", .solid)],
                             current: c.highlightStyle) { self.store.config.highlightStyle = $0 })
        menu.addItem(toggle("音效", on: c.soundEnabled) { self.store.config.soundEnabled.toggle() })
        menu.addItem(toggle("登入時自動啟動", on: SMAppService.mainApp.status == .enabled) {
            if SMAppService.mainApp.status == .enabled {
                try? SMAppService.mainApp.unregister()
            } else {
                try? SMAppService.mainApp.register()
            }
        })
        menu.addItem(.separator())

        menu.addItem(action("檢查更新…") { [weak self] in self?.checkForUpdates() })
        let settings = action("設定…") { [weak self] in self?.openSettings() }
        settings.keyEquivalent = ","
        menu.addItem(settings)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "結束 RingDeck", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    /// Runs a check and reports the result in a small dialog (the menu is gone by then).
    private func checkForUpdates() {
        updateWatch = Updater.shared.$state.dropFirst().receive(on: RunLoop.main).sink { [weak self] st in
            let alert = NSAlert()
            switch st {
            case .checking, .idle, .installing:
                return
            case .upToDate:
                alert.messageText = "已經是最新版本"
                alert.informativeText = "RingDeck \(Updater.currentVersion)"
            case .available(let v, let notes):
                alert.messageText = "有新版本 \(v)"
                alert.informativeText = notes
                alert.addButton(withTitle: "下載並安裝")
                alert.addButton(withTitle: "稍後")
            case .failed(let msg):
                alert.messageText = "無法檢查更新"
                alert.informativeText = msg
            }
            self?.updateWatch = nil
            NSApp.activate(ignoringOtherApps: true)
            let answer = alert.runModal()
            if case .available(let v, _) = st, answer == .alertFirstButtonReturn {
                Updater.shared.install(version: v)
            }
        }
        Updater.shared.check()
    }

    // MARK: Item helpers

    private final class ClosureItem: NSMenuItem {
        var handler: (() -> Void)?
        @objc func fire() { handler?() }
    }

    private func action(_ title: String, symbol: String? = nil, _ handler: @escaping () -> Void) -> NSMenuItem {
        let item = ClosureItem(title: title, action: #selector(ClosureItem.fire), keyEquivalent: "")
        item.target = item
        item.handler = handler
        if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        return item
    }

    private func toggle(_ title: String, on: Bool, _ handler: @escaping () -> Void) -> NSMenuItem {
        let item = action(title, handler)
        item.state = on ? .on : .off
        return item
    }

    private func choices<T: Equatable>(_ title: String, _ options: [(String, T)], current: T,
                                       _ set: @escaping (T) -> Void) -> NSMenuItem {
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let sub = NSMenu()
        sub.autoenablesItems = false
        for (name, value) in options {
            let item = action(name) { set(value) }
            item.state = value == current ? .on : .off
            sub.addItem(item)
        }
        parent.submenu = sub
        return parent
    }
}
