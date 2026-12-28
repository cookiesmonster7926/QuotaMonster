import CryptoKit
import Foundation

/// 一個行程：pid＋啟動時間。`/clear` 換編號不換行程，`--resume` 反過來。
public struct ProcessIdentity: Equatable, Hashable, Sendable, Codable {
    public let pid: Int32
    /// 註冊表的 `startedAt`，毫秒整數 —— 存檔讀回來要逐位相等，不用 `Double`。
    public let startedAtMs: Int64

    public init(pid: Int32, startedAt: Date) {
        self.pid = pid
        startedAtMs = Int64(exactly: (startedAt.timeIntervalSince1970 * 1000).rounded()) ?? 0
    }
}

/// 本機的一個 session 拿來釘、拿來對應的那幾樣；也是 `pins.json` 裡的一筆。
public struct PinnedSession: Equatable, Sendable, Codable {
    public var sessionId: String
    /// nil ＝ 那個行程已經是別個釘選的，這一筆只認編號。
    public var process: ProcessIdentity?
    /// 設定目錄。nil ＝ 不知道。
    public var configDir: String?
    public var title: String
    /// 工作目錄的名字。
    public var project: String

    public init(sessionId: String, process: ProcessIdentity?, configDir: String?,
                title: String, project: String) {
        self.sessionId = sessionId
        self.process = process
        self.configDir = configDir
        self.title = title
        self.project = project
    }

    public init(_ session: LiveSession, title: String, configDir: String?) {
        self.init(sessionId: session.session.sessionId,
                  process: ProcessIdentity(pid: session.session.pid,
                                           startedAt: session.session.startedAt),
                  configDir: configDir, title: title, project: session.project)
    }
}

/// 一則「先放著」。
public struct SetAsideRecord: Equatable, Sendable, Codable {
    public let sessionId: String
    /// 哪一則回覆：標記種類＋內文雜湊＋訊息 id（有的話）；沒寫標記的是完成時間。⚠️ 內文不存。
    public let reply: String
    /// 按下之後看過它停下來（沒在跑）。之後再跑起來才算「又開始跑」。
    public var rested: Bool
}

public enum PinRefusal: Equatable, Sendable {
    case full, alreadyPinned, otherMachine

    public var message: String {
        switch self {
        case .full:          return "最多釘 \(PinBoard.limit) 個"
        case .alreadyPinned: return "已經釘選了"
        case .otherMachine:  return "別台電腦的不能釘"
        }
    }
}

/// 釘選與先放著。純資料與判斷；讀寫檔在 `PinStore`。
///
/// 一拍的用法：`reconcile`（回 true 才存檔）→ `apply` 填到分區用的列上 → `pinnedRows`。
public struct PinBoard: Equatable, Sendable, Codable {

    public static let limit = 5
    /// 關掉的 session 那幾筆不會自己失效（`--resume` 回來還要認得），所以要有上限。
    public static let setAsideLimit = 100

    /// 照釘的先後。
    public private(set) var pins: [PinnedSession] = []
    /// 照按的先後。
    public private(set) var setAside: [SetAsideRecord] = []

    public init() {}

