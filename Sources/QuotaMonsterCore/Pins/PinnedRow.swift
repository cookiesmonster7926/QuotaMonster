import Foundation

/// 組一個釘選列要的、這一拍讀到的東西。
public struct PinLiveDetail: Sendable {
    public let row: PanelRowSummary
    /// 在等什麼（`LiveSession.waitingFor`）。
    public let waitingFor: WaitingFor?
    /// nil ＝ 不知道。
    public let tree: AgentTree?
    /// ctx 百分比。nil ＝ 不知道。
    public let contextPercent: Int?

    public init(row: PanelRowSummary, waitingFor: WaitingFor? = nil, tree: AgentTree? = nil,
                contextPercent: Int? = nil) {
        self.row = row
        self.waitingFor = waitingFor
        self.tree = tree
        self.contextPercent = contextPercent
    }
}

/// 釘選區的一列要畫的內容。
public struct PinnedRow: Equatable, Sendable, Identifiable {

    public enum Wait: Equatable, Sendable {
        /// 等你批准工具呼叫。
        case permission
        /// 在問你問題。
        case input
        /// 回覆第一行「需要你決定」後面的字。
        case decision(String)
    }

    public enum State: Equatable, Sendable {
        case running
        case waiting(Wait)
        /// `note`：「需要你看」後面的字；沒寫標記就是 nil。
        case done(note: String?)
        case idle
        /// 認不到那個 session 了。
        case closed
        /// 註冊表讀不到。
        case unknown
    }

    /// 手下的 agent。
    public struct Agents: Equatable, Sendable {
        /// 在跑的（含推定的，同 `AgentTree.runningAgentCount`）。
        public let running: Int
        /// 收尾了的（成功或失敗都算）。狀態不明的不算。
        public let done: Int

        public init(running: Int, done: Int) {
            self.running = running
            self.done = done
        }

        public init(_ tree: AgentTree) {
            self.init(running: tree.runningAgentCount,
                      done: tree.workflows.reduce(0) { $0 + $1.finishedCount }
                          + tree.agents.reduce(0) {
                              $0 + AgentTree.count($1) { $0 == .finished }
                          })
        }
    }

    /// session 編號（`/clear` 之後是新的那個）。
    public let id: String
    public let title: String
    public let project: String
    public let state: State
    public let agents: Agents?
    public let contextPercent: Int?
    public let tickets: RowTicketProgress?
}

extension PinBoard {

    /// 照釘的先後，一個釘選一列，關掉的也在。
    ///
    /// - Parameter live: 這一拍本機看得到的列。**nil ＝ 註冊表整個讀不到。**
    public func pinnedRows(live: [PinLiveDetail]?) -> [PinnedRow] {
        pins.map { pin in
            let detail = live?.first { $0.row.id == pin.sessionId }
            let row = detail.flatMap { apply(to: [$0.row]).first }
            let state: PinnedRow.State = if let row {
                Self.state(row, waitingFor: detail?.waitingFor)
            } else {
                live == nil ? .unknown : .closed
            }
            return PinnedRow(id: pin.sessionId, title: pin.title, project: pin.project,
                             state: state,
                             agents: detail?.tree.map(PinnedRow.Agents.init),
                             contextPercent: detail?.contextPercent,
                             tickets: row?.tickets)
        }
    }

    /// 哪一區問 `PanelSections`，這裡只換成釘選列的說法。
    private static func state(_ row: PanelRowSummary, waitingFor: WaitingFor?) -> PinnedRow.State {
        let text = TurnHeadline.shown(row.headline, status: row.status)?.text
        switch PanelSections.section(of: row) {
        case .needsYou:
            guard row.needsHuman else { return .waiting(.decision(text ?? "")) }
            return .waiting(waitingFor == .permissionPrompt ? .permission : .input)
        case .look:
            return .done(note: text)
        case .running:
            return .running
        case .idle:
            if case .finished = row.status, !row.isSetAside { return .done(note: nil) }
            return .idle
        }
    }
}
