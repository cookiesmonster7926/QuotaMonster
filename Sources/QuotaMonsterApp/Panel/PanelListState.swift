import Foundation
import Observation
import QuotaMonsterCore

/// 畫一列 session 需要的全部東西。真資料從 `DataStore` 組，`--demo-sections` 用合成的。
struct SessionListItem {
    let session: LiveSession
    let title: String
    let tree: AgentTree?
    let context: StatusLinePayload?
    let finish: SessionFinish?
    /// 回覆第一行的標記（`DataStore.headlines`）。畫不畫由 `TurnHeadline.shown` 決定。
    var headline: TurnHeadline? = nil
    /// 來源（`DataStore.origin(of:)`）。`.unknown` 不畫標。
    var origin: SessionOrigin = .unknown
    /// 帳號短標。只有兩個以上帳號、而且判得出這個 session 是哪一個時才有。
    var account: String? = nil
    /// 電腦名。只有清單上超過一台電腦時才有。
    var machine: String? = nil
    let idleSeconds: TimeInterval?
    /// 工單進度。nil ＝ 那一行不畫。真資料由 `SessionListModel` 從 `PanelTicketsModel` 填。
    var tickets: RowTicketProgress? = nil
    /// 設定目錄（`DataStore.sessionConfigDirs`），釘的時候一起記。nil ＝ 不知道。
    var configDir: String? = nil

    var id: String { session.session.sessionId }

    var summary: PanelRowSummary {
        var row = PanelRowSummary(session, finish: finish, headline: headline,
                                  idleSeconds: idleSeconds)
        row.tickets = tickets
        return row
    }

    /// 組釘選列要的那幾樣。
    var pinDetail: PinLiveDetail {
        PinLiveDetail(row: summary, waitingFor: session.waitingFor, tree: tree)
    }

    /// 可以看的精簡列在標題後面帶的字。
    var lookNote: String? {
        PanelCaption.lookNote(headline: headline,
                              status: SessionRowStatus(session: session, finish: finish))
    }

    var shape: PanelListLayout.RowShape {
        PanelListLayout.RowShape(
            hasNeedLine: PanelCaption.needLine(session: session, finish: finish,
                                               headline: headline,
                                               stalledAgents: tree?.runningAgentCount ?? 0) != nil,
            // 「ctx 那一行畫不畫」與 `SessionRow` 問同一件事（`ContextGauge` 建不建得出來）。
            // 門檻只影響顏色，不影響建不建得出來。
            hasContextLine: ContextGauge(context, thresholds: .standard) != nil,
            // ⚠️ 行數由 Core 的 `detailLineCount` 回答 —— 它就是 `SessionRow` 照著畫的
            // `detailLines` 的 `count`（只數還在跑的＋一行收合）。
            detailLines: tree?.detailLineCount ?? 0,
            hasTicketLine: tickets != nil)
    }
}

extension DataStore {
    var sessionListItems: [SessionListItem] {
        // ⚠️ `lastRefresh` 而不是 `Date()` —— 整個面板是同一拍的快照。
        sessions.map { s in
            let id = s.session.sessionId
            return SessionListItem(
                session: s,
                title: displayName(for: s.session),
                tree: trees[id],
                context: statusLine[id],
                finish: finishes[id],
                headline: headlines[id],
                origin: origin(of: id),
                idleSeconds: PanelCaption.idleSeconds(session: s, finish: finishes[id],
                                                      now: lastRefresh),
                configDir: sessionConfigDirs[id])
        }
    }
}

extension PinBoard {
    /// 列上按的那一下。回傳 nil ＝ 沒有被拒絕。
    mutating func perform(_ action: PinAction) -> PinRefusal? {
        switch action {
        case .pin(let session):  return pin(session)
        case .unpin(let id):     unpin(id)
        case .setAside(let row): setAside(row)
        }
        return nil
    }
}

/// 清單在「面板開著的這一段時間」裡的狀態。只在記憶體，關掉面板就忘掉。
///
/// `open()`／`close()` 由 `StatusItemController` 呼叫。沒有人呼叫 `open()` 時（診斷、測試）
/// 每次都照當下分區。
@MainActor
@Observable
final class PanelListState {

