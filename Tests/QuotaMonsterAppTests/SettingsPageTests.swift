import AppKit
import SwiftUI
import Testing
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// 偏好分兩層：小視窗只留常用的，其餘在設定頁。帳號、電腦、數字全部是編的。
///
/// 按鈕是經由行程內的可及性樹**真的按下去**，再看偏好哪一格變了 —— 不是比對一份宣告清單。
/// 視窗放在螢幕外、不帶到前景；試聽、登入時啟動、herdr 全是替身。
@Suite("偏好 —— 小視窗與設定頁", .serialized)
@MainActor
struct SettingsPageTests {

    // ── 畫面 ───────────────────────────────────────────────────

    /// 一扇螢幕外的視窗裝一個 view。
    @MainActor
    final class Host {
        let window: NSWindow
        var root: NSView { window.contentView! }

        init(_ view: some View, size: NSSize? = nil) {
            _ = NSApplication.shared
            let hosting = NSHostingView(rootView: view)
            if size != nil { hosting.sizingOptions = [] }
            let size = size ?? hosting.fittingSize
            hosting.frame = NSRect(origin: .zero, size: size)
            window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless],
                              backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            Host.show(window)
        }

        init(existing window: NSWindow) {
            self.window = window
            Host.show(window)
        }

        static func show(_ window: NSWindow) {
            window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
            window.orderFrontRegardless()
            // 沒有輔助工具連著時，SwiftUI 不建可及性樹。只影響這個測試行程。
            NSApp.accessibilitySetValue(
                true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
            window.contentView?.layoutSubtreeIfNeeded()
            settle()
        }

        static func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }

        private func nodes() -> [(id: String, node: NSObject)] {
            var out: [(String, NSObject)] = []
            func walk(_ element: Any, _ depth: Int) {
                guard depth < 40, let node = element as? NSObject else { return }
                if node.responds(to: NSSelectorFromString("accessibilityIdentifier")),
                   let id = node.value(forKey: "accessibilityIdentifier") as? String, !id.isEmpty {
                    out.append((id, node))
                }
                if node.responds(to: NSSelectorFromString("accessibilityChildren")),
                   let children = node.value(forKey: "accessibilityChildren") as? [Any] {
                    for child in children { walk(child, depth + 1) }
                }
            }
            walk(root, 0)
            return out
        }

        var ids: [String] { nodes().map(\.id) }

        /// 一個可以按（或打字）的東西，照可及性樹報出來的樣子。
        struct Control {
            let id: String
            let label: String
            let value: String?
            let selected: Bool
        }

        var controls: [Control] {
            var out: [Control] = []
            func text(_ node: NSObject, _ key: String) -> String? {
                node.responds(to: NSSelectorFromString(key)) ? node.value(forKey: key) as? String : nil
            }
            func walk(_ element: Any, _ depth: Int) {
                guard depth < 40, let node = element as? NSObject else { return }
                let role = text(node, "accessibilityRole") ?? ""
                // 系統捲軸自己的箭頭與翻頁區沒有標籤，不是我們的控制項。
                if role == NSAccessibility.Role.scrollBar.rawValue { return }
                if [NSAccessibility.Role.button, .textField, .checkBox].map(\.rawValue).contains(role) {
                    let selected = node.responds(to: NSSelectorFromString("isAccessibilitySelected"))
                        && (node.value(forKey: "accessibilitySelected") as? Bool) == true
                    out.append(Control(id: text(node, "accessibilityIdentifier") ?? "",
                                       label: text(node, "accessibilityLabel") ?? "",
                                       value: text(node, "accessibilityValue"),
                                       selected: selected))
                }
                if node.responds(to: NSSelectorFromString("accessibilityChildren")),
                   let children = node.value(forKey: "accessibilityChildren") as? [Any] {
                    for child in children { walk(child, depth + 1) }
                }
            }
            walk(root, 0)
            return out
        }

        /// - Returns: false ＝ 畫面上沒有這一顆。
        @discardableResult
        func press(_ id: String) -> Bool {
            guard let node = nodes().first(where: { $0.id == id })?.node else { return false }
            _ = node.perform(NSSelectorFromString("accessibilityPerformPress"))
            Host.settle()
            return true
        }

