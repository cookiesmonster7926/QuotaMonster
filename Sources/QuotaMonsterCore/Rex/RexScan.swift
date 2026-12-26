import Foundation

/// 被擋住的 pane 在等什麼（OSC 7501 的 `kind`）。
/// Rex 的 schema 還有 `auth`（密碼類），面板沒有那一格，歸「不知道」。
public enum RexBlockKind: Equatable, Sendable {
    case permission, question, unknown
}

/// 程式用 OSC 7501 回報給 Rex 的狀態。
public enum RexState: Equatable, Sendable {
    case working, done, idle
    case blocked(RexBlockKind)
    case error
    /// 不認得的值、沒有這個欄位、或沒有 root 紀錄。
    /// ⚠️ **不是 idle** —— Rex 的 API 說明寫「不認得的值當 idle」〔文件說〕，這裡刻意不照做（規矩 1）。
    case unknown
}

/// `program_status` 的一筆紀錄。
public struct RexRecord: Equatable, Sendable {
    public let state: RexState
    /// nil ＝ root 紀錄；有值 ＝ child（背景 agent、指令…）。
    public let id: String?
    public let updatedAt: Date?
    /// 回報送到時那個終端機的前景行程〔文件說〕。nil ＝ 不知道。
    public let ownerPid: Int32?
    public let app: String?

    public init(state: RexState, id: String?, updatedAt: Date?, ownerPid: Int32?, app: String?) {
        self.state = state
        self.id = id
        self.updatedAt = updatedAt
        self.ownerPid = ownerPid
        self.app = app
    }
}

/// Rex 的一個終端機 block（畫面上的一個 pane）。
public struct RexBlock: Equatable, Sendable {
    public let sessionId: String
    /// nil ＝ 這個 block 不在任何分頁裡（detached），或沒回報。
    public let windowId: String?
    public let blockId: String
    /// block 跑在哪一台（哪個帳號）。
    public let hostId: String?
    public let records: [RexRecord]

    public init(sessionId: String, windowId: String?, blockId: String, hostId: String?, records: [RexRecord]) {
        self.sessionId = sessionId
        self.windowId = windowId
        self.blockId = blockId
        self.hostId = hostId
        self.records = records
    }

    public var root: RexRecord? { records.first { $0.id == nil } }

    /// 整個 pane 的一個狀態：任何一筆在等人 → 在等人（root 優先）；否則是 root 的；沒有 root → 不知道。
    ///
    /// ⚠️ 只看 root 會漏：root idle、某個 child 等你批准是可以同時成立的〔文件說〕。
    public var state: RexState {
        let blocked = records.filter { if case .blocked = $0.state { true } else { false } }
        if let first = blocked.first(where: { $0.id == nil }) ?? blocked.first { return first.state }
        return root?.state ?? .unknown
    }
}

/// 一次掃描（`RexCommand.scanScript` 的回傳值）。
///
/// ⚠️ 用 `JSONSerialization` ＋ `as?`，不用 Codable（這個 repo 讀所有外部資料都是這樣）。
public struct RexScan: Equatable, Sendable {
    /// 本機 server 的 host_id。nil ＝ 不知道，這時沒有任何 block 可以當成本機的。
    public let hostId: String?
    /// 掃到幾個 session。nil ＝ 沒回報。
    public let sessions: Int?
    public let blocks: [RexBlock]
    /// 腳本裡失敗而跳過的呼叫數（session 或 block 剛好關掉）。nil ＝ 沒回報。
    public let failedCalls: Int?
    /// 缺了 id、整筆丟掉的 block 數。
    public let skippedBlocks: Int

    public init(hostId: String?, sessions: Int?, blocks: [RexBlock], failedCalls: Int?, skippedBlocks: Int) {
        self.hostId = hostId
        self.sessions = sessions
        self.blocks = blocks
        self.failedCalls = failedCalls
        self.skippedBlocks = skippedBlocks
    }

    /// 這個 block 的 pid 能不能拿去對本機行程。任何一邊不知道 → 不能〔文件說：host_id 缺了就當成不共用〕。
    public func isLocal(_ block: RexBlock) -> Bool {
        guard let hostId, let theirs = block.hostId else { return false }
        return hostId == theirs
    }

    /// - Returns: nil ＝ 整份讀不懂。**不是「沒有 pane」。**
    public static func parse(_ data: Data) -> RexScan? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let entries = list(root["blocks"]) else { return nil }
        let blocks = entries.compactMap(block)
        return RexScan(hostId: root["host_id"] as? String,
                       sessions: (root["sessions"] as? NSNumber)?.intValue,
                       blocks: blocks,
                       failedCalls: (root["failed"] as? NSNumber)?.intValue,
                       skippedBlocks: entries.count - blocks.count)
    }

    /// ⚠️ 腳本是 Lua：**空的陣列轉成 JSON 是 `{}`**〔文件說 `rex.json.encode`〕。
    /// 非空的物件不是陣列 → nil。
    private static func list(_ value: Any?) -> [Any]? {
        if let array = value as? [Any] { return array }
        if let object = value as? [String: Any], object.isEmpty { return [] }
        return nil
    }

    private static func block(_ value: Any) -> RexBlock? {
        guard let d = value as? [String: Any],
              let sessionId = d["session_id"] as? String,
              let blockId = d["block_id"] as? String else { return nil }
        return RexBlock(sessionId: sessionId,
                        windowId: d["window_id"] as? String,
                        blockId: blockId,
                        hostId: d["host_id"] as? String,
                        records: (list(d["records"]) ?? []).compactMap(record))
    }

    private static func record(_ value: Any) -> RexRecord? {
        guard let d = value as? [String: Any] else { return nil }
        // 有 `id` 鍵（不管型別）就是 child —— 型別怪的 id 不可以讓它冒充 root。
        let id: String? = d["id"].flatMap { $0 is NSNull ? nil : ($0 as? String ?? "?") }
        let pid = ((d["owner"] as? [String: Any])?["pid"] as? NSNumber)
            .flatMap { Int32(exactly: $0.doubleValue) }
        return RexRecord(
            state: state(d["state"] as? String, kind: d["kind"] as? String),
            id: id,
            updatedAt: (d["updated_at"] as? String).flatMap { try? ResetTimestamp.parse(.iso8601($0)) },
            ownerPid: pid.flatMap { $0 > 0 ? $0 : nil },
            app: d["app"] as? String)
    }

    static func state(_ raw: String?, kind: String?) -> RexState {
        switch raw {
        case "working": return .working
        case "done":    return .done
        case "idle":    return .idle
        case "error":   return .error
        case "blocked":
            switch kind {
            case "permission": return .blocked(.permission)
            case "question":   return .blocked(.question)
            default:           return .blocked(.unknown)
            }
        default:        return .unknown
        }
    }
}
