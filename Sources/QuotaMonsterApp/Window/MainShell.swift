import AppKit
import QuotaMonsterCore

/// 主視窗跟 app 生命週期的接線：啟動、再打開、更多設定、結束。
@MainActor
final class MainShell {

    /// 結束 app 時最多等讀到一半的那一輪多久。不可以讓人關不掉 app、或擋住關機。
    static let terminateLimit: TimeInterval = 3

    let feeds: MainFeeds
    let window: MainWindow
    /// 面板的用量段，跟視窗聽同一個監看器。
    let panelUsage: PanelUsageModel
    /// 面板列上的工單進度。
    let panelTickets: PanelTicketsModel
    private let store: DataStore
    private var replied = false

    init(store: DataStore, feeds: MainFeeds, window: MainWindow) {
        self.store = store
        self.feeds = feeds
        self.window = window
        panelUsage = PanelUsageModel(store: store, feeds: feeds)
        panelTickets = PanelTicketsModel(store: store, feeds: feeds)
        feeds.onBoardPageUnwanted = { [weak window] in window?.pages?.releaseBoard() }
    }

    /// 正式的接法。`present` 一定要傳：見 `PresentWindow`。
    convenience init(store: DataStore, present: @escaping PresentWindow) {
        let feeds = MainFeeds.live(home: FileManager.default.homeDirectoryForCurrentUser)
        self.init(store: store, feeds: feeds,
                  window: MainWindow(store: store, feeds: feeds, present: present))
    }

    func start() {
        store.openMainWindow = { [weak window] tab in window?.show(tab: tab) }
        feeds.start()
    }

    /// 在 Finder 或 Dock 再打開一次 app。
    func reopen() {
        window.show(tab: .usage)
    }

    /// 停掉監看器；有一輪還在讀就等它把讀到的存完再放行。
    func terminate(limit: TimeInterval = MainShell.terminateLimit,
                   reply: @escaping @MainActor () -> Void) -> NSApplication.TerminateReply {
        let busy = feeds.isRunning
        feeds.stop()
        guard busy else { return .terminateNow }
        replied = false
        let once: @MainActor () -> Void = { [weak self] in
            guard let self, !self.replied else { return }
            self.replied = true
            reply()
        }
        // ⚠️ 上限用 run loop 的計時器，不用 Task：等放行時 run loop 在巢狀模式，
        // 如果 `terminate` 是從主佇列上叫的，主佇列上的工作要到放行之後才輪得到。
        let timer = Timer(timeInterval: limit, repeats: false) { _ in
            MainActor.assumeIsolated { once() }
        }
        RunLoop.main.add(timer, forMode: .common)
        Task { @MainActor [feeds] in
            await feeds.waitUntilIdle()
            timer.invalidate()
            once()
        }
        return .terminateLater
    }
}
