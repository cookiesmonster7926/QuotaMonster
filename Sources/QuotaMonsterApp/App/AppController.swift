import AppKit
import QuotaMonsterCore

@MainActor
final class AppController: NSObject, NSApplicationDelegate {
    private var store: DataStore?
    var statusItem: StatusItemController?
    private var presenter: NotificationPresenter?
    private var ticker: Timer?
    private var shell: MainShell?
    private let launch: @MainActor (AppController) -> DataStore
    private let makeShell: @MainActor (DataStore) -> MainShell
    private let reply: @MainActor () -> Void

    /// ⚠️ 三個都沒有預設值：真的啟動會佔一個選單列圖示、讀使用者的檔、開得出視窗。
    /// 測試漏傳要是編譯錯誤。
    init(launch: @escaping @MainActor (AppController) -> DataStore,
         makeShell: @escaping @MainActor (DataStore) -> MainShell,
         reply: @escaping @MainActor () -> Void) {
        self.launch = launch
        self.makeShell = makeShell
        self.reply = reply
        super.init()
    }

    /// 出貨用的接法。**只有 `main.swift` 可以叫它。**
    static func shipping() -> AppController {
        AppController(
            launch: { $0.launchMenuBar() },
            makeShell: { MainShell(store: $0, present: WindowPresentation.front) },
            reply: { NSApp.reply(toApplicationShouldTerminate: true) })
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        let store = launch(self)
        self.store = store
        let shell = makeShell(store)
        shell.start()
        self.shell = shell
        statusItem?.panelUsage = shell.panelUsage
        statusItem?.panelTickets = shell.panelTickets
    }

    /// 在 Finder 或 Dock 再打開一次 app。
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        shell?.reopen()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        shell?.terminate(reply: reply) ?? .terminateNow
    }

    /// 選單列圖示、通知、三秒一拍。
    private func launchMenuBar() -> DataStore {
        let store = DataStore()
        let item = StatusItemController(store: store)
        self.store = store
        self.statusItem = item

        // 通知的送出端。位置錨在選單列圖示上 —— 眼睛本來就要往那裡去。
        let presenter = NotificationPresenter(anchor: { [weak item] in item?.screenAnchor })
        presenter.onTransientSignal { [weak item] in item?.pulse() ?? false }
        self.presenter = presenter
        store.attach(presenter: presenter)

        // 冷啟動第一聲要 ~97ms 才進得了音訊管線，之後只要 ~8ms。
        // 第一次通知正好是最需要準時的那一次。
        AlertSound.warmUp()

        store.start()

        // 資料每 3 秒刷新，圖示跟著重畫（狀態沒變就不重畫）。
        let t = Timer(timeInterval: DataStore.refreshInterval, repeats: true) { [weak item] _ in
            Task { @MainActor in item?.render() }
        }
        RunLoop.main.add(t, forMode: .common)
        ticker = t
        return store
    }

    func applicationWillTerminate(_ note: Notification) {
        ticker?.invalidate()
        store?.stop()
    }
}
