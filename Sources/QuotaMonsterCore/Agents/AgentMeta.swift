import Foundation

/// `agent-<id>.meta.json` 這個 sidecar 的內容，加上從檔名推出的 agentId。
///
/// 實測 187 個真實檔案共有 **5 種 key 組合**，所以只有三個欄位是必要的。
/// 這個 schema 沒有任何官方契約 —— 未知的 key 必須無害，缺少的 key 必須容忍。
public struct AgentMeta: Equatable, Sendable {
    /// 從檔名推得（`agent-<id>.meta.json`）。檔案內容裡**沒有**這個欄位。
    public let agentId: String
    public let agentType: String
    public let description: String
    public let spawnDepth: Int

    /// 只有 workflow subagent 有。
    public let workflowPhase: String?
    /// 只有一般 Agent 工具的 subagent 有 —— 這是連回母 transcript 的鑰匙。
    public let toolUseId: String?
    /// 只有深度 ≥2 的一般 subagent 有。
    public let parentAgentId: String?
    public let requestShape: String?

    /// workflow agent **沒有任何 parent 欄位**，只能靠目錄路徑連回去。
    /// 這一點決定了樹的建構必須有兩套連結法。
    public var isWorkflowAgent: Bool { agentType == "workflow-subagent" }

    public init(agentId: String, agentType: String, description: String, spawnDepth: Int,
                workflowPhase: String? = nil, toolUseId: String? = nil,
                parentAgentId: String? = nil, requestShape: String? = nil) {
        self.agentId = agentId
        self.agentType = agentType
        self.description = description
        self.spawnDepth = spawnDepth
        self.workflowPhase = workflowPhase
        self.toolUseId = toolUseId
        self.parentAgentId = parentAgentId
        self.requestShape = requestShape
    }
}

public struct AgentMetaReader: Sendable {
    public init() {}

    static func isMetaFileName(_ name: String) -> Bool {
        name.hasPrefix("agent-") && name.hasSuffix(".meta.json")
    }

    /// - Returns: 檔名不是 `agent-*.meta.json`、或內容缺少必要欄位時回傳 nil。
    public func read(_ url: URL) -> AgentMeta? {
        let name = url.lastPathComponent
        guard Self.isMetaFileName(name) else { return nil }
        let agentId = String(name.dropFirst("agent-".count).dropLast(".meta.json".count))
        guard !agentId.isEmpty,
              let data = try? Data(contentsOf: url), !data.isEmpty,
              let d = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let agentType = d["agentType"] as? String,
              let description = d["description"] as? String,
              let spawnDepth = (d["spawnDepth"] as? NSNumber)?.intValue
        else { return nil }

        return AgentMeta(
            agentId: agentId,
            agentType: agentType,
            description: description,
            spawnDepth: spawnDepth,
            workflowPhase: d["workflowPhase"] as? String,
            toolUseId: d["toolUseId"] as? String,
            parentAgentId: d["parentAgentId"] as? String,
            requestShape: d["requestShape"] as? String
        )
    }
}

/// 一個檔案或目錄「有沒有變過」的指紋。
///
/// `changed`（ctime）不能省：原地改寫之後把 mtime 設回去，只有它看得出來。
struct FileStamp: Equatable, Sendable {
    let device: UInt64
    let inode: UInt64
    let size: Int64
    let modified: Int64, modifiedNanos: Int
    let changed: Int64, changedNanos: Int
    let isDirectory: Bool

    /// 跟著符號連結走：讀內容與列目錄的人看到的是指到的那一個。
    init?(path: String) {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        device = UInt64(truncatingIfNeeded: info.st_dev)
        inode = UInt64(info.st_ino)
        size = Int64(info.st_size)
        modified = Int64(info.st_mtimespec.tv_sec)
        modifiedNanos = info.st_mtimespec.tv_nsec
        changed = Int64(info.st_ctimespec.tv_sec)
        changedNanos = info.st_ctimespec.tv_nsec
        isDirectory = info.st_mode & S_IFMT == S_IFDIR
    }
}

/// `AgentMetaReader` 加上「檔案沒變就不重讀」。
///
/// meta 寫一次就不太會再動，而建樹每 3 秒把每一份重讀、重解析一次。
/// ⚠️ 只記**讀成功**的：讀不到或寫到一半的下一拍要再試（開檔失敗不會改指紋）。
final class AgentMetaCache: @unchecked Sendable {
    /// 這麼久沒人問就放掉 —— session 結束後沒有人會通知這裡。
    static let keep: TimeInterval = 60

    private struct Entry {
        let stamp: FileStamp
        let meta: AgentMeta
        var usedAt: Date
    }

    private let reader = AgentMetaReader()
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var purgedAt: Date?
    private var readCount = 0

    /// 真的開檔解析過幾次。只給測試用。
    var reads: Int { lock.withLock { readCount } }
    var count: Int { lock.withLock { entries.count } }

    func read(_ url: URL, now: Date) -> AgentMeta? {
        lock.lock()
        defer { lock.unlock() }
        if abs(now.timeIntervalSince(purgedAt ?? .distantPast)) >= Self.keep {
            entries = entries.filter { now.timeIntervalSince($0.value.usedAt) < Self.keep }
            purgedAt = now
        }
        let path = url.path
        // 指紋在讀之前拿：讀的途中被改掉的，下一拍對不上就會重讀。
        guard let stamp = FileStamp(path: path) else {
            entries[path] = nil
            return nil
        }
        if let hit = entries[path], hit.stamp == stamp {
            entries[path]?.usedAt = now
            return hit.meta
        }
        readCount += 1
        let meta = reader.read(url)
        entries[path] = meta.map { Entry(stamp: stamp, meta: $0, usedAt: now) }
        return meta
    }
}