    private enum CodingKeys: String, CodingKey { case pins, setAside }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let stored = try c.decodeIfPresent([PinnedSession].self, forKey: .pins) ?? []
        pins = Array(stored.prefix(Self.limit))
        setAside = try c.decodeIfPresent([SetAsideRecord].self, forKey: .setAside) ?? []
    }

    // ── 釘選 ───────────────────────────────────────────────────

    public func isPinned(_ sessionId: String) -> Bool {
        pins.contains { $0.sessionId == sessionId }
    }

    /// nil ＝ 釘上了。
    public mutating func pin(_ session: PinnedSession) -> PinRefusal? {
        // 行程相同也算釘過：`/clear` 之後還沒對應到的那一拍。
        if pins.contains(where: {
            $0.sessionId == session.sessionId || $0.process == session.process
        }) {
            return .alreadyPinned
        }
        guard pins.count < Self.limit else { return .full }
        pins.append(session)
        return nil
    }

    /// 別台電腦的列一律不能釘。
    public func pin(_ remote: RemoteSessionRow) -> PinRefusal { .otherMachine }

    public mutating func unpin(_ sessionId: String) {
        pins.removeAll { $0.sessionId == sessionId }
    }

    /// 取消，編號對不到就認行程：`/clear` 換了編號，這一份裡可能還是舊的。
    /// 那一筆的對話在別處開著（`live`）就是別的釘選，不動它。
    public mutating func unpin(_ sessionId: String, process: ProcessIdentity?, live: Set<String>) {
        // 行程不知道時不可以比對：nil 對 nil 會把別的釘選一起刪掉。
        guard !isPinned(sessionId), let process else { return unpin(sessionId) }
        pins.removeAll { $0.process == process && !live.contains($0.sessionId) }
    }

    // ── 先放著 ─────────────────────────────────────────────────

    /// - Returns: false ＝ 這一列不給先放著（`PanelSections.canSetAside`）。
    @discardableResult
    public mutating func setAside(_ row: PanelRowSummary) -> Bool {
        guard PanelSections.canSetAside(row), let reply = Self.reply(of: row) else { return false }
        setAside.removeAll { $0.sessionId == row.id }
        setAside.append(SetAsideRecord(sessionId: row.id, reply: reply, rested: !row.isWorking))
        setAside.removeFirst(max(0, setAside.count - Self.setAsideLimit))
        return true
    }

    private static func marker(_ headline: TurnHeadline) -> String {
        let kind = switch headline.kind {
        case .decide: "decide"
        case .look:   "look"
        case .noNeed: "noNeed"
        }
        // ⚠️ 不可以用 `Hasher`：它每個行程的種子不同，重開 app 就全部認不得。
        let digest = SHA256.hash(data: Data(headline.text.utf8))
        let sentence = "\(kind):" + digest.map { String(format: "%02x", $0) }.joined()
        return headline.messageId.map { "\(sentence):\($0)" } ?? sentence
    }

    /// 同一句：種類與內文相同，不管是哪一則。
    private static func isSameSentence(_ a: String, _ b: String) -> Bool {
        a.split(separator: ":").prefix(2) == b.split(separator: ":").prefix(2)
    }

    /// 同一則：任一邊沒有訊息 id 就只能比到句子。
    private static func isSameReply(_ a: String, _ b: String) -> Bool {
        let both = [a, b].allSatisfy { $0.split(separator: ":").count > 2 }
        return both ? a == b : isSameSentence(a, b)
    }

    /// 這一列現在停在哪一則回覆上。nil ＝ 不知道。
    private static func reply(of row: PanelRowSummary) -> String? {
        if let headline = row.headline, headline.turn != .movedOn { return marker(headline) }
        if case .finished(let finish) = row.status {
            return "finished:\(Int64(exactly: (finish.finishedAt.timeIntervalSince1970 * 1000).rounded()) ?? 0)"
        }
        return nil
    }

    /// 有正面證據說那一筆不算數了。
    private static func isStale(_ record: SetAsideRecord, _ row: PanelRowSummary) -> Bool {
        if row.needsHuman { return true }
        if row.isWorking && record.rested { return true }
        if let now = reply(of: row) { return !isSameReply(now, record.reply) }
        // 沒有回覆可比：在跑＝新的一輪；那一句之後又動了也是。其餘是不知道，留著。
        return row.isWorking
            || row.headline.map { isSameSentence(marker($0), record.reply) } == true
    }

    // ── 套用與對應 ─────────────────────────────────────────────

    /// 把釘選順序與「先放著」填到分區用的列上。
    public func apply(to rows: [PanelRowSummary]) -> [PanelRowSummary] {
        rows.map { row in
            var out = row
            out.pinOrder = pins.firstIndex { $0.sessionId == row.id }
            out.isSetAside = setAside.contains {
                $0.sessionId == row.id && !Self.isStale($0, row)
            }
            return out
        }
    }

    /// 一拍一次。
    ///
    /// - Parameters:
    ///   - sessions: 本機活著的 session。**nil ＝ 註冊表整個讀不到**（不知道），
    ///     跟「讀到了、裡面沒有」的空陣列不同。
    ///   - rows: 本機的列（`apply` 之前或之後都可以）。
    /// - Returns: 要不要重寫檔案。
    @discardableResult
    public mutating func reconcile(sessions: [PinnedSession]?, rows: [PanelRowSummary]) -> Bool {
        let before = self
        if let sessions { rematch(sessions) }
        setAside = setAside.compactMap { record in
            // 看不到那一列不是證據。
            guard let row = rows.first(where: { $0.id == record.sessionId }) else { return record }
            if Self.isStale(record, row) { return nil }
            var kept = record
            if !row.isWorking { kept.rested = true }
            return kept
        }
        return self != before
    }

    /// 先認編號；認不到的才認「pid 與啟動時間都相同」的，並把編號換成新的。
    private mutating func rematch(_ sessions: [PinnedSession]) {
        var found = pins.map { pin in sessions.first { $0.sessionId == pin.sessionId } }
        var claimed = Set(found.compactMap { $0?.sessionId })
        for index in pins.indices where found[index] == nil {
            guard let process = pins[index].process else { continue }
            found[index] = sessions.first {
                $0.process == process && !claimed.contains($0.sessionId)
            }
            if let session = found[index] { claimed.insert(session.sessionId) }
        }
        let taken = found.compactMap { $0?.process }
        for (index, session) in zip(pins.indices, found) {
            guard var next = session else {   // 認不到：位置與存下來的都留著
                // 行程上的 session 已經是別個釘選的：作廢，不然那個一取消就被這筆認走。
                if let process = pins[index].process, taken.contains(process) {
                    pins[index].process = nil
                }
                continue
            }
            if next.title.isEmpty { next.title = pins[index].title }
            if next.configDir == nil { next.configDir = pins[index].configDir }
            pins[index] = next
        }
    }
}
