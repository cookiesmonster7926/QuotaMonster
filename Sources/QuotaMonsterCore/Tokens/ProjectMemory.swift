import Foundation

/// 記住 `cwd` 屬於哪個專案。工作樹刪掉後讀不到它的 `.git`，只剩這裡知道它是誰的。
///
/// 存在 token 帳本的資料夾（`projects.json`）。只有 git 確認過的才記；什麼時候用記住的、
/// 什麼時候以磁碟為準見 `ProjectResolver`。記過的不刪。
public enum ProjectMemory {

    public struct Outcome: Sendable {
        /// 記憶出了什麼事都照樣完整可用。
        public let grouping: ProjectGrouping
        /// 壞掉或版本較新而改名留著的檔。
        public let setAside: String?
        /// 記憶讀不到或寫不進去的原因。
        public let failure: TokenStoreError?
    }

    /// 讀記憶、歸類、把新確認的寫回去。會碰磁碟，不要在主執行緒上呼叫。
    ///
    /// `store` 是 token 帳本的資料夾，`projects` 是紀錄資料夾（存檔不准寫在它底下）。
    public static func grouping(of cwds: some Sequence<String>, home: String, store: URL, projects: URL,
                                fileSystem: ProjectFileSystem = .disk) -> Outcome {
        let cwds = Set(cwds)
        func resolve(_ remembered: [String: String]) -> (ProjectGrouping, [String: String]) {
            var resolver = ProjectResolver(home: home, fileSystem: fileSystem, remembered: remembered)
            let grouping = resolver.grouping(of: cwds)
            return (grouping, resolver.remembered)
        }
        var grouping: ProjectGrouping?
        var setAside: String?
        do {
            let folder = try TokenLedgerStore(directory: store, projects: projects)
            defer { folder.close() }
            let loaded = try folder.loadProjectMemory()
            setAside = loaded.setAside
            let (resolved, remembered) = resolve(loaded.memory)
            grouping = resolved
            if remembered != loaded.memory { try folder.saveProjectMemory(remembered) }
            return Outcome(grouping: resolved, setAside: setAside, failure: nil)
        } catch {
            let failure = error as? TokenStoreError ?? .io(error.localizedDescription)
            // 帳本正在更新、拿不到鎖：記憶照讀（寫入是原子的），只是這次不寫。
            let readable = failure == .busy ? TokenLedgerStore.peekProjectMemory(in: store) : [:]
            return Outcome(grouping: grouping ?? resolve(readable).0, setAside: setAside, failure: failure)
        }
    }
}

private struct ProjectMemoryFile: Codable {
    static let version = 1
    var version = ProjectMemoryFile.version
    var projects: [String: String]
}

extension TokenLedgerStore {

    static let projectsName = "projects.json"
    private var projectMemory: URL { directory.appendingPathComponent(Self.projectsName) }

    /// 沒有檔就是空的。壞掉或版本較新的檔改名留著；在但讀不到會丟錯。
    func loadProjectMemory() throws -> (memory: [String: String], setAside: String?) {
        guard let data = try contents(of: projectMemory) else { return ([:], nil) }
        if let memory = Self.decodeProjectMemory(data) { return (memory, nil) }
        struct Header: Decodable { let version: Int }
        let found = (try? JSONDecoder().decode(Header.self, from: data))?.version ?? 0
        let kind = found > ProjectMemoryFile.version ? "newer" : "corrupt"
        return ([:], try keep(projectMemory, as: kind, moving: true))
    }

    func saveProjectMemory(_ memory: [String: String]) throws {
        try replace(projectMemory, with: try JSONEncoder().encode(ProjectMemoryFile(projects: memory)))
    }

    /// 不拿鎖、不動任何檔。看不懂就是空的。
    static func peekProjectMemory(in directory: URL) -> [String: String] {
        let data = try? Data(contentsOf: directory.appendingPathComponent(projectsName))
        return data.flatMap(decodeProjectMemory) ?? [:]
    }

    private static func decodeProjectMemory(_ data: Data) -> [String: String]? {
        guard let file = try? JSONDecoder().decode(ProjectMemoryFile.self, from: data),
              file.version == ProjectMemoryFile.version
        else { return nil }
        return file.projects
    }
}