    /// 目前展開哪一區（執行中、可以看、閒置），同時最多一區。
    var expanded: PanelListLayout.Expansion = .nothing

    /// 按了某一區的展開／收合。
    func toggle(_ area: PanelListLayout.Expansion) {
        expanded = expanded.toggled(area)
    }

    /// 只給 `--render-panel --demo-sections`：用這一份**合成**的列，不讀 `DataStore`。
    var synthetic: [SessionListItem]?

    /// 列上工單進度的來源。nil ＝ 沒接上，列上的進度照原本的（合成資料自己帶）。
    var tickets: PanelTicketsModel?

    /// **只給合成資料**（`synthetic`、`--demo-sections`、測試）。
    /// 真資料的那一份在 `DataStore.pinBoard`，這裡不存。
    var pins = PinBoard()

    /// 只給 `--demo-sections`：這幾個釘選當作讀不到。真資料的是 `DataStore.unreadablePins`。
    var unreadablePins: Set<String> = []

    /// 上一次按圖釘被拒絕的原因。下一個動作、開關面板就清掉。
    var refusal: PinRefusal?

    /// 列上按了圖釘或「先放著」。
    func perform(_ action: PinAction, in store: DataStore? = nil) {
        if synthetic == nil, let store {
            refusal = store.perform(action)
        } else {
            refusal = pins.perform(action)
        }
    }

    private func board(_ store: DataStore?) -> PinBoard {
        if synthetic == nil, let store { return store.pinBoard }
        return pins
    }

    /// 釘選區的列。讀不到的那幾個照 Core「整份讀不到」的說法。
    fileprivate func pinnedRows(_ items: [SessionListItem], in store: DataStore) -> [PinnedRow] {
        let real = synthetic == nil
        // 這台沒勾：本機的 session 整份不在清單上，畫成「已關閉」是假的。整區不畫，存的照留。
        if real, !store.preferences.showsThisMac { return [] }
        let board = board(store)
        let unreadable = real ? store.unreadablePins : unreadablePins
        let live = !real || store.registryReadable ? items.map(\.pinDetail) : nil
        return zip(board.pinnedRows(live: live), board.pinnedRows(live: nil))
            .map { unreadable.contains($0.id) ? $1 : $0 }
    }

    /// 分區用的列：把釘選順序與「先放著」填上去。
    fileprivate func summaries(_ items: [SessionListItem],
                               in store: DataStore? = nil) -> [PanelRowSummary] {
        board(store).apply(to: items.map(\.summary))
    }

    /// 開關面板時加一，讓 view 重新分區（`freeze` 本身刻意不被觀察）。
    private var generation = 0

    /// ⚠️ 不被觀察：`sections(for:)` 在 view 的 body 裡呼叫，而它會記下第一次看到的列。
    @ObservationIgnored private var freeze: PanelSectionsFreeze?

    /// 額度大欄放哪個帳號。同樣在 body 裡寫入，所以不被觀察。
    @ObservationIgnored private var pinnedAccount: String?
    /// 大欄是使用者點過來的。
    @ObservationIgnored private(set) var pickedByUser = false

    /// 別台電腦現在有哪些列。`PanelView` 接上的；打開面板時要跟本機的列一起凍住。
    @ObservationIgnored var remoteRows: @MainActor () -> [PanelRowSummary] = { [] }

    /// 面板打開：凍住這一刻的分區。
    func open(with items: [SessionListItem], in store: DataStore? = nil) {
        var f = PanelSectionsFreeze()
        _ = f.sections(for: summaries(items, in: store) + remoteRows())
        freeze = f
        refusal = nil
        unpinAccount()
        generation += 1
    }

    /// 面板關掉：解凍，展開的區收合回去。
    func close() {
        freeze = nil
        refusal = nil
        expanded = .nothing
        unpinAccount()
        generation += 1
    }

    private func unpinAccount() {
        pinnedAccount = nil
        pickedByUser = false
    }

