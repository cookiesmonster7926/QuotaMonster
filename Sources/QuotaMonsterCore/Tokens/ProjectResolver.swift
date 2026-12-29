import Foundation

/// 一個專案。`id` 是識別（主 repo 或資料夾的完整路徑），`name` 只拿來顯示：
/// 兩個不同位置的同名資料夾 `name` 相同、`id` 不同，不可以併在一起。
public struct TokenProject: Hashable, Sendable {
    public let id: String
    public let name: String
    /// `id` 就是家目錄。畫面上另成一類，不當成某個專案。
    public let isHome: Bool
    /// 暫存資料夾那一類（不是某一個資料夾）。顯示名由畫面決定。
    public var isTemporary: Bool { id == ProjectResolver.temporaryID }
}

/// 全部 `cwd` 一起看之後的歸屬。用法：`ledger.report(…, projectID: grouping.id(of:))`。
public struct ProjectGrouping: Sendable {
    fileprivate let ids: [String: String]
    /// 建這份分組時沒給的 `cwd` 原樣回傳。
    public func id(of cwd: String) -> String { ids[cwd] ?? cwd }
}

extension TokenLedger {
    /// 現在有訊息歸在那裡的 `cwd`。不看字串表：合併時改了歸屬，舊字串還留在表裡，
    /// 留不留得下來看餵入順序。
    public var workingDirectories: Set<String> {
        // 先收索引再換成字串：直接收字串會先建一個跟筆數一樣長的陣列。
        var used = Set<Int32>()
        for entry in entries { used.insert(entry.cwd) }
        return Set(used.compactMap { cwds[$0] })
    }
}

public enum ProjectEntry: Equatable, Sendable { case directory, file }

/// 解析專案要用到的兩個唯讀動作，由外面注入。
public struct ProjectFileSystem: Sendable {
    /// nil ＝ 那裡沒有東西（或看不到）。
    public var entry: @Sendable (String) -> ProjectEntry?
    /// 讀一個小文字檔；打不開或讀不出來是 nil。讀到了但是空的、不是文字，是空字串。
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
            do {
                // 空檔讀出來是 nil，不是錯誤。
                let data = try handle.read(upToCount: 4096) ?? Data()
                return String(data: data, encoding: .utf8) ?? ""
            } catch {
                return nil
            }
        })
}

/// `cwd` → 專案。同一個 git repo 的子資料夾與工作樹算同一個。只讀檔，不執行 `git`。
///
/// `project(for:)` 一次看一個 `cwd`；`grouping(of:)` 看全部，再把不在 git 裡的零碎資料夾併起來。
///
/// 路徑整理只做字串處理，不解符號連結。
public struct ProjectResolver: Sendable {

    /// 暫存類的識別。開頭的 NUL 讓它不可能撞到任何路徑。
    public static let temporaryID = "\u{0}temporary"
    private static let temporaryRoots = ["/tmp", "/private/tmp", "/var/folders", "/private/var/folders"]

    private struct Location: Sendable {
        let id: String
        /// `id` 是磁碟上的 git 資訊確認過的。
        let isInGit: Bool
        /// false ＝ 這次有東西讀不到，不可以寫進記憶。
        var isRecordable = true
    }

    private let home: String
    private let fileSystem: ProjectFileSystem
    private var known: [String: Location] = [:]
    /// git 確認過的 `cwd`（整理過的寫法）→ 識別：傳進來的加上這次確認的。存檔見 `ProjectMemory`。
    public private(set) var remembered: [String: String]

    public init(home: String, fileSystem: ProjectFileSystem = .disk, remembered: [String: String] = [:]) {
        self.home = Self.normalized(home)
        self.fileSystem = fileSystem
        self.remembered = remembered
    }

    /// 每個不同的 `cwd` 只碰一次檔案系統。
    public mutating func project(for cwd: String) -> TokenProject {
        describe(location(of: cwd).id)
    }

    /// 這個 `cwd` 的歸屬是不是從磁碟上的 git 資訊確認的（含以前確認、記在 `remembered` 的）。
    /// `false` 包含：一般資料夾、家目錄、相對路徑、連前半段都不在的已刪工作樹。
    public mutating func isInGit(_ cwd: String) -> Bool {
        location(of: cwd).isInGit
    }

    /// 全部 `cwd` 一起歸類，結果與傳入順序無關。git 專案與 `project(for:)` 完全相同；
    /// 其他的：
    /// - 在暫存資料夾底下的合成一類（`temporaryID`）。
    /// - 否則併進「本身也出現過」的最上層祖先；家目錄、它的直接子資料夾、它的上層與根目錄
    ///   不可以當目的地，不然不相干的東西會全部被吃成一個。
    public mutating func grouping(of cwds: some Sequence<String>) -> ProjectGrouping {
        let cwds = Set(cwds)
        let seen = Set(cwds.map(Self.normalized))
        var ids: [String: String] = [:]
        for cwd in cwds {
            let location = location(of: cwd)
            ids[cwd] = location.isInGit ? location.id : gathered(location.id, seen: seen)
        }
        return ProjectGrouping(ids: ids)
    }

