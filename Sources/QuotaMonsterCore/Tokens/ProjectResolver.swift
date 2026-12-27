import Foundation

/// 一個專案。`id` 是識別（主 repo 或資料夾的完整路徑），`name` 只拿來顯示：
/// 兩個不同位置的同名資料夾 `name` 相同、`id` 不同，不可以併在一起。
public struct TokenProject: Hashable, Sendable {
    public let id: String
    public let name: String
    /// `id` 就是家目錄。畫面上另成一類，不當成某個專案。
    public let isHome: Bool
}

public enum ProjectEntry: Equatable, Sendable { case directory, file }

/// 解析專案要用到的兩個唯讀動作，由外面注入。
public struct ProjectFileSystem: Sendable {
    /// nil ＝ 那裡沒有東西（或看不到）。
    public var entry: @Sendable (String) -> ProjectEntry?
    /// 讀一個小文字檔；讀不到是 nil。
    public var text: @Sendable (String) -> String?

    public init(entry: @escaping @Sendable (String) -> ProjectEntry?,
                text: @escaping @Sendable (String) -> String?) {
        self.entry = entry
        self.text = text
    }

    public static let disk = ProjectFileSystem(
        entry: { path in
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            else { return nil }
            return isDirectory.boolValue ? .directory : .file
        },
        text: { path in
            // 只讀開頭：這裡要的兩種檔都只有一行路徑。
            guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
            defer { try? handle.close() }
            guard let data = try? handle.read(upToCount: 4096) else { return nil }
            return String(data: data, encoding: .utf8)
        })
}

/// `cwd` → 專案。同一個 git repo 的子資料夾與工作樹算同一個。只讀檔，不執行 `git`。
///
/// 路徑整理只做字串處理，不解符號連結。
public struct ProjectResolver: Sendable {

    private let home: String
    private let fileSystem: ProjectFileSystem
    private var known: [String: TokenProject] = [:]

    public init(home: String, fileSystem: ProjectFileSystem = .disk) {
        self.home = Self.normalized(home)
        self.fileSystem = fileSystem
    }

    /// 每個不同的 `cwd` 只碰一次檔案系統。
    public mutating func project(for cwd: String) -> TokenProject {
        if let project = known[cwd] { return project }
        let project = describe(identity(of: cwd))
        known[cwd] = project
        return project
    }

    /// 只有識別（例如報表的鍵）時，還原出顯示名與類別。
    public func describe(_ id: String) -> TokenProject {
        if id == home { return TokenProject(id: id, name: "~", isHome: true) }
        let name = id.split(separator: "/").last.map(String.init) ?? id
        return TokenProject(id: id, name: name, isHome: false)
    }

    private func identity(of cwd: String) -> String {
        guard cwd.hasPrefix("/") else { return cwd }
        let path = Self.normalized(cwd)
        // 刪掉的 `<repo>/.claude/worktrees/<名字>`：前半段就是開它的那個 repo。
        if let marker = path.range(of: "/.claude/worktrees/"), fileSystem.entry(path) == nil {
            let prefix = String(path[..<marker.lowerBound])
            if !prefix.isEmpty, prefix != home {
                // 前半段也不在了就停在這裡，不往上併到別的 repo。
                guard fileSystem.entry(prefix) != nil else { return prefix }
                return repository(containing: prefix) ?? prefix
            }
        }
        // 路徑不在了也走同一條：往上自然會走到還存在的祖先。
        return repository(containing: path) ?? path
    }

    /// 往上找 `.git`。到家目錄或根目錄就停：家目錄本身是 repo 也不算專案。
    private func repository(containing path: String) -> String? {
        var directory = path
        // `count > 1`：停在 "/"；就算進來的是相對路徑，走到空字串也會停。
        while directory != home, directory.count > 1 {
            switch fileSystem.entry(directory + "/.git") {
            case .directory: return directory
            case .file: return mainRepository(of: directory)
            case nil: directory = Self.parent(directory)
            }
        }
        return nil
    }

    /// `.git` 是檔案：照 `gitdir:` 與它的 `commondir` 找回主 repo。
    /// 找不回去（子模組、分開放的 git 資料夾、看不懂的內容）就是這一層自己。
    private func mainRepository(of directory: String) -> String {
        let marker = "gitdir:"
        guard let line = firstLine(directory + "/.git"), line.hasPrefix(marker) else { return directory }
        let target = line.dropFirst(marker.count).trimmingCharacters(in: .whitespaces)
        let gitDirectory = Self.absolute(target, from: directory)

        let common: String
        if let relative = firstLine(gitDirectory + "/commondir") {
            common = Self.absolute(relative, from: gitDirectory)
        } else {
            // 主 repo 那邊的登記被清掉了：`<repo>/.git/worktrees/<名字>` 這個形狀本身就說了是誰的。
            let worktrees = Self.parent(gitDirectory)
            guard worktrees.hasSuffix("/.git/worktrees") else { return directory }
            common = Self.parent(worktrees)
        }
        // 裸 repo 沒有外層資料夾可認，共用的那個資料夾就是它。
        let main = common.hasSuffix("/.git") ? Self.parent(common) : common
        return main == home ? directory : main
    }

    private func firstLine(_ path: String) -> String? {
        fileSystem.text(path)?.split(whereSeparator: \.isNewline).first.map(String.init)
    }

    private static func parent(_ path: String) -> String {
        (path as NSString).deletingLastPathComponent
    }

    private static func absolute(_ path: String, from base: String) -> String {
        normalized(path.hasPrefix("/") ? path : base + "/" + path)
    }

    /// 拿掉多餘的 `/`、`.`、`..`。不碰磁碟。
    private static func normalized(_ path: String) -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/") {
            switch part {
            case ".": continue
            case "..": _ = parts.popLast()
            default: parts.append(part)
            }
        }
        return (path.hasPrefix("/") ? "/" : "") + parts.joined(separator: "/")
    }
}