        func views<T: NSView>(_ type: T.Type) -> [T] {
            func walk(_ view: NSView) -> [T] {
                (view as? T).map { [$0] } ?? view.subviews.flatMap(walk)
            }
            return walk(root)
        }

        var textFields: [NSTextField] { views(NSTextField.self).filter(\.isEditable) }

        func type(_ text: String, into field: NSTextField) {
            window.makeFirstResponder(field)
            field.currentEditor()?.insertText(text)
            Host.settle()
        }

        func picture() throws -> Data {
            Host.settle()
            root.layoutSubtreeIfNeeded()
            let rep = try #require(root.bitmapImageRepForCachingDisplay(in: root.bounds))
            root.cacheDisplay(in: root.bounds, to: rep)
            return try #require(rep.representation(using: .png, properties: [:]))
        }

        func close() { window.close() }
    }

    // ── 造資料 ─────────────────────────────────────────────────

    let now = Date()

    final class Calls {
        var played = 0
        var login: LoginItemState = .off
        var actions: [LoginItemState.Action] = []
    }

    /// `accounts` 個帳號、三台電腦（這台、WIN-DESKTOP、LAB-BOX）。
    func store(accounts: Int = 2, computers: Int = 3) throws -> DataStore {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-settings-\(UUID().uuidString)")
        let store = DataStore(home: home)
        // ⚠️ 打開 herdr 開關不可以真的去找、去執行 herdr。
        store.makeRemoteMonitor = {
            RemoteMonitor(home: $0, find: { _ in nil }, run: { _, _, _, _ in fatalError("不可執行") })
        }
        // ⚠️ 有版本號的話，打開「看看有沒有新版」會真的連網。
        try #require(store.currentVersion == nil)
        store.refresh()
        let specs = DemoAccounts.specs(accounts, now: now)
        store.seedSyntheticAccounts(DemoAccounts.board(specs, now: now), sessionAccounts: [:])
        var tracker = RexHostsTracker()
        tracker.listStarted(now: now)
        let hosts = [("demo-1", "WIN-DESKTOP"), ("demo-2", "LAB-BOX")].prefix(computers - 1)
            .map { RexHost(id: $0.0, label: $0.1,
                           httpsAddress: "https://\($0.0).example.invalid", sshOnly: false) }
        tracker.listRead(.success(RexHosts(homeLabel: "MAC-HOME", hosts: Array(hosts))), now: now)
        store.seedSyntheticRexHosts(tracker)
        return store
    }

    static let sounds = ["Demo-Chime", "Demo-Bell"]

    func page(_ store: DataStore, _ calls: Calls) -> SettingsPage {
        var page = SettingsPage(store: store, sounds: Self.sounds)
        page.play = { calls.played += 1 }
        page.loginState = { calls.login }
        page.applyLogin = { calls.actions.append($0); calls.login = $0 == .register ? .on : .off }
        return page
    }

    func quick(_ store: DataStore, _ calls: Calls, open: @escaping @MainActor () -> Void = {},
               maxHeight: CGFloat? = nil) -> PreferencesView {
        var view = PreferencesView(store: store, sounds: Self.sounds, maxHeight: maxHeight)
        view.play = { calls.played += 1 }
        view.openSettings = open
        return view
    }

    static let pageSize = NSSize(width: 1200, height: 724)

    /// 偏好的每一格 → 它現在寫在檔案裡的樣子。沒調過的格子不在裡面。
    func written(_ store: DataStore) throws -> [String: String] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(store.preferences)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try object.mapValues {
            String(decoding: try JSONSerialization.data(
                withJSONObject: $0, options: [.sortedKeys, .fragmentsAllowed]), as: UTF8.self)
        }
    }

    func changed(_ store: DataStore, _ act: () -> Void) throws -> Set<String> {
        let before = try written(store)
        act()
        let after = try written(store)
        return Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }
    }

    /// `Preferences` 的全部欄位 —— 從型別反推，新加一格這裡自己長出來。
    var allFields: Set<String> {
        Set(Mirror(reflecting: Preferences()).children.compactMap(\.label))
    }

    /// 兩個一起寫的那一組（見 `setQuota`、`setMachine`）。
    func expected(_ field: String) -> Set<String> {
        if field.hasPrefix("quota") { return ["quotaCritical", "quotaTight"] }
        // 勾別台電腦會順便記下它的名字。
        return field == "shownMachines" ? ["shownMachines", "machineNames"] : [field]
    }

    /// 把畫面上每一顆 `pref.*` 按一次；回傳改得到的欄位。
    func pressEverything(_ host: Host, _ store: DataStore) throws -> Set<String> {
        var reached: Set<String> = []
        for id in host.ids where id.hasPrefix("pref.") && id != "pref.more" {
            let field = String(id.split(separator: ".")[1])
            guard field != "nickname" else { continue }
            let diff = try changed(store) { host.press(id) }
            #expect(diff.isSubset(of: expected(field)), "\(id) 改到了 \(diff)")
            reached.formUnion(diff)
        }
        return reached
    }

    // ── 每一項都有入口 ─────────────────────────────────────────

    @Test("Preferences 的每一格在設定頁都改得到")
    func everyPreferenceHasAnEntry() throws {
        let store = try store(), calls = Calls()
        let host = Host(page(store, calls), size: Self.pageSize)
        defer { host.close() }
        var reached = try pressEverything(host, store)
        let field = try #require(host.textFields.first)
        reached.formUnion(try changed(store) { host.type("Desk", into: field) })
        #expect(reached == allFields, "沒有入口：\(allFields.subtracting(reached))")
    }

    @Test("暱稱欄打得進字，寫進那一個帳號")
    func theNicknameFieldTakesTyping() throws {
        let store = try store()
        let host = Host(page(store, Calls()), size: Self.pageSize)
        defer { host.close() }
        let fields = host.textFields
        try #require(fields.count == 2)
        host.type("Desk 2", into: fields[1])
        #expect(store.preferences.accountNicknames == [".claude-acct-b": "Desk 2"])
    }

    @Test("暱稱欄只在兩個以上帳號時出現", arguments: [1, 2, 3])
    func nicknameFieldsNeedTwoAccounts(accounts: Int) throws {
        let host = Host(page(try store(accounts: accounts), Calls()), size: Self.pageSize)
        defer { host.close() }
        #expect(host.textFields.count == (accounts > 1 ? accounts : 0))
    }

    // ── 門檻的按鈕 ─────────────────────────────────────────────

    /// 一組兩格現在的百分比。額度那一組順便檢查存的就是「整數百分比 ÷ 100」，沒有累加誤差。
    func pair(_ store: DataStore, quota: Bool) -> [Int] {
        guard quota else {
            return [store.contextThresholds.yellow, store.contextThresholds.red]
        }
        let t = store.quotaThresholds
        return [t.tight, t.critical].map { share in
            let percent = Int((share * 100).rounded())
            #expect(share == Double(percent) / 100, "存的是 \(share)")
            return percent
        }
    }

    struct Press: CustomTestStringConvertible {
        let id: String
        /// 這一顆改的是那一組的第幾格。
        let index: Int
        /// 一路按到底停在哪。
        let end: Int
        var quota: Bool { id.hasPrefix("pref.quota") }
        var testDescription: String { id }
    }

    /// 起點是預設值：額度 綠 50／紅 20，context 黃 70／紅 90。
    nonisolated static let presses = [
        Press(id: "pref.quotaTight.plus", index: 0, end: 90),
        Press(id: "pref.quotaTight.minus", index: 0, end: 25),
        Press(id: "pref.quotaCritical.plus", index: 1, end: 45),
        Press(id: "pref.quotaCritical.minus", index: 1, end: 5),
        Press(id: "pref.contextYellow.plus", index: 0, end: 85),
        Press(id: "pref.contextYellow.minus", index: 0, end: 5),
        Press(id: "pref.contextRed.plus", index: 1, end: 100),
        Press(id: "pref.contextRed.minus", index: 1, end: 75),
    ]

    @Test("門檻一路按到底：另一格不動，每一步都是 5 的倍數", arguments: presses)
    func thresholdsStepByFive(press: Press) throws {
        let store = try store()
        let host = Host(page(store, Calls()), size: Self.pageSize)
        defer { host.close() }
        let start = pair(store, quota: press.quota)
        var last = start
        for _ in 0..<40 {
            #expect(host.press(press.id))
            let now = pair(store, quota: press.quota)
            #expect(now[1 - press.index] == start[1 - press.index], "另一格動了：\(last) → \(now)")
            #expect(now[press.index] % 5 == 0, "\(last) → \(now)")
            if now == last { break }
            last = now
        }
        #expect(last[press.index] == press.end)
    }

    @Test("已經存成不是 5 倍數的舊值：按一下到那個方向的下一個 5 倍數", arguments: [
        ("pref.quotaTight.plus", [55, 49]), ("pref.quotaTight.minus", [50, 49]),
        ("pref.quotaCritical.plus", [51, 50]), ("pref.quotaCritical.minus", [51, 45]),
        ("pref.contextYellow.plus", [70, 88]), ("pref.contextYellow.minus", [65, 88]),
        ("pref.contextRed.plus", [67, 90]), ("pref.contextRed.minus", [67, 85]),
    ])
    func oldOffGridValuesSnap(id: String, expected: [Int]) throws {
        let store = try store()
        var p = store.preferences
        p.quotaTight = 0.51
        p.quotaCritical = 0.49
        p.contextYellow = 67
        p.contextRed = 88
        store.setPreferences(p)
        let host = Host(page(store, Calls()), size: Self.pageSize)
        defer { host.close() }
        #expect(host.press(id))
        #expect(pair(store, quota: id.hasPrefix("pref.quota")) == expected)
    }

    // ── 可及性 ─────────────────────────────────────────────────

    @Test("設定頁：每個可按的東西都有標籤，而且兩兩不同")
    func everyControlHasItsOwnLabel() throws {
        let host = Host(page(try store(), Calls()), size: Self.pageSize)
        defer { host.close() }
        let labels = host.controls.map(\.label)
        // 前提：暱稱欄、開關、左欄、勾選框、± 鍵都走到了。
        try #require(labels.count >= 25, "\(labels)")
        #expect(!labels.contains(""), "\(host.controls.filter { $0.label.isEmpty }.map(\.id))")
        let repeated = Dictionary(grouping: labels, by: { $0 }).filter { $0.value.count > 1 }.keys
        #expect(repeated.isEmpty, "重複：\(repeated.sorted())")
    }

    @Test("小視窗：每個可按的東西都有標籤，而且兩兩不同")
    func everyQuickControlHasItsOwnLabel() throws {
        let host = Host(quick(try store(), Calls()))
        defer { host.close() }
        let labels = host.controls.map(\.label)
        try #require(labels.count >= 8, "\(labels)")
        #expect(!labels.contains(""))
        #expect(Set(labels).count == labels.count, "\(labels)")
    }

    @Test("± 與前後鍵的標籤講得出是哪一項，value 是現值")
    func stepButtonsSayWhatTheyChange() throws {
        let host = Host(page(try store(), Calls()), size: Self.pageSize)
        defer { host.close() }
        let wanted: [(String, String, String)] = [
            ("pref.panelStyle.next", "版面，下一個", "完整"),
            ("pref.chartStyle.previous", "圖表樣式，上一個", "每日長條"),
            ("pref.quotaTight.minus", "綠色門檻，調低", "50%"),
            ("pref.quotaCritical.plus", "紅色門檻，調高", "20%"),
            ("pref.contextYellow.minus", "context 黃色門檻，調低", "70%"),
            ("pref.contextRed.plus", "context 紅色門檻，調高", "90%"),
            ("pref.morningHour.plus", "靜音到明早的時刻，調高", "08:00"),
        ]
        let controls = host.controls
        for (id, label, value) in wanted {
            let control = try #require(controls.first { $0.id == id }, "\(id)")
            #expect(control.label == label)
            #expect(control.value == value, "\(id)")
        }
    }

    @Test("暱稱欄的標籤帶資料夾名")
    func nicknameFieldsSayWhichAccount() throws {
        let host = Host(page(try store(), Calls()), size: Self.pageSize)
        defer { host.close() }
        // 要從可及性樹讀：SwiftUI 在有人走樹時才把標籤放到 AppKit 的欄位上。
        let labels = host.controls.map(\.label).filter { $0.hasPrefix("暱稱") }
        #expect(labels == ["暱稱，預設帳號", "暱稱，.claude-acct-b"])
    }

    @Test("左欄選中的那一項有 isSelected，而且只有它")
    func theSidebarMarksTheSelection() throws {
        let host = Host(page(try store(), Calls()), size: Self.pageSize)
        defer { host.close() }
        func selected() -> [String] {
            host.controls.filter { $0.id.hasPrefix("settings.category.") && $0.selected }.map(\.id)
        }
        #expect(selected() == ["settings.category.panel"])
        host.press("settings.category.notify")
        #expect(selected() == ["settings.category.notify"])
    }

    // ── 合成資料的暫存家目錄 ───────────────────────────────────

    @Test("demo 的暫存家目錄：刪得掉，只刪指定的那一個，不是它建的不刪")
    func demoHomesAreRemoved() throws {
        let files = FileManager.default
        let mine = DemoAccounts.temporaryHome(), other = DemoAccounts.temporaryHome()
        defer { DemoAccounts.discard(mine); DemoAccounts.discard(other) }
        _ = DemoAccounts.store(count: 2, now: now, home: mine)
        _ = DemoAccounts.store(count: 1, now: now, home: other)
        try #require(files.fileExists(atPath: mine.path) && files.fileExists(atPath: other.path))

        DemoAccounts.discard(mine)
        #expect(!files.fileExists(atPath: mine.path))
        #expect(files.fileExists(atPath: other.path))

        let outsider = files.temporaryDirectory.appendingPathComponent("qm-settings-\(UUID().uuidString)")
        try files.createDirectory(at: outsider, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: outsider) }
        DemoAccounts.discard(outsider)
        #expect(files.fileExists(atPath: outsider.path))
    }

    // ── 小視窗 ─────────────────────────────────────────────────

    @Test("小視窗只改得到版面、電腦、音效三格")
    func theQuickViewKeepsThreeThings() throws {
        let store = try store(), calls = Calls()
        let host = Host(quick(store, calls))
        defer { host.close() }
        #expect(try pressEverything(host, store)
                == ["panelStyle", "shownMachines", "machineNames", "alertSound"])
        #expect(host.textFields.isEmpty)
        #expect(calls.played > 0)
    }

    @Test("兩個帳號、三台電腦：小視窗在 400pt 以內")
    func theQuickViewIsShort() throws {
        let size = NSHostingController(rootView: quick(try store(), Calls())).view.fittingSize
        #expect(size.width == 380)
        #expect(size.height <= 400, "\(size.height)")
        #expect(size.height > 200)
    }

    @Test("兩邊寫同一個值：一邊按了，另一邊已經開著的畫面跟著變",
          arguments: ["pref.panelStyle.next", "pref.alertSound.next", "pref.shownMachines.rex:demo-2"])
    func theTwoViewsStayInSync(id: String) throws {
        for fromQuick in [true, false] {
            let store = try store(), calls = Calls()
            // 兩邊都先開好 —— 重建一個新的 view 一定讀得到新值，那樣測不出各存一份。
            let small = Host(quick(store, calls))
            let large = Host(page(store, calls), size: Self.pageSize)
            defer { small.close(); large.close() }
            // 音效在設定頁的「通知」卡，1200×724 的第一屏看不到，先捲過去。
            if id.contains("alertSound") { large.press("settings.category.notify") }
            if id.contains("shownMachines") { large.press("settings.category.machines") }
            let (source, other) = fromQuick ? (small, large) : (large, small)
            let before = try other.picture()
            let again = try other.picture()
            #expect(before == again, "沒按的時候畫面要是穩定的")
            #expect(source.press(id))
            #expect(try other.picture() != before, "\(fromQuick ? "小視窗" : "設定頁")按了 \(id)")
        }
    }

    // ── 開視窗 ─────────────────────────────────────────────────

    final class Shown { var windows: [NSWindow] = [] }

    @Test("「更多設定…」開設定視窗；再按帶到前面；關掉再開是新的")
    func moreSettingsOpensTheWindow() throws {
        let preferences = Shown(), settings = Shown()
        let settingsWindow = SettingsWindow { settings.windows.append($0) }
        let controller = PreferencesWindow(present: { preferences.windows.append($0) },
                                           settings: settingsWindow)
        controller.show(store: try store())
        let small = Host(existing: try #require(preferences.windows.first))
        defer { small.close() }

        #expect(small.press("pref.more"))
        try #require(settings.windows.count == 1)
        let first = settings.windows[0]
        #expect(first.contentView != nil)
        #expect(first.title == "QuotaMonster 設定")
        #expect(first.styleMask.contains(.resizable))
        #expect(first.canBecomeKey)
        #expect(first.level == .normal)
        #expect(first.contentMinSize == SettingsWindow.minSize, "\(first.contentMinSize)")

        small.press("pref.more")
        #expect(settings.windows.count == 2)
        #expect(settings.windows[1] === first)

        first.close()
        #expect(first.contentView == nil)
        #expect(settingsWindow.window == nil)
        small.press("pref.more")
        try #require(settings.windows.count == 3)
        #expect(settings.windows[2] !== first)
        settings.windows[2].close()
    }

    @Test("視窗尺寸：放得下用 1200×724，螢幕小就縮，不小於下限")
    func theWindowFitsTheScreen() {
        #expect(SettingsWindow.fitted(nil) == NSSize(width: 1200, height: 724))
        #expect(SettingsWindow.fitted(NSSize(width: 1470, height: 923))
                == NSSize(width: 1200, height: 724))
        #expect(SettingsWindow.fitted(NSSize(width: 1024, height: 640))
                == NSSize(width: 1024, height: 612))
        #expect(SettingsWindow.fitted(NSSize(width: 600, height: 400)) == SettingsWindow.minSize)
    }

    // ── 頁面 ───────────────────────────────────────────────────

    @Test("左欄一類一張卡，點了捲到那一段", arguments: [false, true])
    func theSidebarScrolls(smallest: Bool) throws {
        let size = smallest ? SettingsWindow.minSize : Self.pageSize
        let store = try store(), view = page(store, Calls())
        #expect(view.categories.map(\.title) == ["選單列面板", "額度", "通知", "電腦", "一般"])
        let host = Host(view, size: size)
        defer { host.close() }
        let scroll = try #require(host.views(NSScrollView.self).first)
        func offset() -> CGFloat { scroll.contentView.bounds.origin.y }
        let top = offset()
        #expect(host.press("settings.category.machines"))
        for _ in 0..<10 { Host.settle() }
        #expect(abs(offset() - top) > 100)
    }

    @Test("登入時啟動：照系統的狀態畫，按了走傳進來的那一支")
    func theLoginRow() throws {
        let calls = Calls(), host = Host(page(try store(), calls), size: Self.pageSize)
        defer { host.close() }
        #expect(host.press("login.toggle"))
        #expect(calls.actions == [.register])
        #expect(host.press("login.toggle"))
        #expect(calls.actions == [.register, .unregister])

        let blocked = Calls()
        blocked.login = .blockedBySystem
        let other = Host(page(try store(), blocked), size: Self.pageSize)
        defer { other.close() }
        other.press("login.toggle")
        #expect(blocked.actions == [.openSystemSettings])

        let bare = Calls()
        bare.login = .unavailable
        let none = Host(page(try store(), bare), size: Self.pageSize)
        defer { none.close() }
        #expect(!none.ids.contains("login.toggle"))
    }

    @Test("電腦清單：小視窗不寫狀態，設定頁寫")
    func theChecklistIsTerseInTheQuickView() throws {
        let store = try store()
        func picture(detailed: Bool) throws -> Data {
            let host = Host(MachineChecklist(store: store, detailed: detailed)
                                .frame(width: 600, height: 120))
            defer { host.close() }
            return try host.picture()
        }
        #expect(try picture(detailed: true) != picture(detailed: false))
    }
}
