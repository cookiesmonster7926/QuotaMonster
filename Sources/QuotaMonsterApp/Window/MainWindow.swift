import AppKit
import SwiftUI
import QuotaMonsterCore

/// 把一扇視窗放上螢幕。**建構視窗的地方不給預設值**：測試漏傳要是編譯錯誤，
/// 不是在使用者的螢幕上開出一扇真的視窗。
typealias PresentWindow = @MainActor (NSWindow) -> Void

enum WindowPresentation {
    /// 出貨用的那一支。**只有出貨的接線可以傳它。**
    ///
    /// ⚠️ accessory app 的視窗預設拿不到鍵盤焦點 ——
    /// 一定要先把 app 帶到前景，再 `makeKeyAndOrderFront`。
    static let front: PresentWindow = { window in
        // 第一次打開才置中；已經開著的、縮到 Dock 的留在原地。
        if !window.isVisible, !window.isMiniaturized { window.center() }
        NSApp.activate(ignoringOtherApps: true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }
}

enum MainTab: String, CaseIterable, Sendable {
    case usage, tickets, settings

    var title: String {
        switch self {
        case .usage: "用量"
        case .tickets: "工單"
        case .settings: "設定"
        }
    }
}

/// app 沒有選單列，快捷鍵由視窗自己接。
class MainNSWindow: NSWindow {
    var pickTab: (@MainActor (MainTab) -> Void)?
    var quit: (@MainActor () -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command {
            let tabs: [String: MainTab] = ["1": .usage, "2": .tickets, "3": .settings]
            let key = event.charactersIgnoringModifiers ?? ""
            if let tab = tabs[key] {
                pickTab?(tab)
                return true
            }
            if key == "w" {
                close()
                return true
            }
            if key == "m" {
                miniaturize(nil)
                return true
            }
            if key == "q", let quit {
                quit()
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// 主視窗：用量、工單、設定三個分頁。
///
/// 開著的時候才有頁面與模型；關掉就全部放掉，下次打開是新的。監看器不歸它管生死
/// （`MainFeeds`），它只回報「哪一邊有人在看」。
@MainActor
final class MainWindow: NSObject, NSWindowDelegate {

    static let size = NSSize(width: 1200, height: 724)
    static let minSize = NSSize(width: 760, height: 480)

    private(set) var window: NSWindow?
    private(set) var pages: MainPages?
    private let store: DataStore
    private let feeds: MainFeeds
    private let present: PresentWindow
    private let isSeen: @MainActor (NSWindow) -> Bool
    private let sounds: @MainActor () -> [String]
    private let quit: @MainActor () -> Void
    /// 上一次算出來的「看不看得到」。
    private var seen = false

    init(store: DataStore, feeds: MainFeeds,
         present: @escaping PresentWindow,
         isSeen: @escaping @MainActor (NSWindow) -> Bool = { window in
             MainWindow.isSeen(visible: window.isVisible, miniaturized: window.isMiniaturized,
                               occlusion: window.occlusionState)
         },
         sounds: @escaping @MainActor () -> [String] = { AlertSound.available() },
         quit: @escaping @MainActor () -> Void = { NSApp.terminate(nil) }) {
        self.quit = quit
        self.store = store
        self.feeds = feeds
        self.present = present
        self.isSeen = isSeen
        self.sounds = sounds
        super.init()
        feeds.onUsageChange(by: .window) { [weak self] in self?.showUsage() }
        feeds.onBoardChange(by: .window) { [weak self] in self?.boardChanged() }
        // 建構的時候監看器還沒開始：存好的歸類第一輪就用得到。
        followPreferences()
    }

    /// 偏好裡跟用量資料有關的兩格，換了就跟上，視窗開不開都一樣。
    /// （工單頁的單位由 `MainRootView` 直接讀。）
    private func followPreferences() {
        let (unit, grouping) = withObservationTracking {
            (store.preferences.tokenUnitChoice, store.preferences.projectGroupingChoice)
        } onChange: { [weak self] in
            // 這裡是「快要換」的時候：排到下一拍才讀得到新的值，也重新登記。
            Task { @MainActor in self?.followPreferences() }
        }
        feeds.setProjectGrouping(grouping)
        if let pages, pages.usage.unit != unit { showUsage() }
    }

    /// 最小化、整扇被蓋住都算看不到。
    static func isSeen(visible: Bool, miniaturized: Bool,
                       occlusion: NSWindow.OcclusionState) -> Bool {
        visible && !miniaturized && occlusion.contains(.visible)
    }

    /// 螢幕比 1200×724 小就縮到放得下，但不小於下限。
    /// 分頁列跟標題列同一列（`fullSizeContentView`），所以內容高就是視窗高。
    static func fitted(_ visible: NSSize?) -> NSSize {
        guard let visible else { return size }
        return NSSize(width: max(minSize.width, min(size.width, visible.width)),
                      height: max(minSize.height, min(size.height, visible.height)))
    }

    /// 已經開著就切到那一頁並帶到最前。
    func show(tab: MainTab) {
        if let window {
            select(tab)
            present(window)
            return
        }
        let pages = MainPages(tab: tab)
        self.pages = pages
        showUsage()
        if tab == .tickets { showBoard() }
        let window = makeWindow(pages)
        self.window = window
        present(window)
        watch()
    }

    func select(_ tab: MainTab) {
        guard let pages else { return }
        if tab != pages.tab {
            // 換過去之前先備好：畫出來的第一格就是現在的。
            if tab == .usage { showUsage() }
            if tab == .tickets { showBoard() }
            pages.tab = tab
        }
        watch()
    }

    private func makeWindow(_ pages: MainPages) -> NSWindow {
        let root = MainRootView(pages: pages, store: store, sounds: sounds()) { [weak self] tab in
            self?.select(tab)
        }
        let hosting = FirstMouseHostingView(
            rootView: root.frame(minWidth: Self.minSize.width, minHeight: Self.minSize.height))
        // 內容蓋到標題列底下。不關掉安全區的話，最小高度會多算 40pt。
        hosting.safeAreaRegions = []
        // 只讓內容決定**下限**：理想大小與上限由視窗決定。
        // ⚠️ 直接設 `contentMinSize` 沒有用 —— hosting view 排版時會把它蓋掉
        //（〔實測〕`sizingOptions = []` 時讀回來是 0×0）。
        hosting.sizingOptions = [.minSize]
        let w = MainNSWindow(contentRect: NSRect(origin: .zero, size: Self.size),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable,
                                         .fullSizeContentView],
                             backing: .buffered, defer: false)
        // 空的工具列只為了讓標題列高到 40pt，紅綠燈才跟分頁列對得齊。
        w.toolbar = NSToolbar(identifier: "main")
        w.toolbarStyle = .unifiedCompact
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.titlebarSeparatorStyle = .none
        w.contentView = hosting
        w.title = "QuotaMonster"
        w.appearance = NSAppearance(named: .darkAqua)
        // ⚠️ 不設 level：這是一扇普通視窗。
        w.hidesOnDeactivate = false
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.pickTab = { [weak self] in self?.select($0) }
        w.quit = quit
        w.setContentSize(Self.fitted(NSScreen.main?.visibleFrame.size))
        return w
    }

    // ── 資料 ───────────────────────────────────────────────────

    private func showUsage() {
        let state = feeds.usage.state
        pages?.usage.show(book: state.value, status: UsagePageStatus(state), now: feeds.now(),
                          updatedAt: state.updatedAt, unit: store.preferences.tokenUnitChoice)
    }

    private func showBoard() {
        pages?.showBoard(feeds.board.snapshot, now: feeds.now(),
                         homeFolderName: feeds.homeFolderName)
    }

    /// 工單頁只在看得到的時候重建。
    private func boardChanged() {
        guard seen, pages?.tab == .tickets else { return }
        showBoard()
    }

    // ── 有沒有人在看 ───────────────────────────────────────────

    private func watch() {
        let visible = window.map(isSeen) ?? false
        let cameBack = visible && !seen
        seen = visible
        // 看不到的那段時間沒重畫，回來先用手上最新的補上。
        if cameBack {
            showUsage()
            if pages?.tab == .tickets { showBoard() }
        }
        feeds.setUsageWatched(visible && pages?.tab == .usage, by: .window)
        feeds.setBoardWatched(visible && pages?.tab == .tickets, by: .window)
    }

    func windowDidChangeOcclusionState(_ notification: Notification) { watch() }
    func windowDidMiniaturize(_ notification: Notification) { watch() }
    func windowDidDeminiaturize(_ notification: Notification) { watch() }

    /// 關掉就整個丟掉：頁面、選取、算好的頁都不留，也不在背後繼續重畫。
    func windowWillClose(_ notification: Notification) {
        window?.contentView = nil
        window = nil
        pages = nil
        watch()
    }
}
