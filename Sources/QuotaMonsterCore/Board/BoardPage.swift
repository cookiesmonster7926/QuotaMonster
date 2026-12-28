import Foundation

// 工單頁要的資料。這裡只算數字、排序、分批、字串；畫面只排版。
// 「現在」與時區（`Calendar`）由外面傳入。不知道的寫「—」，不寫 0。

/// 左欄的一列。
public struct BoardSessionRow: Identifiable, Equatable, Sendable {
    /// session id。
    public var id: String
    public var project: String
    public var branch: String
    public var completed: Int
    public var total: Int
    /// 呼叫數超過那份檔自己上限的張數。
    public var overLimit: Int
    public var isRunning: Bool
    /// 工單上看得到的最後時刻（進行中＝現在）。不知道結束的只算開始，所以只會偏舊。
    public var lastActivity: Date?
    /// 最後活動的時刻或日期，用來分辨同名的 session。
    public var timeText: String
    public var countText: String { "\(completed) / \(total)" }
    public var overText: String? { overLimit > 0 ? "超標 \(overLimit)" : nil }
}

public enum BoardLineState: Equatable, Sendable {
    case completed, completedOverLimit, running
    /// 失敗或停止。
    case failed
    case unknown
}

/// 時間軸上的一張工單。
public struct BoardLine: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var state: BoardLineState
    /// 在這一批刻度上的位置，0–1。
    public var start: Double
    /// nil ＝ 不知道何時結束，只畫起點。
    public var end: Double?
    /// 「14:27 – 14:40」；還在跑、不知道何時結束寫「14:27 開始」。這一批不全在今天時帶日期。
    public var timeText: String
    public var model: String
    public var minutesText: String
    public var calls: Int?
    public var callsText: String
    public var isOverLimit: Bool
    /// 畫面用全 app 同一支 token 格式；nil 寫「—」。
    public var tokens: Int?
}

public struct BoardTick: Equatable, Sendable {
    /// 0–1。
    public var position: Double
    /// nil ＝ 右邊放不下字，只畫格線。
    public var label: String?
}

/// 一批派工，有自己的刻度。
public struct BoardBatch: Identifiable, Equatable, Sendable {
    /// 這一批開始的毫秒。
    public var id: Double
    /// 「00:13 – 01:10」。
    public var rangeText: String
    /// 整批都在今天是 nil；否則「12/3」或「12/3 – 12/4」。
    public var dayText: String?
    /// 一張都不知道長度是「—」；有的不知道是「至少 …」。
    public var lengthText: String
    public var ticks: [BoardTick]
    /// 開始早的在前。
    public var lines: [BoardLine]
}

/// 右邊：頂上四格與時間軸。
public struct BoardDetail: Equatable, Sendable {
    public var sessionId: String
    public var project: String
    public var branch: String?
    /// 「9 / 10 張完成」。整個 session。
    public var completedText: String
    /// 從頭到尾：**最新一批**的長度（批與批之間的空檔不算在任何一批裡）。
    public var spanText: String
    /// 最新一批各張工時的加總；有兩批以上時前面註明「最新一批」。
    public var spanNote: String
    /// 整個 session。
    public var overText: String
    public var overNote: String
    /// 整個 session 知道的加總；全部不知道是 nil。
    public var tokens: Int?
    /// 有工單的 token 不知道：`tokens` 只是下限。
    public var tokensIsPartial: Bool
    /// 最新的批排最前面。
    public var batches: [BoardBatch]
}

/// 面板上一個 session 的工單進度。
public struct BoardPanelLine: Equatable, Sendable {
    public var completed: Int
    public var total: Int
    /// nil ＝ 共用檔不新鮮，不知道。
    public var running: Int?
    public var text: String {
        let done = "完成 \(completed)／\(total)"
        guard let running, running > 0 else { return done }
        return "\(done)・\(running) 張在跑"
    }
}

/// 一次讀到的看板資料。
public struct BoardPage: Equatable, Sendable {

    /// 有工單的 session；還在跑的在最前，其餘照最後活動新到舊。
    public let rows: [BoardSessionRow]

    private let sessions: [String: BoardSession]
    /// 這次在看板上看到的 session 有多新。不在裡面＝看板上沒有了。
    private let freshness: [String: BoardFreshness]
    private let now: Date
    private let calendar: Calendar
    private let homeFolderName: String?

