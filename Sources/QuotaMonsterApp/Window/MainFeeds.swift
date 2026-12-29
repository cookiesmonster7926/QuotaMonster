import Foundation
import Observation
import os
import QuotaMonsterCore

/// 專案怎麼分。主執行緒寫、整理帳本的背景工作讀。
final class ProjectGroupingSetting: Sendable {
    private let held = OSAllocatedUnfairLock(initialState: ProjectGroupingMode.standard)

    var mode: ProjectGroupingMode { held.withLock { $0 } }

    /// 回傳有沒有真的換了。
    func set(_ new: ProjectGroupingMode) -> Bool {
        held.withLock { mode in
            defer { mode = new }
            return mode != new
        }
    }
}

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
    /// 跟 `usage` 的 `build` 讀的是同一個。
    private let grouping: ProjectGroupingSetting
    private var usageViewers: Set<Viewer> = []
    private var boardViewers: Set<Viewer> = []
    /// `usage.onChange` 只有一格，要聽的人都登記在這裡；同一個人再登記蓋掉前一次。
    private var usageListeners: [Viewer: @MainActor () -> Void] = [:]
    /// `board.onChange` 同上。
    private var boardListeners: [Viewer: @MainActor () -> Void] = [:]
    /// 視窗不看工單了（切走分頁、被蓋住、關窗）。
    var onBoardPageUnwanted: (@MainActor () -> Void)?

    init(usage: UsageLedgerMonitor<UsageBook>, board: BoardMonitor, homeFolderName: String,
         grouping: ProjectGroupingSetting, now: @escaping () -> Date = { Date() }) {
        self.usage = usage
        self.board = board
        self.homeFolderName = homeFolderName
        self.grouping = grouping
        self.now = now
        usage.onChange = { [weak self] _ in
            guard let self else { return }
            for listener in self.usageListeners.values { listener() }
        }
        board.onChange = { [weak self] _ in
            guard let self else { return }
            for listener in self.boardListeners.values { listener() }
        }
    }

    /// 看板同步完一輪時叫。
    func onBoardChange(by viewer: Viewer, _ action: @escaping @MainActor () -> Void) {
        boardListeners[viewer] = action
    }

    /// 用量的狀態換了的時候叫。
    func onUsageChange(by viewer: Viewer, _ action: @escaping @MainActor () -> Void) {
        usageListeners[viewer] = action
    }

    /// 專案換一種分法。只用存好的帳本重做 `UsageBook`，不重掃紀錄檔。
    func setProjectGrouping(_ mode: ProjectGroupingMode) {
        if grouping.set(mode) { usage.rebuild() }
    }

    /// 正式的接法。
    ///
    /// - Parameters:
    ///   - ledgerStore: 帳本的資料夾；nil ＝ 正式的位置。
    ///   - boardHome: 派工紀錄讀寫用的家目錄；nil ＝ `home`。
    static func live(home: URL, ledgerStore: URL? = nil, boardHome: URL? = nil,
                     zone: @escaping @Sendable () -> TimeZone = { .current },
                     now: @escaping @Sendable () -> Date = { Date() }) -> MainFeeds {
        let grouping = ProjectGroupingSetting()
        return MainFeeds(
            usage: UsageLedgerMonitor<UsageBook>(
                home: home, store: ledgerStore, now: now,
                // 指紋與切日用同一個時區：換了時區，紀錄檔沒動也要重做。
                fingerprint: { LogFingerprint.of($0, zone: zone().identifier) },
                build: usageBuild(home: home, grouping: grouping, zone: zone)),
            board: BoardMonitor(home: boardHome ?? home),
            homeFolderName: home.lastPathComponent,
            grouping: grouping)
    }

    /// 切日與小時照本機時區；西曆（系統設成民國曆時月份標題與比較不可以跟著變）。
    nonisolated static func calendar(zone: TimeZone = .current) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    /// 帳本 → 用量頁的原料。結果不含「現在幾點」：今天、近 30 天在畫面端算。
    nonisolated static func usageBuild(home: URL, grouping: ProjectGroupingSetting,
                                       zone: @escaping @Sendable () -> TimeZone = { .current })
        -> UsageLedgerMonitor<UsageBook>.Build {
        let path = home.path
        return { (ledger: TokenLedger, resolved: ProjectGrouping) -> UsageBook in
            // 依資料夾：工作目錄自己就是專案（暫存目錄也一個一個列，不併）。
            // 依 repo 的記憶照樣每輪在做，換回來不會忘掉刪掉的工作樹。
            let folders = grouping.mode == .folder
            return UsageBook(ledger: ledger, calendar: calendar(zone: zone()), home: path) {
                folders ? $0 : resolved.id(of: $0)
            }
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
        // 只有視窗的工單頁要整份紀錄；面板列看現況那幾份就夠。
        let page = boardViewers.contains(.window)
        board.setWatched(!boardViewers.isEmpty, history: page)
        if !page { onBoardPageUnwanted?() }
    }
}