    /// 面板開著時，第一次問到的人選就定下來，之後最緊的換人也不換；
    /// 沒打開過（診斷）每次照當下。選定的帳號不見了才退回最緊的。
    func featuredAccount(in board: AccountBoard) -> AccountUsage {
        _ = generation
        let chosen = board.featured(pinned: pinnedAccount)
        if chosen.id != pinnedAccount { pickedByUser = false }
        if freeze != nil { pinnedAccount = chosen.id }
        return chosen
    }

    /// 使用者點了某個帳號的小行。
    func feature(_ id: String) {
        pinnedAccount = id
        pickedByUser = true
        generation += 1
    }

    func sections(for items: [SessionListItem]) -> PanelSections {
        sections(summaries: summaries(items))
    }

    func sections(summaries rows: [PanelRowSummary]) -> PanelSections {
        _ = generation
        return freeze?.sections(for: rows) ?? PanelSections(rows)
    }
}

/// 一次繪製用的清單內容。整個面板共用同一份。
struct SessionListModel {
    let items: [SessionListItem]
    /// 哪一列在哪一區、排第幾。面板開著時凍結。
    var sections: PanelSections
    /// 勾選的別台電腦上的列。
    let remote: [RemoteListItem]
    /// 清單上一共幾列。真資料時等於 `DataStore.sessionCounts.sessions`。
    var rowCount: Int { items.count + remote.count }
    /// 現在照實分的結果，**不凍結** —— 只拿來數：表頭、總計行、簡易版面的數字
    /// 有人開始等你就立刻變。
    /// ⚠️ 這個數字**不等於**選單列圖示的警示：圖示只算註冊表的等待，這裡還算回覆第一行
    /// 要你決定／要你看的、以及剛完成的。
    let current: PanelSections
    /// 使用者展開的是哪一區。
    let expanded: PanelListLayout.Expansion
    /// 釘選區的列（認不到 session 的也在），照釘的先後。
    let pins: [PinEntry]
    let refusal: PinRefusal?

    @MainActor
    init(store: DataStore, state: PanelListState) {
        let board = store.machineBoard
        var (local, others) = store.taggingMachines(
            store.taggingAccounts(state.synthetic ?? store.sessionListItems),
            board.sessions, board: board)
        // 釘選列與一般列都讀這一格，只在這裡填。別台電腦的列沒有。
        if let tickets = state.tickets {
            for i in local.indices { local[i].tickets = tickets.progress[local[i].id] }
        }
        (items, remote) = (local, others)
        let summaries = state.summaries(items, in: store) + remote.map(\.row.summary)
        sections = state.sections(summaries: summaries)
        current = PanelSections(summaries)
        expanded = state.expanded
        let byId = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        pins = state.pinnedRows(items, in: store).map { PinEntry(row: $0, item: byId[$0.id]) }
        refusal = state.refusal
    }

    /// 現在要你、但凍結的區裡沒有的列，說明差在哪。寫不寫在 Core。
    var newlyAppeared: String? {
        PanelCaption.newlyAppeared(current: current, shown: sections)
    }

    var runningAgents: Int { items.reduce(0) { $0 + ($1.tree?.runningAgentCount ?? 0) } }
    /// `runningAgents` 裡由 transcript 活動推定的那幾個。
    var likelyRunningAgents: Int {
        items.reduce(0) { $0 + ($1.tree?.likelyRunningAgentCount ?? 0) }
    }

    /// 照分區的順序取出那幾列。
    func rows(in rows: [PanelRowSummary]) -> [PanelRow] {
        // `uniquingKeysWith`：sessionId 重複時 `uniqueKeysWithValues` 會 trap。
        let all = items.map(PanelRow.local) + remote.map(PanelRow.remote)
        let byId = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return rows.compactMap { byId[$0.id] }
    }

    /// 清單每一區的高度。
    var lists: PanelListLayout.Lists {
        // 釘選數含已關閉的：它們也佔一列（`sections.pinned` 只有這一拍看得到的）。
        PanelListLayout.lists(pinned: pins.count,
                              needsYou: rows(in: sections.needsYou).map(\.shape),
                              running: rows(in: sections.running).map(\.shape),
                              lookCount: sections.look.count,
                              idleCount: sections.idle.count,
                              expanded: expanded)
    }
}
