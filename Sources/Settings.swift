import SwiftUI
import ServiceManagement
import UniformTypeIdentifiers

final class AppState: ObservableObject {
    static let shared = AppState()
    @Published var previewing = false
    @Published var recording = false
    @Published var hotKeyFailed = false
    /// The settings page shown in the sidebar (kept here so a notification can open 關於).
    @Published var pane: SettingsPane? = .trigger
}

enum SettingsPane: String, CaseIterable, Identifiable {
    case trigger, items, convert, appearance, sound, ignore, about
    var id: String { rawValue }
    /// The pages above the divider; 關於 sits on its own below it.
    static let main: [SettingsPane] = [.trigger, .items, .convert, .appearance, .sound, .ignore]
    var title: String {
        switch self {
        case .about: return "關於"
        case .items: return "啟動器"
        case .convert: return "檔案轉換"
        case .appearance: return "外觀"
        case .trigger: return "一般"
        case .sound: return "聲音"
        case .ignore: return "忽略名單"
        }
    }
    var symbol: String {
        switch self {
        case .items: return "square.grid.2x2.fill"
        case .convert: return "arrow.triangle.2.circlepath"
        case .appearance: return "paintbrush.fill"
        case .trigger: return "gearshape.fill"
        case .sound: return "speaker.wave.2.fill"
        case .ignore: return "hand.raised.fill"
        case .about: return "info.circle.fill"
        }
    }
    var tint: Color {
        switch self {
        case .items: return .blue
        case .convert: return .green
        case .appearance: return .purple
        case .trigger: return .gray
        case .sound: return .pink
        case .ignore: return .red
        case .about: return .gray
        }
    }
}

/// The rounded, coloured icon tile used in the System Settings sidebar.
struct SettingsIcon: View {
    let symbol: String
    let tint: Color
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 22, height: 22)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(tint.gradient))
    }
}

struct SettingsView: View {
    @ObservedObject var store = Store.shared
    @ObservedObject var state = AppState.shared

    var body: some View {
        NavigationSplitView {
            List(selection: $state.pane) {
                Section {
                    ForEach(SettingsPane.main) { row($0) }
                }
                Section {
                    row(.about)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 190, ideal: 200, max: 240)
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("在螢幕上預覽轉盤", isOn: $state.previewing)
                        .toggleStyle(.switch).controlSize(.small)
                    Text("按住 \(shortcutLabel(store.config)) 叫出轉盤")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(12)
            }
        } detail: {
            Group {
                switch state.pane ?? .trigger {
                case .about: AboutTab(store: store)
                case .items: ItemsTab(store: store)
                case .convert: ConvertTab(store: store)
                case .appearance: AppearanceTab(store: store)
                case .trigger: TriggerTab(store: store)
                case .sound: SoundTab(store: store)
                case .ignore: IgnoreTab(store: store)
                }
            }
            .navigationTitle((state.pane ?? .trigger).title)
        }
        .frame(width: 780, height: 620)
    }

    private func row(_ p: SettingsPane) -> some View {
        Label { Text(p.title) } icon: { SettingsIcon(symbol: p.symbol, tint: p.tint) }
            .padding(.vertical, 2)
            .tag(p)
    }
}

// MARK: - Items

