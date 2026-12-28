import Foundation

/// 一個 session 在磁碟上的三個位置。
public struct SessionPaths: Equatable, Sendable {
    /// `~/.claude/projects/<slug>/<sessionId>.jsonl` —— 協調者的 transcript。
    /// 一般 Agent subagent 要靠它把 `toolUseId` 配回母 tool_use。
    public let transcript: URL
    /// `~/.claude/projects/<slug>/<sessionId>/`
    public let sessionDirectory: URL
    /// `<sessionId>/subagents/`
    public let subagents: URL
    /// `<sessionId>/workflows/` —— 每次 workflow 執行的整體狀態檔放這裡。
    public let workflowRuns: URL

    public init(transcript: URL, sessionDirectory: URL) {
        self.transcript = transcript
        self.sessionDirectory = sessionDirectory
        // 明講是目錄：少了 `isDirectory`，`appendingPathComponent` 每次都去問一次檔案系統。
        self.subagents = sessionDirectory.appendingPathComponent("subagents", isDirectory: true)
        self.workflowRuns = sessionDirectory.appendingPathComponent("workflows", isDirectory: true)
    }
}

/// 從 sessionId 找出它的 subagent 目錄。
///
/// **為什麼需要判別：** 同一個 sessionId 可能出現在兩個 project slug 底下
/// （實測 11 個中有 1 個）。正確的那個是**同層有 `<sessionId>.jsonl` 兄弟檔**的那個。
///
/// 這一個每次都把 projects 底下翻一遍，給只問一次的呼叫端用；每拍都要問的用
/// `SessionLocator`。兩邊的判別與決勝是下面同一組 static。
public struct SessionDirectoryResolver: Sendable {
    public init() {}

    /// 只接受「UUID 長什麼樣」的字串：16 進位字元與連字號。
    /// 刻意不用 `UUID(uuidString:)` —— 真實資料裡出現過非標準但無害的 id，
    /// 嚴格解析會讓那些 session 整個消失，而我們要擋的只是路徑字元。
    static func isPlausibleSessionId(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64
            && id.allSatisfy { $0.isHexDigit || $0 == "-" }
    }

    public func resolve(sessionId: String, projectsRoot: URL) -> URL? {
        locate(sessionId: sessionId, projectsRoot: projectsRoot)?.sessionDirectory
    }

    /// 只找 `<slug>/<sessionId>.jsonl`。**判別依據是那個檔案存在，不是目錄存在。**
    ///
    /// ⚠️ **不可以用 `locate()` 代替。** 它硬性要求 `<sessionId>/` 目錄存在，
    /// 而〔實測 2026-09-19〕40 個 transcript 只有 **15 個**有那個兄弟目錄 ——
    /// 沒開過 subagent 的 session 就沒有。此刻活著的 session 剛好都有
    /// （都跑過 Task），所以這個洞在今天的真機上看不出來，但下一個新開的
    /// 終端機第一次跑到回合結束時會整個消失。
    ///
    /// ⚠️ **也不可以用 cwd 反推 slug** —— 〔實測〕slug 是有損轉換
    /// （`demo_repo` → `demo-repo`、中文檔名變成數個連字號），兩個不同的 cwd
    /// 可能撞成同一個 slug。
    ///
    /// **撞號決勝：先取有兄弟目錄的那個，都沒有就取 mtime 最新的。**
    /// `contentsOfDirectory` 的順序**不保證**，靠它就是靠運氣。
    /// ⚠️〔實測〕此刻 40 個 sessionId 沒有任何一個撞號，所以這個分支今天在真機上
    /// 測不出來，只有 fixture 測得到 —— 這正是「不存在 ≠ 那個狀態不成立」。
    public func transcript(sessionId: String, projectsRoot: URL) -> URL? {
        guard Self.isPlausibleSessionId(sessionId),
              let slugs = try? FileManager.default.contentsOfDirectory(atPath: projectsRoot.path)
        else { return nil }
        var probes = 0
        let found = slugs.compactMap {
            Self.candidate(sessionId: sessionId,
                           in: projectsRoot.appendingPathComponent($0, isDirectory: true),
                           mayHaveDirectory: true, probes: &probes)
        }
        return Self.best(found, probes: &probes)
    }

    public func locate(sessionId: String, projectsRoot: URL) -> SessionPaths? {
        // sessionId 是從磁碟上的 JSON 讀來的，不是我們產生的。
        // 直接拿去 appendingPathComponent 等於讓那個檔案決定我們讀哪裡 ——
        // 真實的 sessionId 是 UUID，所以擋掉不像 UUID 的東西不會誤傷任何人。
        guard Self.isPlausibleSessionId(sessionId),
              let slugs = try? FileManager.default.contentsOfDirectory(atPath: projectsRoot.path)
        else { return nil }
        var probes = 0
        for slug in slugs {
            if let paths = Self.paths(sessionId: sessionId,
                                      in: projectsRoot.appendingPathComponent(slug, isDirectory: true),
                                      probes: &probes) {
                return paths
            }
        }
        return nil
    }

    // ── 兩個查找器共用的判別 ────────────────────────────────

    typealias Candidate = (url: URL, hasDirectory: Bool)

