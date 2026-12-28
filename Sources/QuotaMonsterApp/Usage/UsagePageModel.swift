import Foundation
import Observation
import QuotaMonsterCore

/// 用量頁要知道的「紀錄整理得怎樣了」。接線的人把監看器的狀態對到這裡。
enum UsagePageStatus: Equatable, Sendable {
    /// 第一次整理中，還沒有任何結果。
    case preparing
    case ready
    /// 最近一次沒更新成，手上的是舊結果。
    case stale(reason: String)
    /// 從沒成功過。
    case unavailable(reason: String)
    /// 找不到紀錄資料夾。
    case logsMissing
    /// 手上的結果有要註明的事（沒算全、帳本另存過）。`note` 是整句，原樣寫在畫面上。
    case incomplete(note: String)
}

/// 整頁畫什麼。
enum UsageScreen: Equatable {
    case preparing
    case page(UsagePage, notice: String?)
    /// 整理好了，但一筆紀錄都沒有。
    case noRecords
    case unavailable(reason: String)
    case logsMissing
}

/// 使用者在頁面上選的三件事。
struct UsageSelection: Equatable {
    var scope: UsageScope = .all
    /// nil ＝ 沒點過：單日卡跟著最近有用量的那一天。
    var selectedDay: Date?
    /// 熱圖往前翻了幾段。
    var heatPage = 0

    /// 左欄換專案：回到最近那一段、最近有用量的那天。
    /// 停在舊的段落或舊的日子，換過去常常是一整片空的。點目前這個不動。
    mutating func pick(_ scope: UsageScope) {
        guard scope != self.scope else { return }
        self = UsageSelection(scope: scope)
    }

    /// 單日卡裡點專案：是在追「那一天花在哪」，所以日子與段落不動。
    mutating func jump(to scope: UsageScope) { self.scope = scope }

    /// 未來與還沒開始記的日子不能選。
    mutating func pick(_ cell: UsageHeatCell) {
        switch cell.state {
        case .unused, .used: selectedDay = cell.date
        case .future, .beforeRecords, .unseen: return
        }
    }

    mutating func turnOlder(from heatmap: UsageHeatmap) {
        if heatmap.canGoOlder { heatPage = heatmap.page + 1 }
    }

    mutating func turnNewer(from heatmap: UsageHeatmap) {
        if heatmap.canGoNewer { heatPage = heatmap.page - 1 }
    }
}

/// 左欄要畫哪幾列。近 30 天是 0 的收在「其他 N 個」底下。
struct UsageSidebarRows: Equatable {
    /// 近 30 天有用量的。
    let active: [UsageProjectRow]
    /// 近 30 天是 0、現在要畫出來的：展開時全部，收起時只有選到的那個。
    let quiet: [UsageProjectRow]
    /// 近 30 天是 0 的總數。
    let idle: Int
    /// 收起來沒畫的有幾個。
    var hidden: Int { idle - quiet.count }
    var shown: [UsageProjectRow] { active + quiet }

    init(_ rows: [UsageProjectRow], selected: UsageScope, expanded: Bool) {
        // nil（這 30 天都沒看過）不算「沒有用量」。
        active = rows.filter { $0.month != 0 }
        let rest = rows.filter { $0.month == 0 }
        idle = rest.count
        quiet = expanded ? rest : rest.filter { $0.scope == selected }
    }
}

/// 用量頁的狀態。**頁面只在這裡算**：`show` 換了輸入，或三個選擇真的變了，才重算一次。
@Observable @MainActor
final class UsagePageModel {
    private(set) var screen = UsageScreen.preparing
    private(set) var selection = UsageSelection()
    /// 「其他 N 個」展開了沒。
    private(set) var showsIdle = false
    /// 算過幾次頁面（給測試看）。
    @ObservationIgnored private(set) var builds = 0
    /// 畫面上的日期用的曆法，跟算頁面的是同一個。
    private(set) var calendar = Calendar(identifier: .gregorian)
    /// 畫面上的數量用哪一套單位，跟算頁面的是同一個。
    private(set) var unit = TokenUnit.standard

    @ObservationIgnored private var book: UsageBook?
    @ObservationIgnored private var status = UsagePageStatus.preparing
    @ObservationIgnored private var now = Date(timeIntervalSince1970: 0)
    @ObservationIgnored private var updatedAt: Date?

    /// 輸入換了（新的結果、新的狀態、換了單位、或只是時間走了）就叫一次。
    /// `updatedAt` 是手上這份結果的資料時刻（nil ＝ 不知道），決定哪幾天算「看過」。
    func show(book: UsageBook?, status: UsagePageStatus, now: Date, updatedAt: Date?, unit: TokenUnit) {
        self.book = book
        self.status = status
        self.now = now
        self.updatedAt = updatedAt
        self.unit = unit
        if let book { calendar = book.calendar }
        rebuild()
    }

    func pick(_ scope: UsageScope) { change { $0.pick(scope) } }
    func jump(to scope: UsageScope) { change { $0.jump(to: scope) } }
    func pick(_ cell: UsageHeatCell) { change { $0.pick(cell) } }

    func turnOlder() {
        guard case .page(let page, _) = screen else { return }
        change { $0.turnOlder(from: page.heatmap) }
    }

    func turnNewer() {
        guard case .page(let page, _) = screen else { return }
        change { $0.turnNewer(from: page.heatmap) }
    }

    func toggleIdle() { showsIdle.toggle() }

    private func change(_ edit: (inout UsageSelection) -> Void) {
        var next = selection
        edit(&next)
        guard next != selection else { return }
        selection = next
        rebuild()
    }

    private func rebuild() {
        guard let book else { return screen = Self.withoutRecords(status, otherwise: .preparing) }
        builds += 1
        let page = book.page(scope: selection.scope, selectedDay: selection.selectedDay,
                             heatPage: selection.heatPage, now: now, updatedAt: updatedAt, unit: unit)
        // 一筆都沒有：不畫一整頁的 0。
        guard page.total.amount != nil else {
            return screen = Self.withoutRecords(status, otherwise: .noRecords)
        }
        // 專案不見了、頁數超出範圍：跟著實際畫的走。
        selection.scope = page.scope
        selection.heatPage = page.heatmap.page
        screen = .page(page, notice: Self.notice(status))
    }

    private static func withoutRecords(_ status: UsagePageStatus, otherwise: UsageScreen) -> UsageScreen {
        switch status {
        case .preparing, .ready: otherwise
        case .stale(let reason), .unavailable(let reason): .unavailable(reason: reason)
        case .logsMissing: .logsMissing
        // 沒算全又一筆都沒有：不能說「還沒有紀錄」。
        case .incomplete(let note): .unavailable(reason: note)
        }
    }

    private static func notice(_ status: UsagePageStatus) -> String? {
        switch status {
        case .preparing, .ready: nil
        case .stale(let reason), .unavailable(let reason):
            "更新失敗：\(reason)。現在看到的是上一次整理的結果。"
        case .logsMissing: "找不到紀錄資料夾。現在看到的是以前整理的結果。"
        case .incomplete(let note): note + "。"
        }
    }
}