struct ItemsTab: View {
    @ObservedObject var store: Store
    private let selectionState = State(initialValue: Set<UUID>())
    private var selection: Set<UUID> {
        get { selectionState.wrappedValue }
        nonmutating set { selectionState.wrappedValue = newValue }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Same look as the grouped forms on the other pages: rounded cards, hairline separators.
            HStack {
                Text("轉盤內容")
                Spacer()
                Picker("轉盤內容", selection: $store.config.mode) {
                    Text("自訂項目").tag(WheelMode.items)
                    Text("執行中的 App").tag(WheelMode.running)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .settingsCard()
            .padding(.bottom, 12)

            List(selection: selectionState.projectedValue) {
                ForEach(store.config.items) { item in
                    // Separators drawn by the row itself, centred between rows and inset like the
                    // grouped forms (the List's own ones hug the next row and run to the edge).
                    ItemRow(item: item, showsSeparator: item.id != store.config.items.last?.id).tag(item.id)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10))
                }
                .onMove { store.config.items.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { store.config.items.remove(atOffsets: $0) }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .settingsCard()
            .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                for p in providers {
                    _ = p.loadObject(ofClass: URL.self) { url, _ in
                        guard let url else { return }
                        DispatchQueue.main.async { store.add(paths: [url.path]) }
                    }
                }
                return true
            }
            .disabled(store.config.mode == .running)
            .opacity(store.config.mode == .running ? 0.5 : 1)

            HStack {
                Button { pick() } label: { Label("加入…", systemImage: "plus") }
                Button {
                    store.config.items.removeAll { selection.contains($0.id) }
                    selection.removeAll()
                } label: { Label("移除", systemImage: "minus") }
                    .disabled(selection.isEmpty)
                Spacer()
                Button { move(-1) } label: { Image(systemName: "arrow.up") }
                    .disabled(selection.isEmpty).help("上移")
                Button { move(1) } label: { Image(systemName: "arrow.down") }
                    .disabled(selection.isEmpty).help("下移")
            }
            .padding(.top, 4)
            Text("可拖入 App、檔案夾或檔案。拖曳列、用箭頭，或開啟預覽後直接在轉盤上拖曳圖示調整順序（第一個在正上方，順時針排列）。")
                .font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 10)
        }
        .padding(20)
    }

    /// Moves the selected rows one step up (-1) or down (+1), keeping their relative order.
    private func move(_ delta: Int) {
        var items = store.config.items
        let idx = items.indices.filter { selection.contains(items[$0].id) }
        guard !idx.isEmpty else { return }
        if delta < 0 {
            guard idx.first! > 0 else { return }
            for i in idx { items.swapAt(i, i - 1) }
        } else {
            guard idx.last! < items.count - 1 else { return }
            for i in idx.reversed() { items.swapAt(i, i + 1) }
        }
        store.config.items = items
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK { store.add(paths: panel.urls.map { $0.path }) }
    }
}

// MARK: - Appearance

struct AppearanceTab: View {
    @ObservedObject var store: Store

    var body: some View {
        Form {
            Section("轉盤") {
                Picker("主題", selection: $store.config.theme) {
                    Text("深色").tag(WheelTheme.dark)
                    Text("淺色").tag(WheelTheme.light)
                    Text("自動").tag(WheelTheme.system)
                }
                Picker("材質", selection: $store.config.style) {
                    Text("霧面").tag(WheelStyle.frosted)
                    Text("純色").tag(WheelStyle.solid)
                }
                slider("背景不透明度", $store.config.backgroundDepth, 0...1, percent: true)
                slider("轉盤陰影", $store.config.ringShadow, 0...1, percent: true)
                slider("轉盤大小", $store.config.size, 240...720)
                slider("環的粗細", $store.config.thickness, 50...220)
            }
            Section("選取效果") {
                Picker("選取樣式", selection: $store.config.highlightStyle) {
                    Text("圖示主色光暈").tag(HighlightStyle.iconGlow)
                    Text("實色色塊").tag(HighlightStyle.solid)
                }
                LabeledContent("色塊顏色") {
                    HStack {
                        Toggle("使用系統強調色", isOn: Binding(
                            get: { store.config.highlightHex == nil },
                            set: { on in
                                store.config.highlightHex = on ? nil : (NSColor.controlAccentColor.hexString ?? "0A84FF")
                            }))
                        ColorPicker("", selection: Binding(
                            get: { Color(nsColor: store.config.highlightColor) },
                            set: { store.config.highlightHex = NSColor($0).hexString }), supportsOpacity: false)
                            .labelsHidden()
                            .disabled(store.config.highlightHex == nil)
                    }
                }
                .disabled(store.config.highlightStyle == .iconGlow)
                slider(store.config.highlightStyle == .iconGlow ? "光暈強度" : "色塊不透明度",
                       $store.config.highlightOpacity, 0.15...1, percent: true)
            }
            Section("圖示") {
                slider("圖示大小", $store.config.iconSize, 24...128)
                slider("圖示陰影", $store.config.iconShadow, 0...1, percent: true)
                Toggle("顯示項目名稱", isOn: $store.config.showNames)
                Toggle("顯示執行中指示點", isOn: $store.config.showRunningDot)
            }
            Section("背景") {
                Picker("叫出轉盤時的背景", selection: $store.config.backdropStyle) {
                    Text("模糊").tag(BackdropStyle.snapshot)
                    Text("系統霧面").tag(BackdropStyle.blur)
                    Text("只調暗").tag(BackdropStyle.dim)
                    Text("不變").tag(BackdropStyle.none)
                }
                switch store.config.backdropStyle {
                case .snapshot:
                    LabeledContent {
                        HStack {
                            Slider(value: $store.config.backdropRadius, in: 1...80).labelsHidden().frame(maxWidth: 260)
                            Text("\(Int(store.config.backdropRadius))")
                                .monospacedDigit().frame(width: 40, alignment: .trailing).foregroundStyle(.secondary)
                        }
                    } label: { Text("模糊程度") }
                    slider("色彩飽和度", $store.config.backdropSaturation, 0...2.5, percent: true)
                case .blur, .dim:
                    slider(store.config.backdropStyle == .dim ? "調暗程度" : "霧面濃度",
                           $store.config.backdropStrength, 0.1...1, percent: true)
                case .none:
                    EmptyView()
                }
                if store.config.backdropStyle != .none {
                    slider("顆粒感", $store.config.backdropGrain, 0...1, percent: true)
                    LabeledContent("色調") { TintSwatches(hex: $store.config.backdropTintHex) }
                    if store.config.backdropTintHex != nil {
                        slider("色調濃度", $store.config.backdropTintOpacity, 0...1, percent: true)
                    }
                }
            }
            Section("位置與動態") {
                Picker("出現位置", selection: $store.config.position) {
                    Text("螢幕中央").tag(WheelPosition.screenCenter)
                    Text("游標位置").tag(WheelPosition.atCursor)
                }
                Toggle("出現在螢幕中央時，把游標移到轉盤中心", isOn: $store.config.moveCursorToCenter)
                    .disabled(store.config.position != .screenCenter)
                Toggle("淡入動畫", isOn: $store.config.animate)
                Toggle("觸覺回饋（觸控式軌跡板）", isOn: $store.config.haptics)
            }
        }
        .formStyle(.grouped)
    }