    /// 只有識別（例如報表的鍵）時，還原出顯示名與類別。
    public func describe(_ id: String) -> TokenProject {
        if id == home { return TokenProject(id: id, name: "~", isHome: true) }
        if id == Self.temporaryID { return TokenProject(id: id, name: "tmp", isHome: false) }
        let name = id.split(separator: "/").last.map(String.init) ?? id
        return TokenProject(id: id, name: name, isHome: false)
    }

    /// 不在 git 裡的資料夾要算到哪裡。
    private func gathered(_ path: String, seen: Set<String>) -> String {
        guard path.hasPrefix("/"), path != home else { return path }
        if Self.temporaryRoots.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
            return Self.temporaryID
        }
        var destination = path
        var directory = Self.parent(path)
        // 一路走到根目錄之前，記住最上面那個可以併的；根目錄本身不算。
        while directory.count > 1 {
            if seen.contains(directory), !isTooBroad(directory) { destination = directory }
            directory = Self.parent(directory)
        }
        return destination
    }

    private func isTooBroad(_ directory: String) -> Bool {
        directory == home || Self.parent(directory) == home || home.hasPrefix(directory + "/")
    }

    /// 每個不同的 `cwd` 只碰一次檔案系統。
    private mutating func location(of cwd: String) -> Location {
        if let location = known[cwd] { return location }
        let location = locate(cwd)
        known[cwd] = location
        // 退路的結果不記，也不拿它去蓋掉以前確認過的：刪掉的工作樹可能又被寫出一個空殼資料夾。
        if location.isInGit, location.isRecordable { remembered[Self.normalized(cwd)] = location.id }
        return location
    }

    private func locate(_ cwd: String) -> Location {
        guard cwd.hasPrefix("/") else { return Location(id: cwd, isInGit: false) }
        let path = Self.normalized(cwd)
        // 路徑不在了才用記住的；還在就以磁碟現況為準。
        if let id = remembered[path], fileSystem.entry(path) == nil {
            return Location(id: id, isInGit: true)
        }
        // 刪掉的 `<repo>/.claude/worktrees/<名字>`：前半段就是開它的那個 repo。
        if let marker = path.range(of: "/.claude/worktrees/"), fileSystem.entry(path) == nil {
            let prefix = String(path[..<marker.lowerBound])
            if !prefix.isEmpty, prefix != home {
                // 前半段也不在了就停在這裡，不往上併到別的 repo。
                guard fileSystem.entry(prefix) != nil,
                      let found = location(containing: prefix, for: path)
                else { return Location(id: prefix, isInGit: false) }
                return found
            }
        }
        // 路徑不在了也走同一條：往上自然會走到還存在的祖先。
        return location(containing: path, for: path) ?? Location(id: path, isInGit: false)
    }

    /// 往上找 `.git`。到家目錄或根目錄就停：家目錄本身是 repo 也不算專案。nil ＝ 沒找到。
    /// `cwd` 是正在問的那一個，`.git` 讀不到時拿它查記憶。
    private func location(containing path: String, for cwd: String) -> Location? {
        var directory = path
        // `count > 1`：停在 "/"；就算進來的是相對路徑，走到空字串也會停。
        while directory != home, directory.count > 1 {
            switch fileSystem.entry(directory + "/.git") {
            case .directory: return Location(id: directory, isInGit: true)
            case .file:
                guard let contents = fileSystem.text(directory + "/.git") else {
                    // 讀不到不是「磁碟說它自己就是專案」：用記住的，沒記過才算這一層，都不寫回。
                    return Location(id: remembered[cwd] ?? directory, isInGit: true,
                                    isRecordable: false)
                }
                return Location(id: mainRepository(of: directory, gitFile: contents), isInGit: true)
            case nil: directory = Self.parent(directory)
            }
        }
        return nil
    }

    /// `.git` 是檔案：照 `gitdir:` 與它的 `commondir` 找回主 repo。
    /// 找不回去（子模組、分開放的 git 資料夾、看不懂的內容）就是這一層自己。
    private func mainRepository(of directory: String, gitFile: String) -> String {
        let marker = "gitdir:"
        guard let line = Self.firstLine(of: gitFile), line.hasPrefix(marker) else { return directory }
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
        fileSystem.text(path).flatMap(Self.firstLine(of:))
    }

    private static func firstLine(of text: String) -> String? {
        text.split(whereSeparator: \.isNewline).first.map(String.init)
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
