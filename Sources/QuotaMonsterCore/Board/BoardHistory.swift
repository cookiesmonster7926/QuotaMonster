import Foundation

/// app 自己保存的派工紀錄：看板的檔超過 24 小時沒更新會被清掉。
///
/// 一個 session 一個檔，格式跟看板的共用檔一樣（沒有 200 張上限）。
/// 只寫、只刪 `directory` 底下的東西；看板的目錄只讀。
public struct BoardHistory: Sendable {

    public static let relativeDirectory =
        "Library/Application Support/QuotaMonster/board-history"
    public static let retention: TimeInterval = 180 * 86_400

    public let directory: URL
    private let boardDirectory: URL

    public init(home: URL) {
        directory = home.appendingPathComponent(Self.relativeDirectory, isDirectory: true)
        boardDirectory = home.appendingPathComponent(BoardShareReader.relativeDirectory,
                                                     isDirectory: true)
    }

    public enum SaveOutcome: Equatable, Sendable {
        /// 帶著合併後的結果。
        case written(BoardSession)
        /// 內容沒變（`at` 不算內容，看板每 30 秒的心跳只改它），磁碟沒有動。
        case unchanged(BoardSession)
        case failed
    }

    public struct SyncResult: Equatable, Sendable {
        /// 這次在看板上看到的 session（併過舊紀錄）；看板目錄讀不到是 nil。
        public var sessions: [BoardSession]?
        public var failedIds: [String] = []
        public var pruned = 0
    }

    // ── 合併 ───────────────────────────────────────────────────

    /// `at` 較大的那份為準（一樣大算新來的）；它沒有的工單與不知道的值從另一份補。
    static func merge(_ old: BoardSession, _ new: BoardSession) -> BoardSession {
        let (winner, loser) = new.atMs >= old.atMs ? (new, old) : (old, new)
        var out = winner
        out.project = winner.project ?? loser.project
        out.branch = winner.branch ?? loser.branch

        var byId: [String: BoardTicket] = [:]
        for t in loser.tickets { byId[t.id] = t }
        for t in winner.tickets { byId[t.id] = byId[t.id].map { fill(t, from: $0) } ?? t }
        out.tickets = byId.values.sorted { ($0.startMs, $0.id) < ($1.startMs, $1.id) }
        return out
    }

    private static func fill(_ ticket: BoardTicket, from other: BoardTicket) -> BoardTicket {
        var t = ticket
        t.model = t.model ?? other.model
        t.calls = t.calls ?? other.calls
        t.tokens = t.tokens ?? other.tokens
        if t.isUnnamed && !other.isUnnamed {
            t.description = other.description
            t.isUnnamed = false
        }
        // 又回到進行中＝之前記的結束時間不算數
        if t.status != .running, t.endMs == nil, let end = other.endMs, end >= t.startMs {
            t.endMs = end
        }
        return t
    }

    // ── 讀寫 ───────────────────────────────────────────────────

    public func save(_ session: BoardSession) -> SaveOutcome {
        let id = session.sessionId
        guard BoardSession.isSessionId(id) else { return .failed }
        let fm = FileManager.default
        let url = directory.appendingPathComponent("\(id).json")

        var previous: BoardSession?
        var setAside = false
        if fm.fileExists(atPath: url.path) {
            // 在但讀不到：不知道裡面有什麼，不可以蓋
            guard let data = BoardShareReader.regularFile(url) else { return .failed }
            let old = BoardSession.decode(data, fileSessionId: id, cap: nil)
            previous = old?.session
            setAside = old.map { $0.dropped > 0 } ?? true
        }
        // 第一次寫也走合併：順序與格式從一開始就固定
        let merged = Self.merge(previous ?? session, session)

        if !setAside, let previous {
            var same = merged
            same.atMs = previous.atMs
            if same == previous { return .unchanged(merged) }
        }
        guard let data = merged.encoded() else { return .failed }
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            if setAside { try fm.moveItem(at: url, to: asideURL(for: url)) }
            try data.write(to: url, options: .atomic)
        } catch {
            return .failed
        }
        return .written(merged)
    }

    /// 壞掉的舊紀錄改名留著。名字不是 `<id>.json`，所以讀與刪都不會碰它。
    private func asideURL(for url: URL) -> URL {
        var candidate = url.appendingPathExtension("broken")
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = url.appendingPathExtension("broken\(n)")
            n += 1
        }
        return candidate
    }

    /// 全部讀得懂的紀錄，最近更新的在前。`at` 是內容最後一次變動時寫下的。
    public func load() -> [BoardSession] {
        records().map(\.session).sorted { ($1.atMs, $0.sessionId) < ($0.atMs, $1.sessionId) }
    }

    /// 刪掉超過保留期的紀錄（依 `at`），回傳刪了幾個。讀不懂的不刪：不知道它多舊。
    @discardableResult
    public func prune(now: Date) -> Int {
        let cutoffMs = (now.timeIntervalSince1970 - Self.retention) * 1000
        var removed = 0
        for record in records() where record.session.atMs < cutoffMs {
            if (try? FileManager.default.removeItem(at: record.url)) != nil { removed += 1 }
        }
        return removed
    }

    private func records() -> [(url: URL, session: BoardSession)] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.compactMap { name in
            let url = directory.appendingPathComponent(name)
            guard let id = BoardSession.sessionId(fromFileName: name),
                  let data = BoardShareReader.regularFile(url),
                  let decoded = BoardSession.decode(data, fileSessionId: id, cap: nil)
            else { return nil }
            return (url, decoded.session)
        }
    }

    /// 整個流程：讀看板 → 併進自己的紀錄 → 清過期的。
    public func sync(now: Date) -> SyncResult {
        var result = SyncResult()
        result.sessions = BoardShareReader().read(directory: boardDirectory)?.map { live in
            switch save(live) {
            case .written(let merged), .unchanged(let merged):
                return merged
            case .failed:
                result.failedIds.append(live.sessionId)
                return live
            }
        }
        result.pruned = prune(now: now)
        return result
    }
}