    private func slider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>,
                        percent: Bool = false) -> some View {
        LabeledContent(title) {
            HStack {
                Slider(value: value, in: range).labelsHidden().frame(maxWidth: 260)
                Text(percent ? "\(Int((value.wrappedValue * 100).rounded()))%" : "\(Int(value.wrappedValue))")
                    .monospacedDigit().frame(width: 40, alignment: .trailing).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Sound

struct SoundTab: View {
    @ObservedObject var store: Store

    var body: some View {
        Form {
            Section("聲音") {
                Toggle("啟用音效", isOn: $store.config.soundEnabled)
                LabeledContent {
                    Slider(value: $store.config.soundVolume, in: 0...1).labelsHidden().frame(maxWidth: 360)
                } label: {
                    Text("音效音量")
                    Text("\(Int((store.config.soundVolume * 100).rounded()))%").monospacedDigit()
                }
                .disabled(!store.config.soundEnabled)
                LabeledContent("音效主題") {
                    HStack(spacing: 10) {
                        Picker("", selection: $store.config.soundTheme) {
                            ForEach(SoundTheme.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .labelsHidden().fixedSize()
                        Button { preview() } label: {
                            Image(systemName: "play.circle").font(.system(size: 18)).foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain).help("試聽")
                    }
                }
                .disabled(!store.config.soundEnabled)
                Toggle(isOn: $store.config.pitchByPosition) {
                    Text("懸停依位置變音高")
                    Text("每個選項的音高不同，聽聲音就知道在哪個位置")
                }
                .disabled(!store.config.soundEnabled)
            }
        }
        .formStyle(.grouped)
        .onChange(of: store.config.soundTheme) { _ in preview() }
    }

    private func preview() {
        let c = store.config
        SoundPlayer.shared.preview(theme: c.soundTheme, volume: c.soundVolume, pitchByPosition: c.pitchByPosition)
    }
}

// MARK: - Trigger

struct TriggerTab: View {
    @ObservedObject var store: Store
    @ObservedObject var recorder = ShortcutRecorder.shared
    @ObservedObject var state = AppState.shared
    private let loginItemState = State(initialValue: SMAppService.mainApp.status == .enabled)
    private let loginErrorState = State(initialValue: String?.none)
    private var loginItem: Bool {
        get { loginItemState.wrappedValue }
        nonmutating set { loginItemState.wrappedValue = newValue }
    }
    private var loginError: String? {
        get { loginErrorState.wrappedValue }
        nonmutating set { loginErrorState.wrappedValue = newValue }
    }

    var body: some View {
        Form {
            Section {
                Toggle("登入時自動啟動", isOn: Binding(
                    get: { loginItem },
                    set: { on in
                        do {
                            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                            loginError = nil
                        } catch {
                            loginError = error.localizedDescription
                        }
                        loginItem = SMAppService.mainApp.status == .enabled
                    }))
                if let loginError {
                    Text(loginError).font(.caption).foregroundStyle(.red)
                }
            }
            Section {
                LabeledContent("快速鍵") {
                    HStack {
                        Button {
                            recorder.toggle()
                        } label: {
                            Text(recorder.recording ? "請按下快速鍵…（Esc 取消）" : shortcutLabel(store.config))
                                .frame(minWidth: 150)
                        }
                        Button("還原預設") {
                            recorder.stop()
                            var c = store.config
                            c.keyCode = nil
                            c.keyLabel = nil
                            c.modifiers = Config().modifiers
                            store.config = c
                        }
                    }
                }
                if let m = recorder.message {
                    Text(m).font(.callout).foregroundStyle(.red)
                }
                if state.hotKeyFailed {
                    Text("這組快速鍵無法註冊，可能已被系統或其他 App 佔用，請換一組。").font(.callout).foregroundStyle(.red)
                }
                LabeledContent {
                    HStack {
                        Slider(value: $store.config.holdDelay, in: 0...0.6).labelsHidden().frame(maxWidth: 260)
                        Text(String(format: "%.2f 秒", store.config.holdDelay))
                            .monospacedDigit().frame(width: 56, alignment: .trailing).foregroundStyle(.secondary)
                    }
                } label: {
                    Text("按住多久後出現")
                }
                .disabled(store.config.keyCode != nil)
            } header: {
                Text("快速鍵")
            } footer: {
                Text("點一下按鈕後按下想要的組合。只按修飾鍵（例如 ⌥⌘）再全部放開，就是「按住修飾鍵」模式；修飾鍵加一個按鍵（例如 ⌥Space）則是一般快速鍵。按住 \(shortcutLabel(store.config)) 叫出轉盤，移到項目上放開即可開啟。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                LabeledContent {
                    HStack {
                        Slider(value: $store.config.deadZone, in: 0.1...1).labelsHidden().frame(maxWidth: 260)
                        Text(store.config.deadZone < 0.35 ? "靈敏" : (store.config.deadZone > 0.7 ? "遲鈍" : "適中"))
                            .frame(width: 56, alignment: .trailing).foregroundStyle(.secondary)
                    }
                } label: {
                    Text("選取靈敏度")
                    Text("往左：稍微離開中心就選取；往右：要接近圓環才選取")
                }
                Toggle("游標移到圓環外面就取消選取", isOn: $store.config.cancelOutside)
                LabeledContent {
                    HStack {
                        Slider(value: $store.config.outerTolerance, in: 0...200).labelsHidden().frame(maxWidth: 260)
                        Text("\(Int(store.config.outerTolerance)) pt")
                            .monospacedDigit().frame(width: 56, alignment: .trailing).foregroundStyle(.secondary)
                    }
                } label: {
                    Text("圓環外的緩衝距離")
                }
                .disabled(!store.config.cancelOutside)
            } header: {
                Text("選取")
            } footer: {
                Text("放開按鍵會開啟目前選取的項目。不想開啟任何項目時：把游標移回中心、移到圓環外面，或按任何其他鍵（例如 Esc），再放開即可。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Ignore list

struct IgnoreTab: View {
    @ObservedObject var store: Store
    @State private var selection = Set<String>()

    var body: some View {
        Form {
            Section {
                Toggle("啟用忽略名單", isOn: $store.config.ignoreEnabled)
            } footer: {
                Text("下列 App 在最前面使用時，按快速鍵不會叫出 RingDeck。適合遊戲、遠端桌面或本身也用同組快速鍵的軟體。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("不要出現 RingDeck 的 App") {
                if store.config.ignoredApps.isEmpty {
                    Text("尚未加入任何 App").foregroundStyle(.secondary)
                }
                ForEach(store.config.ignoredApps, id: \.self) { path in
                    HStack(spacing: 10) {
                        Image(nsImage: IconCache.icon(path)).resizable().frame(width: 24, height: 24)
                        Text(Item(path: path).name)
                        Spacer()
                        Button {
                            store.config.ignoredApps.removeAll { $0 == path }
                        } label: {
                            Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain).help("移除")
                    }
                }
                HStack {
                    Button { pick() } label: { Label("加入 App…", systemImage: "plus") }
                    Menu {
                        ForEach(runningApps(), id: \.self) { path in
                            Button(Item(path: path).name) { add(path) }
                        }
                    } label: {
                        Label("從執行中的 App 加入", systemImage: "app.badge")
                    }
                    .fixedSize()
                    Spacer()
                }
            }
            .disabled(!store.config.ignoreEnabled)
        }
        .formStyle(.grouped)
    }

    private func add(_ path: String) {
        let p = path.hasSuffix("/") ? String(path.dropLast()) : path
        if !store.config.ignoredApps.contains(p) { store.config.ignoredApps.append(p) }
    }

    private func runningApps() -> [String] {
        let me = Bundle.main.bundleIdentifier
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != me }
            .compactMap { $0.bundleURL?.path }
            .filter { !store.config.ignoredApps.contains($0) }
            .sorted { Item(path: $0).name.localizedStandardCompare(Item(path: $1).name) == .orderedAscending }
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK { panel.urls.forEach { add($0.path) } }
    }
}

// MARK: - Conversion

struct ConvertTab: View {
    @ObservedObject var store: Store

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $store.config.dragToConvert) {
                    Text("拖曳檔案時可叫出轉盤")
                    Text("關閉後，拖著檔案按快速鍵不會出現轉盤，可避免誤觸")
                }
            }
            Section("怎麼用") {
                step(1, "在 Finder 拖著檔案時，按住 \(shortcutLabel(store.config)) 叫出轉盤")
                step(2, "把檔案放到轉盤中間的虛線圓圈")
                step(3, "轉盤會換成可轉換的格式，移到想要的格式上點一下即可（按 Esc 取消）")
                Text("轉好的檔案會存在原檔旁邊。也可以一次拖多個檔案；選「建立壓縮檔」再挑格式，會把它們包成同一個壓縮檔，拖入壓縮檔則會出現「解壓縮檔案」和「預覽壓縮檔內容」。把檔案放到某個 App 那一格，則會直接用那個 App 打開。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .disabled(!store.config.dragToConvert)
            Section("支援的格式") {
                formats("圖片", "photo", "JPG、PNG、HEIC、TIFF、GIF、BMP、PDF（SVG 也能轉）")
                formats("影片", "film", "MP4、MOV、M4V，或只取聲音存成 M4A")
                formats("音訊", "waveform", "M4A、WAV、AIFF、CAF")
                formats("文件", "doc.text", "DOCX、PDF、RTF、TXT、HTML、ODT、DOC")
                formats("壓縮", "doc.zipper", "ZIP、7Z、TAR.GZ、TAR.XZ、TAR.BZ2、TAR")
                formats("解壓縮", "archivebox", "ZIP、TAR、TAR.GZ、TGZ、GZ、BZ2、XZ、7Z、RAR")
            }
        }
        .formStyle(.grouped)
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(n)").font(.callout.weight(.semibold)).foregroundStyle(.white)
                .frame(width: 20, height: 20).background(Circle().fill(Color.accentColor))
            Text(text)
        }
    }

    private func formats(_ title: String, _ symbol: String, _ list: String) -> some View {
        LabeledContent {
            Text(list).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
        } label: {
            Label(title, systemImage: symbol)
        }
    }
}

/// A row of colour dots for the background tint (first one = none).
struct TintSwatches: View {
    @Binding var hex: String?
    private let presets: [(String?, String)] = [
        (nil, "無"), ("0A84FF", "藍"), ("BF5AF2", "紫"), ("FF375F", "粉"), ("FF453A", "紅"),
        ("FF9F0A", "橘"), ("FFD60A", "黃"), ("30D158", "綠"), ("8E8E93", "石墨"), ("000000", "黑"),
    ]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(presets, id: \.1) { p in
                Button { hex = p.0 } label: {
                    ZStack {
                        if let h = p.0, let c = NSColor(hex: h) {
                            Circle().fill(Color(nsColor: c))
                        } else {
                            Circle().strokeBorder(.secondary, lineWidth: 1)
                            Image(systemName: "slash.circle").font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 18, height: 18)
                    .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: hex == p.0 ? 2 : 0).padding(-3))
                }
                .buttonStyle(.plain).help(p.1)
            }
            ColorPicker("", selection: Binding(
                get: { Color(nsColor: hex.flatMap { NSColor(hex: $0) } ?? .systemBlue) },
                set: { hex = NSColor($0).hexString }), supportsOpacity: false)
                .labelsHidden().help("自訂顏色")
        }
    }
}

/// 關於: app icon, version, update status and switches, and links to the GitHub project.
struct AboutTab: View {
    @ObservedObject var store: Store
    @ObservedObject var updater = Updater.shared
    private static let project = URL(string: "https://github.com/\(Updater.repo)")!
    private static let releases = URL(string: "https://github.com/\(Updater.repo)/releases")!

    private var busy: Bool {
        if updater.state == .checking { return true }
        if case .installing = updater.state { return true }
        return false
    }

    var body: some View {
        Form {
            Section {
                VStack(spacing: 6) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable().frame(width: 96, height: 96)
                    Text("RingDeck").font(.title2.weight(.bold)).padding(.top, 4)
                    Text("版本 \(Updater.currentVersion)").monospacedDigit()
                    Text("macOS 環形啟動器，按住快速鍵就能叫出一圈 App。")
                        .font(.callout).foregroundStyle(.secondary)
                    status.font(.callout.weight(.medium)).padding(.top, 10)
                    actionButton.padding(.top, 2)
                    if let t = updater.lastChecked {
                        Text("上次檢查時間：\(t.formatted(date: .omitted, time: .shortened))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if case .available(_, let notes) = updater.state, !notes.isEmpty {
                        Text(notes).font(.caption).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center).textSelection(.enabled).padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }
            Section("更新項目") {
                Toggle("自動下載並安裝更新", isOn: $store.config.autoInstallUpdates)
                Toggle("新版本推出時通知", isOn: $store.config.notifyUpdates)
                    .disabled(store.config.autoInstallUpdates)
            }
            Section {
                HStack(spacing: 10) {
                    Link("GitHub 專案頁面", destination: Self.project)
                    Text("|").foregroundStyle(.tertiary)
                    Link("版本記錄", destination: Self.releases)
                }
                .font(.callout)
                .frame(maxWidth: .infinity)
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var status: some View {
        switch updater.state {
        case .idle:
            Text(" ")
        case .checking:
            HStack(spacing: 6) { ProgressView().controlSize(.small); Text("檢查中…") }.foregroundStyle(.secondary)
        case .upToDate:
            Label("目前版本為最新版本", systemImage: "checkmark").foregroundStyle(.green)
        case .available(let v, _):
            Label("有新版本 \(v)", systemImage: "arrow.down.circle.fill").foregroundStyle(Color.accentColor)
        case .installing(let msg):
            HStack(spacing: 6) { ProgressView().controlSize(.small); Text(msg) }.foregroundStyle(.secondary)
        case .failed(let msg):
            Label(msg, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }

    @ViewBuilder private var actionButton: some View {
        if case .available(let v, _) = updater.state {
            Button("下載並安裝") { updater.install(version: v) }.buttonStyle(.borderedProminent)
        } else {
            Button("檢查更新") { updater.check() }.disabled(busy)
        }
    }
}

/// One launcher item in the System Settings style: 32 pt icon, name, and the path as a fixed
/// second line (so rows never change height). On hover the kind tag on the right becomes a
/// "show in Finder" button of the same width.
struct ItemRow: View {
    let item: Item
    var showsSeparator = false
    @State private var hovering = false

    private var kind: String {
        if item.isApp { return "App" }
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: item.path, isDirectory: &isDir)
        return isDir.boolValue ? "檔案夾" : "檔案"
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: IconCache.icon(item.path)).resizable().frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.system(size: 13)).lineLimit(1)
                Text(item.exists ? (item.path as NSString).abbreviatingWithTildeInPath : "找不到這個項目")
                    .font(.system(size: 11))
                    .foregroundStyle(item.exists ? Color.secondary : Color.red)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            ZStack(alignment: .trailing) {
                Text(kind).font(.system(size: 11)).foregroundStyle(.tertiary)
                    .opacity(hovering && item.exists ? 0 : 1)
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([item.url])
                } label: {
                    Image(systemName: "magnifyingglass.circle.fill").font(.system(size: 16))
                }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("在 Finder 中顯示")
                .opacity(hovering && item.exists ? 1 : 0)
            }
            .frame(width: 48, alignment: .trailing)
        }
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) {
            if showsSeparator {
                Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 1)
                    // full width of the row, from the icon's left edge
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help(item.path)
    }
}

extension View {
    /// The rounded "card" of a grouped Form (System Settings style), for views that can't live in a Form.
    func settingsCard() -> some View {
        background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.045)))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.07)))
    }
}
