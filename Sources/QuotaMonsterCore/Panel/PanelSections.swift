import Foundation

/// 分區只需要知道的那幾件事。
public struct PanelRowSummary: Equatable, Sendable {
    public let id: String
    /// 列右側的狀態（完成標記壓過註冊表，見 `SessionRowStatus`）。
    public let status: SessionRowStatus
    /// 在等你（`LiveSession.needsHuman`）。`SessionRowStatus` 沒有這一格，它把 waiting 畫成 idle。
    public let needsHuman: Bool
    public let headline: TurnHeadline?
    /// 閒置了幾秒。nil ＝ 不知道，不是 0。
    public let idleSeconds: TimeInterval?

    public init(id: String, status: SessionRowStatus, needsHuman: Bool,
                headline: TurnHeadline?, idleSeconds: TimeInterval?) {
        self.id = id
        self.status = status
        self.needsHuman = needsHuman
        self.headline = headline
        self.idleSeconds = idleSeconds
    }

    public init(_ session: LiveSession, finish: SessionFinish?,
                headline: TurnHeadline?, idleSeconds: TimeInterval?) {
        self.init(id: session.session.sessionId,
                  status: SessionRowStatus(session: session, finish: finish),
                  needsHuman: session.needsHuman,
                  headline: headline,
                  idleSeconds: idleSeconds)
    }
}

/// 面板的三區：需要你／執行中／閒置。
///
/// 區內順序就是輸入順序，這裡不排序、也不看時鐘。
/// ⚠️ **面板開著時的凍結由呼叫端負責**：操作中不可以把列從手指下移走，而狀態或 headline
/// 一變，列就會跨區 —— 所以要凍住的是整個分區結果（哪一列在哪一區），不只是輸入順序。
public struct PanelSections: Equatable, Sendable {

    public struct IdleSummary: Equatable, Sendable {
        /// 閒置區的列數。
        public let total: Int
        /// 閒置超過 `staleAfter` 的列數。
        public let stale: Int
        /// 不知道閒置多久的列數 —— 不算進 `stale`。
        public let unknownAge: Int
    }

    /// 閒置超過 3 天。
    public static let staleAfter: TimeInterval = 3 * 24 * 60 * 60

    public let needsYou: [PanelRowSummary]
    public let running: [PanelRowSummary]
    public let idle: [PanelRowSummary]
    public let idleSummary: IdleSummary

    private enum Section { case needsYou, running, idle }

    private static func section(of row: PanelRowSummary) -> Section {
        if row.needsHuman { return .needsYou }
        // 在跑的那一輪還沒講完，手上的 headline 是上一輪的。
        if row.status == .busy { return .running }
        switch row.headline?.kind {
        case .decide?, .look?: return .needsYou
        default:               return .idle
        }
    }

    public init(_ rows: [PanelRowSummary]) {
        needsYou = rows.filter { Self.section(of: $0) == .needsYou }
        running = rows.filter { Self.section(of: $0) == .running }
        let rest = rows.filter { Self.section(of: $0) == .idle }
        idle = rest
        // 非有限值不是一個時間長度。
        let ages = rest.map { $0.idleSeconds.flatMap { $0.isFinite ? $0 : nil } }
        idleSummary = IdleSummary(total: rest.count,
                                  stale: ages.count { $0.map { $0 > Self.staleAfter } ?? false },
                                  unknownAge: ages.count { $0 == nil })
    }
}
