import AppKit
import Combine
import UserNotifications

/// Checks GitHub Releases of the repo through the `gh` command-line tool that is
/// already signed in on this Mac, and installs a newer build in place.
final class Updater: ObservableObject {
    static let shared = Updater()
    static let repo = "gawzuchiang/RingDeck"

    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(version: String, notes: String)
        case installing(String)
        case failed(String)
    }

    @Published private(set) var state = State.idle
    @Published private(set) var lastChecked: Date?

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    private static var ghPath: String? {
        ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Quietly checks at launch, at most once a day.
    func checkOnLaunchIfDue() {
        let key = "lastUpdateCheck"
        let last = UserDefaults.standard.object(forKey: key) as? Date ?? .distantPast
        guard Date().timeIntervalSince(last) > 20 * 3600 else { return }
        UserDefaults.standard.set(Date(), forKey: key)
        check(quiet: true)
    }

    func check(quiet: Bool = false) {
        if case .installing = state { return }
        guard let gh = Self.ghPath else {
            if !quiet { state = .failed("找不到 GitHub 命令列工具（brew install gh）") }
            return
        }
        state = .checking
        DispatchQueue.global(qos: .utility).async {
            let result = Self.run(gh, ["release", "view", "--repo", Self.repo, "--json", "tagName,body"])
            DispatchQueue.main.async {
                self.lastChecked = Date()
                guard result.status == 0,
                      let json = try? JSONSerialization.jsonObject(with: result.out) as? [String: Any],
                      let tag = json["tagName"] as? String else {
                    let msg = result.err.contains("release not found") ? "GitHub 上還沒有發布任何版本"
                        : (result.err.contains("auth") ? "GitHub 沒有登入（gh auth login）" : "無法連線到 GitHub")
                    self.state = quiet ? .idle : .failed(msg)
                    return
                }
                let latest = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
                if Self.isNewer(latest, than: Self.currentVersion) {
                    self.state = .available(version: latest, notes: (json["body"] as? String) ?? "")
                    if quiet { self.foundInBackground(latest) }
                } else {
                    self.state = .upToDate
                }
            }
        }
    }

    /// A background check found `version`: install it, or tell the user once per version,
    /// depending on the 關於 page switches.
    private func foundInBackground(_ version: String) {
        let c = Store.shared.config
        if c.autoInstallUpdates {
            install(version: version, reopenSettings: false)
        } else if c.notifyUpdates {
            let key = "notifiedUpdateVersion"
            guard UserDefaults.standard.string(forKey: key) != version else { return }
            UserDefaults.standard.set(version, forKey: key)
            UpdateNotifier.shared.post(version: version)
        }
    }

    /// Downloads the release zip, checks it is signed by our certificate, swaps the app and relaunches.
    /// `reopenSettings` opens the settings window after the relaunch (off for silent auto-updates).
    func install(version: String, reopenSettings: Bool = true) {
        guard let gh = Self.ghPath else { return }
        state = .installing("下載中…")
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            let dir = fm.temporaryDirectory.appendingPathComponent("RingDeck-update-\(UUID().uuidString)")
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            func fail(_ m: String) {
                try? fm.removeItem(at: dir)
                DispatchQueue.main.async { self.state = .failed(m) }
            }
            let dl = Self.run(gh, ["release", "download", "v\(version)", "--repo", Self.repo,
                                   "--pattern", "RingDeck.zip", "--dir", dir.path])
            guard dl.status == 0 else { return fail("下載失敗") }
            DispatchQueue.main.async { self.state = .installing("安裝中…") }
            let unzip = Self.run("/usr/bin/ditto", ["-x", "-k", dir.appendingPathComponent("RingDeck.zip").path, dir.path])
            let newApp = dir.appendingPathComponent("RingDeck.app")
            guard unzip.status == 0, fm.fileExists(atPath: newApp.path) else { return fail("解壓縮失敗") }
            // Only accept a build signed by the same certificate as the running app.
            let mine = Self.run("/usr/bin/codesign", ["-dr", "-", Bundle.main.bundlePath])
            let theirs = Self.run("/usr/bin/codesign", ["-dr", "-", newApp.path])
            func requirement(_ r: (status: Int32, out: Data, err: String)) -> String {
                (String(data: r.out, encoding: .utf8) ?? "") + r.err
            }
            let mineReq = requirement(mine), theirsReq = requirement(theirs)
            guard Self.run("/usr/bin/codesign", ["--verify", "--strict", newApp.path]).status == 0,
                  let line = mineReq.split(separator: "\n").first(where: { $0.contains("certificate") }),
                  theirsReq.contains(String(line)) else {
                return fail("新版本的簽章不符，已取消安裝")
            }
            // A small script replaces the app after we quit, then opens the new one.
            let target = Bundle.main.bundlePath
            let pid = ProcessInfo.processInfo.processIdentifier
            let script = """
            while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done
            rm -rf '\(target)'
            /usr/bin/ditto --norsrc --noextattr '\(newApp.path)' '\(target)'
            /usr/bin/open '\(target)'\(reopenSettings ? " --args --settings" : "")
            rm -rf '\(dir.path)'
            """
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", script]
            do { try p.run() } catch { return fail("無法啟動安裝程序") }
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    private static func run(_ tool: String, _ args: [String]) -> (status: Int32, out: Data, err: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        env["GH_PROMPT_DISABLED"] = "1"
        p.environment = env
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        guard (try? p.run()) != nil else { return (-1, Data(), "") }
        let o = out.fileHandleForReading.readDataToEndOfFile()
        let e = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, o, String(data: e, encoding: .utf8) ?? "")
    }
}

/// Posts the "new version" notification; clicking it opens the 關於 page.
final class UpdateNotifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = UpdateNotifier()
    /// Set by the app delegate: opens the settings window.
    var openSettings: (() -> Void)?

    func post(version: String) {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "RingDeck 有新版本 \(version)"
            content.body = "點一下打開設定，下載並安裝。"
            center.add(UNNotificationRequest(identifier: "update-\(version)", content: content, trigger: nil))
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        DispatchQueue.main.async {
            AppState.shared.pane = .about
            self.openSettings?()
        }
        done()
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound])
    }
}