    /// - Parameters:
    ///   - history: `BoardHistory.load()`。它的 `at` 不拿來判斷新不新鮮。
    ///   - live: 同一次 `BoardHistory.sync(now:)` 的 `sessions`；讀不到看板是 nil。
    ///   - homeFolderName: 家目錄的資料夾名；專案名等於它時寫「家目錄」。
    public init(history: [BoardSession], live: [BoardSession]?, now: Date, calendar: Calendar,
                homeFolderName: String? = nil) {
        var sessions: [String: BoardSession] = [:]
        for s in history { sessions[s.sessionId] = s }
        var freshness: [String: BoardFreshness] = [:]
        var trusted: [String: Set<String>] = [:]
        for s in live ?? [] {
            let id = s.sessionId
            sessions[id] = sessions[id].map { BoardHistory.merge($0, s) } ?? s
            let f = BoardFreshness(atMs: s.atMs, now: now)
            freshness[id] = f
            if f == .fresh {
                trusted[id] = Set(s.tickets.filter { $0.status == .running }.map(\.id))
            }
        }
        // 「還在跑」只信新鮮的看板檔；其餘改成不知道，之後的計算都不必再問一次
        for (id, session) in sessions {
            var s = session
            for i in s.tickets.indices
            where s.tickets[i].status == .running && trusted[id]?.contains(s.tickets[i].id) != true {
                s.tickets[i].status = .unknown
                s.tickets[i].endMs = nil
            }
            sessions[id] = s
        }

        self.sessions = sessions
        self.freshness = freshness
        self.now = now
        self.calendar = calendar
        self.homeFolderName = homeFolderName

        let stamp = BoardStamp(calendar: calendar, now: now)
        rows = sessions.values.filter { !$0.tickets.isEmpty }.map { s in
            let summary = BoardSummary(s, now: now)
            let last = BoardTimeline.lastMoment(s.tickets, nowMs: stamp.nowMs)
            return BoardSessionRow(
                id: s.sessionId,
                project: Self.projectName(s.project, home: homeFolderName),
                branch: s.branch ?? "沒有分支",
                completed: summary.completed,
                total: summary.total,
                overLimit: summary.overLimit,
                isRunning: s.tickets.contains { $0.status == .running },
                lastActivity: last.map { Date(timeIntervalSince1970: $0 / 1000) },
                timeText: last.map(stamp.moment) ?? "—")
        }.sorted { a, b in
            if a.isRunning != b.isRunning { return a.isRunning }
            let x = a.lastActivity ?? .distantPast, y = b.lastActivity ?? .distantPast
            if x != y { return x > y }
            return a.id < b.id
        }
    }

    public func detail(sessionId: String, plot: BoardPlot) -> BoardDetail? {
        guard let s = sessions[sessionId], !s.tickets.isEmpty else { return nil }
        let stamp = BoardStamp(calendar: calendar, now: now)
        let summary = BoardSummary(s, now: now)
        let batches = BoardTimeline.batches(s.tickets, nowMs: stamp.nowMs)

        var spanText = "—"
        var work = "各張工時加起來 —"
        if let latest = batches.first {
            spanText = stamp.length(latest)
            let known = latest.spans.compactMap { span in span.end.map { $0 - span.start } }
            let sum = known.reduce(0, +)
            let total = BoardStamp.duration(sum, unit: "分鐘")
            if !known.isEmpty, known.count == latest.spans.count {
                work = "各張工時加起來" + (sum < BoardTimeline.minuteMs ? "" : " ") + total
            } else if !known.isEmpty, sum >= BoardTimeline.minuteMs {
                // 不到一分鐘的下限等於什麼都沒說，留「—」
                work = "各張工時加起來至少 \(total)"
            }
        }

        let known = s.tickets.compactMap(\.tokens)
        return BoardDetail(
            sessionId: sessionId,
            project: Self.projectName(s.project, home: homeFolderName),
            branch: s.branch,
            completedText: "\(summary.completed) / \(summary.total) 張完成",
            spanText: spanText,
            spanNote: batches.count > 1 ? "最新一批・\(work)" : work,
            overText: "\(summary.overLimit) 張",
            // 上限來自檔案，可能大到轉不成 Int
            overNote: s.callLimit < 1e12 ? "上限 \(Int(s.callLimit)) 次" : "上限 —",
            tokens: known.isEmpty ? nil : known.reduce(0, +),
            tokensIsPartial: !known.isEmpty && known.count < s.tickets.count,
            batches: batches.map { stamp.batch($0, callLimit: s.callLimit, plot: plot) })
    }

    /// 沒有工單、看板上沒有這個 session、或超過 24 小時沒更新是 nil。
    public func panelLine(sessionId: String) -> BoardPanelLine? {
        guard let f = freshness[sessionId], f != .expired,
              let s = sessions[sessionId], !s.tickets.isEmpty else { return nil }
        let summary = BoardSummary(s, now: now)
        return BoardPanelLine(
            completed: summary.completed, total: summary.total,
            running: f == .fresh ? s.tickets.filter { $0.status == .running }.count : nil)
    }

    private static func projectName(_ project: String?, home: String?) -> String {
        guard let project else { return "不知道哪個專案" }
        return project == home ? "家目錄" : project
    }
}