extension UsagePageStatus {
    init(_ state: UsageLedgerState<UsageBook>) {
        switch state {
        case .preparing: self = .preparing
        case .ready: self = .ready
        case .stale(_, _, .projectsMissing), .unavailable(.projectsMissing): self = .logsMissing
        case .stale(_, _, .incomplete(let files, let folders, let setAside)):
            self = .incomplete(note: Self.gaps(files: files, folders: folders, setAside: setAside))
        case .stale(_, _, .afterSetAside(let failure)):
            // 重點放前面：面板那一行放不下會截尾。
            let what = switch failure {
            case .forbiddenLocation, .io: "更新失敗（\(Self.words(failure))）"
            default: Self.words(failure)
            }
            self = .incomplete(note: what + "，看到的是舊資料；" + Self.setAsideWords)
        // 那一輪可能只是還沒回來，不說「更新失敗」。
        case .stale(_, _, .overdue):
            self = .incomplete(note: Self.words(.overdue) + "，看到的是舊資料")
        case .stale(_, _, let failure): self = .stale(reason: Self.words(failure))
        case .unavailable(let failure): self = .unavailable(reason: Self.words(failure))
        }
    }

    private static let setAsideWords = "以前的帳本有一部分讀不懂，已另存"

    private static func gaps(files: Int, folders: Int, setAside: Bool) -> String {
        let missing: String? = switch (files > 0, folders > 0) {
        case (true, true): "有 \(files) 個紀錄檔、\(folders) 個資料夾讀不到，數字偏少"
        case (true, false): "有 \(files) 個紀錄檔讀不到，數字偏少"
        case (false, true): "有 \(folders) 個紀錄資料夾讀不到，數字偏少"
        case (false, false): nil
        }
        return [missing, setAside ? setAsideWords : nil].compactMap { $0 }.joined(separator: "；")
    }

    private static func words(_ failure: UsageLedgerFailure) -> String {
        switch failure {
        case .projectsMissing: "找不到紀錄資料夾"
        case .forbiddenLocation: "帳本位置不對"
        case .io: "讀寫失敗"
        case .overdue: "超過 30 分鐘沒更新"
        case .afterSetAside(let failure): words(failure) + "；" + setAsideWords
        // 走不到：沒算全的一定手上有結果，上面已經接走。
        case .incomplete(let files, let folders, let setAside):
            gaps(files: files, folders: folders, setAside: setAside)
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
    /// 這一輪有紀錄寫不進去。
    private(set) var boardSaveFailed = false
    /// 重建過幾次（給測試看）。
    @ObservationIgnored private(set) var boardBuilds = 0

    init(tab: MainTab) { self.tab = tab }

    /// 切走了就放掉畫過的那一頁（它抱著整份紀錄）。
    /// 只是被蓋住或最小化就留著：回來時捲動位置還在，也不閃「讀取中」。
    func releaseBoard() {
        guard tab != .tickets, boardPage != nil || boardState != .loading else { return }
        boardPage = nil
        boardState = .loading
    }

    /// 快照 nil、或它沒帶整份紀錄 ＝ 還在讀：拿看板上那幾份去畫會先閃「還沒有工單」。
    /// 手上有畫過的就先留著，沒有就是一開始的「讀取中」。
    func showBoard(_ snapshot: BoardSnapshot?, now: Date, homeFolderName: String) {
        let failed = snapshot?.failedIds.isEmpty == false
        if boardSaveFailed != failed { boardSaveFailed = failed }
        guard let snapshot, let history = snapshot.history else { return }
        boardBuilds += 1
        let page = BoardPage(history: history, live: snapshot.live, now: now,
                             calendar: MainFeeds.calendar(), homeFolderName: homeFolderName)
        boardPage = page
        boardState = snapshot.live == nil ? .noBoard : page.rows.isEmpty ? .noTickets : .ready
    }
}
