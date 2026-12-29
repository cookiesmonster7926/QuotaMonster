import Foundation

/// 什麼時候問哪一個帳號，以及每個帳號目前知道什麼。「現在」由外面傳進來。
///
/// 每個帳號一份，不跨帳號合併。
public struct UsageReportTracker: Sendable {
    /// 成功之後多久再問。
    public static let interval: TimeInterval = 5 * 60
    /// 第一次失敗之後多久重試。
    public static let firstRetry: TimeInterval = 60
    /// 一直失敗時最久多久問一次。
    public static let maxInterval: TimeInterval = 30 * 60

    public struct State: Equatable, Sendable {
        /// 最後一次成功的報表。失敗不清掉它；nil ＝ 還沒成功過。
        public internal(set) var report: UsageReport?
        /// `report` 是什麼時候的。取**送出詢問**那一刻：寧可看起來舊一點。
        public internal(set) var readAt: Date?
        /// 最近一次詢問失敗的原因；成功就清掉。
        public internal(set) var failure: UsageReportFailure?
        var failures = 0
        var startedAt: Date?
        var finishedAt: Date?
        /// `report` 那一次詢問是什麼時候結束的。
        var reportFinishedAt: Date?

        /// 問完之後多久內的回寫還算這次詢問造成的。
        static let writeBackMargin: TimeInterval = 5

        /// `~/.claude.json` 的這個讀取時間，是不是我們自己問出來的（或比報表還舊）。
        /// 〔實測〕`/usage` 送出後不到一秒就回寫，那時還沒問完。
        func wroteCache(at fetched: Date) -> Bool {
            if let startedAt, startedAt > (finishedAt ?? .distantPast), fetched >= startedAt { return true }
            guard let reportFinishedAt else { return false }
            return fetched <= reportFinishedAt.addingTimeInterval(Self.writeBackMargin)
        }
    }

    private var states: [String: State] = [:]
    /// 同時最多一個。
    private var inFlight: String?

    public init() {}

    public func state(_ id: String) -> State? { states[id] }

    /// 這一刻該問哪一個；回 nil 就是不問。回了 id 之後要呼叫 `finished`。
    ///
    /// 不在清單裡的帳號，狀態丟掉。多個到期時先問到期最久的，沒問過的照清單順序。
    public mutating func next(accounts: [String], now: Date) -> String? {
        states = states.filter { accounts.contains($0.key) }
        for id in accounts where states[id] == nil { states[id] = State() }
        guard inFlight == nil else { return nil }
        var pick: (id: String, due: Date)?
        for id in accounts {
            guard let state = states[id] else { continue }
            let due = state.finishedAt?.addingTimeInterval(Self.delay(failures: state.failures))
                ?? .distantPast
            if due <= now, pick.map({ due < $0.due }) ?? true { pick = (id, due) }
        }
        guard let pick else { return nil }
        inFlight = pick.id
        states[pick.id]?.startedAt = now
        return pick.id
    }

    public mutating func finished(_ id: String, _ result: Result<UsageReport, UsageReportFailure>,
                                  now: Date) {
        guard inFlight == id else { return }
        inFlight = nil
        guard var state = states[id] else { return }
        state.finishedAt = now
        switch result {
        case .success(let report):
            state.report = report
            state.readAt = state.startedAt
            state.reportFinishedAt = now
            state.failure = nil
            state.failures = 0
        case .failure(let failure):
            state.failure = failure
            state.failures += 1
        }
        states[id] = state
    }

    /// 第一次失敗很快重試（剛開機、網路還沒好）；再失敗才照 5、10、20、30 分鐘拉長。
    static func delay(failures: Int) -> TimeInterval {
        if failures == 1 { return firstRetry }
        return min(interval * pow(2, Double(min(max(failures - 2, 0), 6))), maxInterval)
    }
}
