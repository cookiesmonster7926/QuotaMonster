import Foundation

/// 兩次同步之間留著的東西：解析過的紀錄、上次清理的時間。丟掉只是下一次重讀一遍。
public struct BoardHistoryCache: Sendable {
    /// 這三樣都沒變＝內容沒變，不重讀。`save` 用原子寫入，每寫一次 inode 就換。
    struct Stamp: Equatable, Sendable {
        let size: Int64
        let seconds: Int
        let nanoseconds: Int
        let inode: UInt64
    }

    struct File: Sendable {
        let stamp: Stamp
        /// nil ＝ 讀得到但看不懂。
        let session: BoardSession?
    }

    var files: [String: File] = [:]
    var prunedAt: Date?

    public init() {}

    /// 手上留著幾個檔的解析結果。
    public var fileCount: Int { files.count }

    /// 解析結果全部丟掉；清理的時間留著，不然下一輪又整份讀一次。
    public mutating func dropFiles() { files = [:] }
}

/// app 自己保存的派工紀錄：看板的檔超過 24 小時沒更新會被清掉。
///
/// 一個 session 一個檔，格式跟看板的共用檔一樣（沒有 200 張上限）。
/// 只寫、只刪 `directory` 底下的東西；看板的目錄只讀。
public struct BoardHistory: Sendable {

    public static let relativeDirectory =
        "Library/Application Support/QuotaMonster/board-history"
    public static let retention: TimeInterval = 180 * 86_400
    /// 帶快取同步時，過期紀錄多久清一次。
    public static let pruneEvery: TimeInterval = 86_400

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
            // 裡面有工單描述：只有自己能讀。資料夾先收緊，檔案寫好的那一瞬間別人也進不來。
            // 只拿掉別人的權限，不替自己加：使用者設成唯讀的照樣寫不進去。
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            if let mode = try fm.attributesOfItem(atPath: directory.path)[.posixPermissions] as? Int,
               mode & 0o077 != 0 {
                try fm.setAttributes([.posixPermissions: mode & 0o700], ofItemAtPath: directory.path)
            }
            if setAside { try fm.moveItem(at: url, to: asideURL(for: url)) }
            try data.write(to: url, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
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
        var cache = BoardHistoryCache()
        return load(cache: &cache)
    }

    /// 同 `load()`，但大小、mtime、inode 都沒變的檔不重讀。
    public func load(cache: inout BoardHistoryCache) -> [BoardSession] {
        refresh(&cache)
        return cache.files.values.compactMap(\.session)
            .sorted { ($1.atMs, $0.sessionId) < ($0.atMs, $1.sessionId) }
    }

    /// 刪掉超過保留期的紀錄（依 `at`），回傳刪了幾個。讀不懂的不刪：不知道它多舊。
    ///
    /// 連最新的那一份都超過保留期＝這次一份都不刪：多半是時鐘往前跳了。
    @discardableResult
    public func prune(now: Date) -> Int {
        var cache = BoardHistoryCache()
        return prune(now: now, cache: &cache)
    }

    /// 一次只解析一個檔、只留下過期的檔名：沒人看工單頁時不可以為了清理把整份載進來。
    /// `live`：看板上現在的 session。時鐘跳掉時它們的時刻也跟著跳，不能拿來證明時鐘是對的。
    private func prune(now: Date, cache: inout BoardHistoryCache, live: Set<String> = []) -> Int {
        let cutoffMs = (now.timeIntervalSince1970 - Self.retention) * 1000
        var expired: [String] = []
        var anyRecent = false
        for name in fileNames() {
            autoreleasepool {
                guard let file = entry(name, known: cache.files[name]),
                      let session = file.session else { return }
                if session.atMs < cutoffMs {
                    expired.append(name)
                } else if !live.contains(session.sessionId) {
                    anyRecent = true
                }
            }
        }
        guard anyRecent else { return 0 }
        var removed = 0
        for name in expired
        where (try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))) != nil {
            cache.files[name] = nil
            removed += 1
        }
        return removed
    }

    private func fileNames() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    }

    /// 一個檔現在的樣子；`known` 的戳記沒變就不重讀。不是紀錄檔、讀不到是 nil。
    private func entry(_ name: String,
                       known: BoardHistoryCache.File?) -> BoardHistoryCache.File? {
        guard let id = BoardSession.sessionId(fromFileName: name) else { return nil }
        let url = directory.appendingPathComponent(name)
        var info = stat()
        // `lstat`：連結不算一般檔。先取戳記再讀：讀的途中被改寫，下一次看得出來。
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        let stamp = BoardHistoryCache.Stamp(
            size: Int64(info.st_size), seconds: info.st_mtimespec.tv_sec,
            nanoseconds: info.st_mtimespec.tv_nsec, inode: UInt64(info.st_ino))
        if let known, known.stamp == stamp { return known }
        guard let data = BoardShareReader.regularFile(url) else { return nil }
        return BoardHistoryCache.File(
            stamp: stamp,
            session: BoardSession.decode(data, fileSessionId: id, cap: nil)?.session)
    }

    /// 讓快取跟磁碟一致。讀不到的不記：下一次再試。
    private func refresh(_ cache: inout BoardHistoryCache) {
        var files: [String: BoardHistoryCache.File] = [:]
        for name in fileNames() {
            files[name] = autoreleasepool { entry(name, known: cache.files[name]) }
        }
        cache.files = files
    }

    /// 只讀這一個 session 的紀錄。
    private func record(_ sessionId: String) -> BoardSession? {
        entry("\(sessionId).json", known: nil)?.session
    }

    /// 整個流程：讀看板 → 併進自己的紀錄 → 清過期的。
    public func sync(now: Date) -> SyncResult {
        var cache = BoardHistoryCache()
        return sync(now: now, cache: &cache)
    }

    /// 同 `sync(now:)`，但帶著快取：過期紀錄一天最多清一次。
    public func sync(now: Date, cache: inout BoardHistoryCache) -> SyncResult {
        var result = SyncResult()
        result.sessions = BoardShareReader().read(directory: boardDirectory)?.map { live in
            switch save(live) {
            case .written(let merged), .unchanged(let merged):
                return merged
            case .failed:
                result.failedIds.append(live.sessionId)
                // 寫不進去不代表讀不到：面板只看這一份，之前記下的工單照樣併進來。
                return record(live.sessionId).map { Self.merge($0, live) } ?? live
            }
        }
        // 第一次一定清；時鐘往回撥過也清，不然要等到追上上次的時間。
        let since = cache.prunedAt.map(now.timeIntervalSince)
        if since.map({ $0 < 0 || $0 >= Self.pruneEvery }) ?? true {
            result.pruned = prune(now: now, cache: &cache,
                                  live: Set((result.sessions ?? []).map(\.sessionId)))
            cache.prunedAt = now
        }
        return result
    }
}
