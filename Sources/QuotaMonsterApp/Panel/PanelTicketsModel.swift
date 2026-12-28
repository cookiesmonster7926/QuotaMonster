import Observation
import QuotaMonsterCore

/// 面板列上的工單進度，以及「面板這一邊有沒有人在看看板」。
///
/// 只在面板開著時算：打開、看板同步完一輪。一樣的不寫回去，所以一拍不重畫。
@Observable @MainActor
final class PanelTicketsModel {
    /// sessionId → 進度。沒有工單的不在裡面。
    private(set) var progress: [String: RowTicketProgress] = [:]

    @ObservationIgnored private let store: DataStore
    @ObservationIgnored private let feeds: MainFeeds
    @ObservationIgnored private var isOpen = false

    init(store: DataStore, feeds: MainFeeds) {
        self.store = store
        self.feeds = feeds
        feeds.onBoardChange(by: .panel) { [weak self] in self?.refresh() }
    }

    /// 打開時先拿手上那一份算（量面板尺寸要用），同步完再跟上。
    func open() {
        isOpen = true
        refresh()
        feeds.setBoardWatched(true, by: .panel)
    }

    func close() {
        isOpen = false
        feeds.setBoardWatched(false, by: .panel)
    }

    private func refresh() {
        guard isOpen else { return }
        var new: [String: RowTicketProgress] = [:]
        if let snapshot = feeds.board.snapshot {
            new = PanelTickets.progress(
                history: snapshot.history, live: snapshot.live,
                sessionIds: Set(store.sessions.map(\.session.sessionId)),
                now: feeds.now(), calendar: MainFeeds.calendar())
        }
        if progress != new { progress = new }
    }
}
