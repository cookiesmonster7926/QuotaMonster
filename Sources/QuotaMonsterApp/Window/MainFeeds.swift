import Foundation
import Observation
import QuotaMonsterCore

/// 兩個監看器，跟 app 活得一樣久；主視窗（之後還有面板）從這裡拿資料。
@MainActor
final class MainFeeds {

    /// 誰在看。任何一個在看，監看器就用快的節奏。
    enum Viewer: Hashable { case window, panel }

    let usage: UsageLedgerMonitor<UsageBook>
    let board: BoardMonitor
    /// 家目錄的資料夾名；工單頁把同名的專案寫成「家目錄」。
    let homeFolderName: String
    let now: () -> Date
    private var usageViewers: Set<Viewer> = []
    private var boardViewers: Set<Viewer> = []

    init(usage: UsageLedgerMonitor<UsageBook>, board: BoardMonitor, homeFolderName: String,
         now: @escaping () -> Date = { Date() }) {
        self.usage = usage
        self.board = board
        self.homeFolderName = homeFolderName
        self.now = now
    }

    /// 正式的接法。
    ///
    /// - Parameters:
    ///   - ledgerStore: 帳本的資料夾；nil ＝ 正式的位置。
    ///   - boardHome: 派工紀錄讀寫用的家目錄；nil ＝ `home`。
    static func live(home: URL, ledgerStore: URL? = nil, boardHome: URL? = nil) -> MainFeeds {
        MainFeeds(
            usage: UsageLedgerMonitor<UsageBook>(home: home, store: ledgerStore,
                                                 build: usageBuild(home: home)),
            board: BoardMonitor(home: boardHome ?? home),
            homeFolderName: home.lastPathComponent)
    }

    /// 切日與小時照本機時區；西曆（系統設成民國曆時月份標題與比較不可以跟著變）。
    nonisolated static func calendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    /// 帳本 → 用量頁的原料。結果不含「現在幾點」：今天、近 30 天在畫面端算。
    nonisolated static func usageBuild(home: URL) -> UsageLedgerMonitor<UsageBook>.Build {
        let path = home.path
        return { ledger, grouping in
            UsageBook(ledger: ledger, calendar: calendar(), home: path, projectID: grouping.id(of:))
        }
    }

    func start() {
        usage.start()
        board.start()
    }

    func stop() {
        usage.stop()
        board.stop()
    }

    var isRunning: Bool { usage.isRunning || board.isRunning }

    func waitUntilIdle() async {
        await usage.waitUntilIdle()
        await board.waitUntilIdle()
    }

    func setUsageWatched(_ watched: Bool, by viewer: Viewer) {
        if watched { usageViewers.insert(viewer) } else { usageViewers.remove(viewer) }
        usage.setWatched(!usageViewers.isEmpty)
    }

    func setBoardWatched(_ watched: Bool, by viewer: Viewer) {
        if watched { boardViewers.insert(viewer) } else { boardViewers.remove(viewer) }
        board.setWatched(!boardViewers.isEmpty)
    }
}

extension UsagePageStatus {
    init(_ state: UsageLedgerState<UsageBook>) {
        switch state {
        case .preparing: self = .preparing
        case .ready: self = .ready
        case .stale(_, _, .projectsMissing), .unavailable(.projectsMissing): self = .logsMissing
        case .stale(_, _, let failure): self = .stale(reason: Self.words(failure))
        case .unavailable(let failure): self = .unavailable(reason: Self.words(failure))
        }
    }

    private static func words(_ failure: UsageLedgerFailure) -> String {
        switch failure {
        case .projectsMissing: "找不到紀錄資料夾"
        case .forbiddenLocation: "帳本位置不對"
        case .io: "讀寫失敗"
        }
    }
}

/// 一扇開著的主視窗手上的東西。關窗就整個丟掉。
@Observable @MainActor
final class MainPages {
    var tab: MainTab
    let usage = UsagePageModel()
    private(set) var boardPage: BoardPage?
    private(set) var boardState = TicketsPageState.loading
    /// 切走分頁時工單頁整個拆掉，選到哪一個記在這裡。只在重建那一頁時讀。
    @ObservationIgnored var ticketsSelection: String?
    /// 重建過幾次（給測試看）。
    @ObservationIgnored private(set) var boardBuilds = 0

    init(tab: MainTab) { self.tab = tab }

    /// nil ＝ 還沒有第一次快照。
    func showBoard(_ snapshot: BoardSnapshot?, now: Date, homeFolderName: String) {
        guard let snapshot else {
            boardPage = nil
            boardState = .loading
            return
        }
        boardBuilds += 1
        let page = BoardPage(history: snapshot.history, live: snapshot.live, now: now,
                             calendar: MainFeeds.calendar(), homeFolderName: homeFolderName)
        boardPage = page
        boardState = snapshot.live == nil ? .noBoard : page.rows.isEmpty ? .noTickets : .ready
    }
}
