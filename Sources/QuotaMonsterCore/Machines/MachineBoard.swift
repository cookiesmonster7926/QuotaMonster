import Foundation

/// 遠端的一台是經哪一條路讀的。
public enum MachineSource: Equatable, Sendable { case rex, herdr }

/// 一台電腦目前讀到什麼地步。
public enum MachineState: Equatable, Sendable {
    /// 這台 Mac：讀本機的檔案。
    case local
    /// 沒勾。
    case off
    /// 連不了（原因給人看）。
    case unsupported(String)
    /// 勾了、還沒讀完第一次。
    case loading
    case ok(lastReadAt: Date)
    /// 讀到過、現在讀不到。
    case unreachable(lastSeenAt: Date)
    /// 試過、一次都沒讀到。
    case neverRead
    /// 勾了，但電腦清單讀成功過、裡面沒有這台。
    case notListed
    /// 勾了，但電腦清單一次都沒讀成功（原因給人看）。
    case noList(String)
}

public struct MachineCounts: Equatable, Sendable {
    public var sessions: Int
    public var needsYou: Int
    public var running: Int
    public var idle: Int

    public init(sessions: Int = 0, needsYou: Int = 0, running: Int = 0, idle: Int = 0) {
        self.sessions = sessions
        self.needsYou = needsYou
        self.running = running
        self.idle = idle
    }

    public init(_ s: SessionSummary) {
        self.init(sessions: s.total, needsYou: s.blocked, running: s.working, idle: s.idle)
    }

    public init(_ rows: [RemoteSessionRow]) {
        self.init(sessions: rows.count,
                  needsYou: rows.count { $0.status == .blocked },
                  running: rows.count { $0.status == .working },
                  idle: rows.count { $0.status != .blocked && $0.status != .working })
    }

    public static func + (a: MachineCounts, b: MachineCounts) -> MachineCounts {
        MachineCounts(sessions: a.sessions + b.sessions, needsYou: a.needsYou + b.needsYou,
                      running: a.running + b.running, idle: a.idle + b.idle)
    }
}

/// 勾選清單上的一列（看得出是同一台電腦的幾個來源已經併在一起）。
public struct MachineChoice: Identifiable, Equatable, Sendable {
    public let id: String
    /// 這一筆代表的每一個偏好 key。勾或取消要套到全部。
    public let keys: [String]
    /// 每個 key 在它自己那個來源叫什麼 —— 勾的時候記下來（`Preferences.machineNames`）。
    public let keyNames: [String: String]
    /// nil 只會發生在這台 Mac、而且 Rex 沒回報名字。同名的幾列後面帶 id 末 4 碼。
    public let name: String?
    public let isThisMac: Bool
    public let isShown: Bool
    /// 目前經哪一條路讀。nil ＝ 這台 Mac、沒勾、或還沒有任何一條路。
    public let source: MachineSource?
    public let state: MachineState
    /// nil ＝ 不知道（沒勾、連不上、還沒讀到），不是 0。
    public let counts: MachineCounts?
}

/// 別台電腦上要列出來的一個 session。
public struct RemoteSessionRow: Identifiable, Equatable, Sendable {
    public let id: String
    public let machineKey: String
    public let machineName: String
    public let source: MachineSource
    /// nil ＝ 沒有。
    public let title: String?
    /// cwd 的最後一段。Rex 給不出來，一律 nil。
    public let project: String?
    public let status: RemoteStatus
    public let lastReadAt: Date

    /// 顯示用的標題。nil ＝ 沒有標題（剝完是空的也算）。
    public var displayTitle: String? { Self.displayTitle(title) }

    /// 終端機標題開頭的轉圈圈與狀態點。
    private static let spinners = Set("✳✴✶✷✸✹✺✻✼✽✢✣✤✥∗*·•●○◐◓◑◒".unicodeScalars)

    public static func displayTitle(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let rest = raw.unicodeScalars.drop { s in
            spinners.contains(s) || (0x2800...0x28FF).contains(s.value)
                || s.value == 0xFE0E || s.value == 0xFE0F || s.properties.isWhitespace
        }
        let text = String(String.UnicodeScalarView(rest))
        return text.isEmpty ? nil : text
    }

    /// 分區用。遠端拿不到回覆標記與閒置時間。
    public var summary: PanelRowSummary {
        PanelRowSummary(id: id, status: status == .working ? .busy : .idle,
                        needsHuman: status == .blocked, headline: nil, idleSeconds: nil,
                        isWorking: status == .working)
    }
}

/// 勾了但讀不到的：面板出一行，它的 session 不列。
/// 電腦清單讀不到時，看不到的那幾台合成一行（原因是同一個）。
public struct MachineNotice: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let state: MachineState
    public let caption: String
}

/// 勾選清單、遠端的列、讀不到的那幾台、計數 —— 全部從同一次合併算出來。
public struct MachineBoard: Equatable, Sendable {
    public let choices: [MachineChoice]
    /// 勾了、但沒有任何清單講得出它在哪的那幾台。偏好清單接在 `choices` 後面畫。
    public let missing: [MachineChoice]
    public let sessions: [RemoteSessionRow]
    public let offline: [MachineNotice]

    /// 別台電腦的計數（這台的不在裡面）。
    public var remoteCounts: MachineCounts { MachineCounts(sessions) }
}