    private static func directoryExists(_ url: URL, probes: inout Int) -> Bool {
        probes += 1
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    private static func exists(_ url: URL, probes: inout Int) -> Bool {
        probes += 1
        return FileManager.default.fileExists(atPath: url.path)
    }

    static func paths(sessionId: String, in slugDir: URL, probes: inout Int) -> SessionPaths? {
        let dir = slugDir.appendingPathComponent(sessionId, isDirectory: true)
        guard directoryExists(dir, probes: &probes) else { return nil }
        let transcript = slugDir.appendingPathComponent("\(sessionId).jsonl", isDirectory: false)
        // 這就是判別依據 —— 沒有兄弟 transcript 的那個是殘影，跳過。
        guard exists(transcript, probes: &probes) else { return nil }
        return SessionPaths(transcript: transcript, sessionDirectory: dir)
    }

    /// - Parameter mayHaveDirectory: false ＝ 呼叫端已經知道沒有兄弟目錄，不必再問。
    static func candidate(sessionId: String, in slugDir: URL, mayHaveDirectory: Bool,
                          probes: inout Int) -> Candidate? {
        let transcript = slugDir.appendingPathComponent("\(sessionId).jsonl", isDirectory: false)
        guard exists(transcript, probes: &probes) else { return nil }
        let hasDirectory = mayHaveDirectory && directoryExists(
            slugDir.appendingPathComponent(sessionId, isDirectory: true), probes: &probes)
        return (transcript, hasDirectory)
    }

    static func best(_ found: [Candidate], probes: inout Int) -> URL? {
        // 只有一個的時候沒有勝負要分，不必問 mtime。
        guard found.count > 1 else { return found.first?.url }
        return found.map { c -> (url: URL, hasDirectory: Bool, modified: Date) in
            probes += 1
            let modified = (try? FileManager.default.attributesOfItem(atPath: c.url.path))?[
                .modificationDate] as? Date
            return (c.url, c.hasDirectory, modified ?? .distantPast)
        }
        .sorted {
            $0.hasDirectory != $1.hasDirectory ? $0.hasDirectory : $0.modified > $1.modified
        }.first?.url
    }
}

/// 每拍都要問的呼叫端用的查找器：記住每個專案資料夾裡有哪些名字。
///
/// 每一拍根目錄列一次、每個專案資料夾看一次 mtime，**只有變過的資料夾才重列**
/// （建檔、刪檔、改名都會動到它的 mtime；往既有的檔案追加不會）。查一個 session
/// 是在記憶體裡比對名字，只有名字對得上的資料夾才去碰檔案系統 —— 找不到的
/// session 一次都不碰。判別與決勝跟 `SessionDirectoryResolver` 是同一組函式。
public struct SessionLocator: Sendable {
    private struct Slug: Sendable {
        let name: String
        let url: URL
        let stamp: FileStamp
        /// 名字的雜湊，不是名字本身：常駐的東西越小越好，而名字只用來縮小範圍，
        /// 算不算數仍由 `fileExists` 決定 —— 撞雜湊只多問一次。
        /// nil ＝ 列不出來，每次都得直接問。
        let names: Set<Int>?

        /// 先轉小寫：這台的檔案系統多半不分大小寫。
        static func key(_ name: String) -> Int { name.lowercased().hashValue }

        func mayContain(_ key: Int) -> Bool { names?.contains(key) ?? true }
    }

    /// 這輩子列過幾次目錄、看過幾次專案資料夾的 mtime、問過幾次某個路徑。
    /// 只給測試用：「第二拍沒有全翻」只能用次數斷言。
    public private(set) var listings = 0
    public private(set) var stamps = 0
    public private(set) var probes = 0

    private var root: URL?
    private var slugs: [Slug] = []
    private var current = false

    public init() {}

    /// 一拍開頭呼叫一次。之後的查詢共用同一份清單，直到下一次呼叫。
    public mutating func beginTick() { current = false }

    public mutating func locate(sessionId: String, projectsRoot: URL) -> SessionPaths? {
        guard SessionDirectoryResolver.isPlausibleSessionId(sessionId) else { return nil }
        refresh(projectsRoot)
        let directory = Slug.key(sessionId)
        let file = Slug.key("\(sessionId).jsonl")
        for slug in slugs where slug.mayContain(directory) && slug.mayContain(file) {
            if let paths = SessionDirectoryResolver.paths(sessionId: sessionId, in: slug.url,
                                                          probes: &probes) {
                return paths
            }
        }
        return nil
    }

    public mutating func transcript(sessionId: String, projectsRoot: URL) -> URL? {
        guard SessionDirectoryResolver.isPlausibleSessionId(sessionId) else { return nil }
        refresh(projectsRoot)
        let directory = Slug.key(sessionId)
        let file = Slug.key("\(sessionId).jsonl")
        var found: [SessionDirectoryResolver.Candidate] = []
        for slug in slugs where slug.mayContain(file) {
            if let c = SessionDirectoryResolver.candidate(
                sessionId: sessionId, in: slug.url,
                mayHaveDirectory: slug.mayContain(directory), probes: &probes) {
                found.append(c)
            }
        }
        return SessionDirectoryResolver.best(found, probes: &probes)
    }

    private mutating func refresh(_ projectsRoot: URL) {
        if current, root == projectsRoot { return }
        let known = root == projectsRoot
            ? Dictionary(slugs.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
            : [:]
        root = projectsRoot
        current = true
        listings += 1
        let names = (try? FileManager.default.contentsOfDirectory(atPath: projectsRoot.path)) ?? []
        // 順序照根目錄列出來的：撞號時 `locate` 取第一個。
        slugs = names.compactMap { name in
            let url = projectsRoot.appendingPathComponent(name, isDirectory: true)
            stamps += 1
            // 先看 mtime 再列：列的途中才多出來的，下一拍 mtime 對不上就會重列。
            guard let stamp = FileStamp(path: url.path), stamp.isDirectory else { return nil }
            if let old = known[name], old.stamp == stamp { return old }
            listings += 1
            let entries = try? FileManager.default.contentsOfDirectory(atPath: url.path)
            return Slug(name: name, url: url, stamp: stamp,
                        names: entries.map { Set($0.map(Slug.key)) })
        }
    }
}
