import Testing
import Foundation
@testable import QuotaMonsterCore

/// `cwd` → 專案。檔案系統是假的，路徑都是編的。
@Suite("ProjectResolver")
struct ProjectResolverTests {

    /// 假的檔案系統。`add…` 會連同上層資料夾一起建出來。
    final class Disk: @unchecked Sendable {
        private(set) var directories: Set<String> = ["/"]
        private(set) var files: [String: String] = [:]
        private(set) var queries = 0
        /// 檔案在、但讀不到。
        var unreadable: Set<String> = []

        func directory(_ path: String) {
            var p = path
            while p != "/" && !p.isEmpty {
                directories.insert(p)
                p = (p as NSString).deletingLastPathComponent
            }
        }

        func file(_ path: String, _ text: String) {
            directory((path as NSString).deletingLastPathComponent)
            files[path] = text
        }

        /// 一個有 `.git` 資料夾的 repo。
        func repository(_ path: String) { directory(path + "/.git") }

        /// `git worktree add` 做出來的樣子。
        func worktree(_ path: String, of main: String, name: String) {
            file(path + "/.git", "gitdir: \(main)/.git/worktrees/\(name)\n")
            file("\(main)/.git/worktrees/\(name)/commondir", "../..\n")
        }

        var system: ProjectFileSystem {
            ProjectFileSystem(
                entry: { [self] path in
                    queries += 1
                    if directories.contains(path) { return .directory }
                    return files[path] == nil ? nil : .file
                },
                text: { [self] path in
                    queries += 1
                    return unreadable.contains(path) ? nil : files[path]
                })
        }
    }

    static let home = "/tmp/demo/home"

    static func resolve(_ cwd: String, _ disk: Disk) -> TokenProject {
        var resolver = ProjectResolver(home: home, fileSystem: disk.system)
        return resolver.project(for: cwd)
    }

    @Test("repo 裡的子資料夾算那個 repo")
    func subfolderBelongsToTheRepository() {
        let disk = Disk()
        disk.repository("/tmp/demo/home/code/alpha")
        disk.directory("/tmp/demo/home/code/alpha/src/deep")
        let p = Self.resolve("/tmp/demo/home/code/alpha/src/deep", disk)
        #expect(p == TokenProject(id: "/tmp/demo/home/code/alpha", name: "alpha", isHome: false))
    }

    @Test("工作樹照 gitdir 與 commondir 找回主 repo")
    func worktreeBelongsToTheMainRepository() {
        let disk = Disk()
        disk.repository("/tmp/demo/alpha")
        disk.worktree("/tmp/demo/trees/lane-a", of: "/tmp/demo/alpha", name: "lane-a")
        disk.directory("/tmp/demo/trees/lane-a/src")
        #expect(Self.resolve("/tmp/demo/trees/lane-a/src", disk).id == "/tmp/demo/alpha")
        #expect(Self.resolve("/tmp/demo/trees/lane-a", disk).name == "alpha")
    }

    @Test("commondir 說了算，不是靠 gitdir 的路徑長相猜")
    func commondirWins() {
        let disk = Disk()
        disk.file("/tmp/demo/wt/.git", "gitdir: ../admin/w1\n")
        disk.file("/tmp/demo/admin/w1/commondir", "/tmp/demo/alpha/.git\n")
        #expect(Self.resolve("/tmp/demo/wt", disk).id == "/tmp/demo/alpha")
    }

    @Test("主 repo 那邊的登記被清掉了：照 gitdir 的形狀找回去")
    func prunedWorktreeStillNamesItsRepository() {
        let disk = Disk()
        disk.file("/tmp/demo/wt/.git", "gitdir: /tmp/demo/alpha/.git/worktrees/wt\n")
        #expect(Self.resolve("/tmp/demo/wt", disk).id == "/tmp/demo/alpha")
    }

    @Test("裸 repo 的工作樹彼此算同一個專案")
    func worktreesOfABareRepository() {
        let disk = Disk()
        for name in ["one", "two"] {
            disk.file("/tmp/demo/\(name)/.git", "gitdir: /tmp/demo/store.git/worktrees/\(name)\n")
            disk.file("/tmp/demo/store.git/worktrees/\(name)/commondir", "../..\n")
        }
        #expect(Self.resolve("/tmp/demo/one", disk).id == "/tmp/demo/store.git")
        #expect(Self.resolve("/tmp/demo/two", disk).id == "/tmp/demo/store.git")
    }

    @Test("子模組（.git 是檔、沒有 commondir）自己是一個專案")
    func submoduleIsItsOwnProject() {
        let disk = Disk()
        disk.repository("/tmp/demo/alpha")
        disk.file("/tmp/demo/alpha/sub/.git", "gitdir: ../.git/modules/sub\n")
        disk.directory("/tmp/demo/alpha/.git/modules/sub")
        #expect(Self.resolve("/tmp/demo/alpha/sub", disk).id == "/tmp/demo/alpha/sub")
    }

    @Test(".git 檔看不懂：那一層就是專案，不往上併")
    func unreadableGitFile() {
        let disk = Disk()
        disk.repository("/tmp/demo/outer")
        disk.file("/tmp/demo/outer/inner/.git", "garbage\n")
        #expect(Self.resolve("/tmp/demo/outer/inner", disk).id == "/tmp/demo/outer/inner")
    }

    @Test("家目錄是 git repo 也不算專案；家目錄自己另成一類")
    func homeRepositoryIsNotAProject() {
        let disk = Disk()
        disk.repository(Self.home)
        disk.directory(Self.home + "/notes")
        let inside = Self.resolve(Self.home + "/notes", disk)
        #expect(inside == TokenProject(id: Self.home + "/notes", name: "notes", isHome: false))
        let home = Self.resolve(Self.home, disk)
        #expect(home == TokenProject(id: Self.home, name: "~", isHome: true))
    }

    @Test("家目錄 repo 的工作樹不併進家目錄")
    func worktreeOfTheHomeRepository() {
        let disk = Disk()
        disk.repository(Self.home)
        disk.worktree("/tmp/demo/wt", of: Self.home, name: "wt")
        #expect(Self.resolve("/tmp/demo/wt", disk).id == "/tmp/demo/wt")
    }

    @Test("不同位置的同名資料夾不併在一起")
    func sameNameDifferentPlace() {
        let disk = Disk()
        disk.repository("/tmp/demo/one/app")
        disk.repository("/tmp/demo/two/app")
        let a = Self.resolve("/tmp/demo/one/app", disk)
        let b = Self.resolve("/tmp/demo/two/app", disk)
        #expect(a.name == "app")
        #expect(b.name == "app")
        #expect(a.id != b.id)
        #expect(a != b)
    }

    @Test("路徑不在了，祖先還在某個 repo 裡：算那個 repo")
    func deletedPathInsideARepository() {
        let disk = Disk()
        disk.repository("/tmp/demo/alpha")
        #expect(Self.resolve("/tmp/demo/alpha/gone/deeper", disk).id == "/tmp/demo/alpha")
    }

    @Test(".claude/worktrees 不在了：取前半段，即使前半段也不在、更上面還有 repo")
    func deletedAgentWorktree() {
        let disk = Disk()
        disk.repository("/tmp/demo/outer")
        let p = Self.resolve("/tmp/demo/outer/alpha/.claude/worktrees/agent-1/src", disk)
        #expect(p == TokenProject(id: "/tmp/demo/outer/alpha", name: "alpha", isHome: false))
    }

    @Test(".claude/worktrees 的前半段還在而且是 repo 的子資料夾：算那個 repo")
    func deletedAgentWorktreeUnderASubfolder() {
        let disk = Disk()
        disk.repository("/tmp/demo/alpha")
        disk.directory("/tmp/demo/alpha/pkg")
        #expect(Self.resolve("/tmp/demo/alpha/pkg/.claude/worktrees/x", disk).id == "/tmp/demo/alpha")
    }

    @Test(".claude/worktrees 前半段是家目錄：不併進家目錄")
    func deletedWorktreeShapeAtHome() {
        let disk = Disk()
        disk.directory(Self.home)
        let cwd = Self.home + "/.claude/worktrees/agent-1"
        #expect(Self.resolve(cwd, disk) == TokenProject(id: cwd, name: "agent-1", isHome: false))
    }

    @Test("都找不到：識別是完整路徑，顯示名是最後一段")
    func lastComponentFallback() {
        let p = Self.resolve("/tmp/demo/gone/thing", Disk())
        #expect(p == TokenProject(id: "/tmp/demo/gone/thing", name: "thing", isHome: false))
    }

    @Test("尾端斜線、. 與 .. 不會變成另一個專案")
    func pathsAreNormalised() {
        let disk = Disk()
        #expect(Self.resolve("/tmp/demo/x/../thing/./", disk).id == "/tmp/demo/thing")
        #expect(Self.resolve(Self.home + "/", disk).isHome)
    }

    @Test("不是絕對路徑：原樣，不碰檔案系統")
    func relativePath() {
        let disk = Disk()
        #expect(Self.resolve("demo/thing", disk) == TokenProject(id: "demo/thing", name: "thing", isHome: false))
        #expect(disk.queries == 0)
    }

    @Test("同一個 cwd 只解析一次")
    func eachCwdIsResolvedOnce() {
        let disk = Disk()
        disk.repository("/tmp/demo/alpha")
        var resolver = ProjectResolver(home: Self.home, fileSystem: disk.system)
        let first = resolver.project(for: "/tmp/demo/alpha/sub")
        let asked = disk.queries
        #expect(asked > 0)
        #expect(resolver.project(for: "/tmp/demo/alpha/sub") == first)
        #expect(disk.queries == asked)
    }

    @Test("從識別就能還原顯示名與類別")
    func describeFromTheIdentity() {
        let resolver = ProjectResolver(home: Self.home, fileSystem: Disk().system)
        #expect(resolver.describe("/tmp/demo/alpha") == TokenProject(id: "/tmp/demo/alpha", name: "alpha", isHome: false))
        #expect(resolver.describe(Self.home).isHome)
    }

    @Test("真的磁碟：資料夾、檔、不存在、讀文字")
    func diskImplementation() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-projects-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let base = root.path
        let admin = base + "/alpha/.git/worktrees/w"
        try FileManager.default.createDirectory(atPath: admin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: base + "/wt", withIntermediateDirectories: true)
        try "../..\n".write(toFile: admin + "/commondir", atomically: true, encoding: .utf8)
        try "gitdir: \(admin)\n".write(toFile: base + "/wt/.git", atomically: true, encoding: .utf8)

        let fs = ProjectFileSystem.disk
        #expect(fs.entry(base + "/alpha") == .directory)
        #expect(fs.entry(base + "/wt/.git") == .file)
        #expect(fs.entry(base + "/nothing") == nil)
        #expect(fs.text(base + "/nothing") == nil)
        var resolver = ProjectResolver(home: Self.home)
        #expect(resolver.project(for: base + "/wt").id == base + "/alpha")
    }

    @Test("真的磁碟：打不開是 nil；打得開但是空的、不是文字，算讀到了")
    func diskTellsUnreadableFromMeaningless() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-projects-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let fs = ProjectFileSystem.disk
        let empty = root.appendingPathComponent("empty"), binary = root.appendingPathComponent("binary")
        let locked = root.appendingPathComponent("locked")
        try Data().write(to: empty)
        try Data([0xff, 0xfe, 0x00]).write(to: binary)
        try Data("gitdir: x\n".utf8).write(to: locked)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        #expect(fs.text(empty.path) == "")
        #expect(fs.text(binary.path) == "")
        #expect(fs.text(locked.path) == nil)
        // 資料夾打得開、讀不出來。
        #expect(fs.text(root.path) == nil)
    }
}

/// 全部 `cwd` 一起看：把零碎的資料夾併起來。
/// 家目錄刻意不放在 `/tmp` 底下，不然整組都算暫存資料夾。
@Suite("ProjectGrouping")
struct ProjectGroupingTests {

    typealias Disk = ProjectResolverTests.Disk

    static let home = "/demo/home"
    static let work = "/demo/home/work"

    static func group(_ cwds: [String], _ disk: Disk = Disk()) -> ProjectGrouping {
        var resolver = ProjectResolver(home: home, fileSystem: disk.system)
        return resolver.grouping(of: cwds)
    }

    static func ids(_ cwds: [String], _ disk: Disk = Disk()) -> [String] {
        let grouping = group(cwds, disk)
        return cwds.map(grouping.id(of:))
    }

    @Test("不在 git 的子資料夾併進出現過的祖先，取最上面那一層")
    func mergesIntoTheTopmostSeenAncestor() {
        let notes = Self.work + "/notes"
        #expect(Self.ids([notes + "/a/b/c", notes + "/a", notes]) == [notes, notes, notes])
    }

    @Test("祖先沒有出現過就不併")
    func unseenAncestorIsNotADestination() {
        let cwds = [Self.work + "/notes/a", Self.work + "/notes/b"]
        #expect(Self.ids(cwds) == cwds)
    }

    @Test("家目錄與家目錄的直接子資料夾不可以當目的地")
    func homeAndItsChildrenNeverAbsorb() {
        let desktop = Self.home + "/Desktop"
        let cwds = [Self.home, desktop, desktop + "/x", desktop + "/x/y", desktop + "/z"]
        #expect(Self.ids(cwds) == [Self.home, desktop, desktop + "/x", desktop + "/x", desktop + "/z"])
    }

    @Test("根目錄與家目錄的上層也不可以當目的地")
    func ancestorsOfHomeNeverAbsorb() {
        let cwds = ["/", "/demo", "/demo/other", Self.work + "/x"]
        #expect(Self.ids(cwds) == cwds)
    }

    @Test("不在家目錄底下的資料夾一樣會併")
    func mergesOutsideHome() {
        #expect(Self.ids(["/opt/data", "/opt/data/a"]) == ["/opt/data", "/opt/data"])
    }

    @Test("git 專案的結果一個都不變，即使上層是出現過的資料夾或在暫存區")
    func gitProjectsAreUntouched() {
        let outer = Self.work + "/outer"
        let disk = Disk()
        disk.repository(outer + "/inner")
        disk.directory(outer + "/inner/src")
        disk.worktree(outer + "/trees/lane", of: Self.work + "/alpha", name: "lane")
        disk.repository("/private/tmp/demo/clone")
        let cwds = [outer, outer + "/trees", outer + "/inner/src", outer + "/trees/lane",
                    outer + "/inner/.claude/worktrees/gone", "/private/tmp/demo/clone"]
        #expect(Self.ids(cwds, disk) == [outer, outer, outer + "/inner", Self.work + "/alpha",
                                         outer + "/inner", "/private/tmp/demo/clone"])
    }

    @Test("暫存資料夾底下、不在 git 的合成一類", arguments: [
        "/tmp", "/tmp/demo/a", "/private/tmp/demo/b", "/var/folders/xx/c", "/private/var/folders/xx/d",
    ])
    func temporaryFolders(cwd: String) {
        #expect(Self.ids([cwd]) == [ProjectResolver.temporaryID])
    }

    @Test("只是名字像的不算暫存", arguments: [
        "/tmpfiles/x", "/demo/home/work/tmp/x", "/demo/var/folders/x", "/private/demo",
    ])
    func lookalikesAreNotTemporary(cwd: String) {
        #expect(Self.ids([cwd]) == [cwd])
    }

    @Test("家目錄自己放在暫存資料夾底下：仍是家目錄，不算暫存")
    func homeInsideATemporaryFolderStaysHome() {
        var resolver = ProjectResolver(home: "/tmp/demo/home", fileSystem: Disk().system)
        let grouping = resolver.grouping(of: ["/tmp/demo/home"])
        #expect(grouping.id(of: "/tmp/demo/home") == "/tmp/demo/home")
    }

    @Test("暫存類的旗標從識別就能還原；別的都是 false")
    func temporaryFlag() {
        let resolver = ProjectResolver(home: Self.home, fileSystem: Disk().system)
        let temporary = resolver.describe(ProjectResolver.temporaryID)
        #expect(temporary.isTemporary)
        #expect(!temporary.isHome)
        #expect(temporary.id == ProjectResolver.temporaryID)
        #expect(!resolver.describe(Self.home).isTemporary)
        #expect(!resolver.describe("/demo/temporary").isTemporary)
    }

    @Test("已刪的工作樹、前半段也不在：磁碟上確認不了，照一般資料夾處理")
    func deletedWorktreeOfADeletedRepository() {
        let kept = Self.work + "/gone"
        let cwds = [kept + "/.claude/worktrees/x", "/private/tmp/demo/g/.claude/worktrees/x"]
        #expect(Self.ids(cwds) == [kept, ProjectResolver.temporaryID])
    }

    @Test("傳入順序不影響結果")
    func orderDoesNotMatter() {
        let notes = Self.work + "/notes"
        let cwds = [notes, notes + "/a", notes + "/a/b", Self.work + "/z/1", "/tmp/demo/a"]
        let expected = [notes, notes, notes, Self.work + "/z/1", ProjectResolver.temporaryID]
        let forward = Self.group(cwds)
        let backward = Self.group(cwds.reversed())
        #expect(cwds.map(forward.id(of:)) == expected)
        #expect(cwds.map(backward.id(of:)) == expected)
    }

    @Test("出現過的 cwd 帶尾端斜線也算數；相對路徑原樣")
    func normalisedAndRelative() {
        let notes = Self.work + "/notes"
        #expect(Self.ids([notes + "/", notes + "//a/.", "demo/thing", "demo"])
                == [notes, notes, "demo/thing", "demo"])
    }

    @Test("分組裡沒有的 cwd 原樣回傳")
    func unknownCwdPassesThrough() {
        #expect(Self.group([]).id(of: "/demo/never") == "/demo/never")
    }

    @Test("isInGit：只有磁碟上的 git 資訊確認過的才算")
    func confirmedByGit() {
        let disk = Disk()
        disk.repository(Self.home)
        disk.repository(Self.work + "/alpha")
        disk.directory(Self.work + "/plain")
        var resolver = ProjectResolver(home: Self.home, fileSystem: disk.system)
        let inside = resolver.isInGit(Self.work + "/alpha/src")
        let deletedWorktree = resolver.isInGit(Self.work + "/alpha/.claude/worktrees/gone")
        let plain = resolver.isInGit(Self.work + "/plain")
        let worktreeOfPlain = resolver.isInGit(Self.work + "/plain/.claude/worktrees/gone")
        let worktreeOfNothing = resolver.isInGit(Self.work + "/gone/.claude/worktrees/x")
        let home = resolver.isInGit(Self.home)
        let relative = resolver.isInGit("demo/thing")
        #expect(inside)
        #expect(deletedWorktree)
        #expect(!plain)
        #expect(!worktreeOfPlain)
        #expect(!worktreeOfNothing)
        #expect(!home)
        #expect(!relative)
    }

    static func record(_ id: String, _ cwd: String?, at millis: Int64 = 1_000, output: Int = 1) -> TokenRecord {
        TokenRecord(messageID: id, requestID: "req", timestampMillis: millis, cwd: cwd, model: nil,
                    isSubagent: false, counts: TokenCounts(output: output))
    }

    @Test("report(projectID:) 直接用：併起來的總量相加，只看暫存類也可以")
    func worksWithTheReport() {
        let notes = Self.work + "/notes"
        var ledger = TokenLedger()
        ledger.add(Self.record("msg_a", notes, output: 1))
        ledger.add(Self.record("msg_b", notes + "/a", output: 2))
        ledger.add(Self.record("msg_c", "/tmp/demo/a", output: 4))
        ledger.add(Self.record("msg_d", "/private/tmp/demo/b", output: 8))
        ledger.add(Self.record("msg_e", nil, output: 16))
        var resolver = ProjectResolver(home: Self.home, fileSystem: Disk().system)
        let grouping = resolver.grouping(of: ledger.workingDirectories)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let day = Date(timeIntervalSince1970: 1)

        let all = ledger.report(from: day, through: day, calendar: calendar,
                                projectID: grouping.id(of:))
        let totals = all.day(containing: day, calendar: calendar)?.projects.mapValues(\.total)
        let expected: [String?: Int] = [notes: 3, ProjectResolver.temporaryID: 12, nil: 16]
        #expect(totals == expected)
        let only = ledger.report(from: day, through: day, calendar: calendar,
                                 only: ProjectResolver.temporaryID, projectID: grouping.id(of:))
        #expect(only.day(containing: day, calendar: calendar)?.counts.total == 12)
    }

    @Test("帳本的 cwd 清單只含現在還有訊息歸在那裡的")
    func workingDirectoriesFollowTheEntries() {
        var ledger = TokenLedger()
        ledger.add(Self.record("msg_a", "/demo/later", at: 2_000))
        ledger.add(Self.record("msg_a", "/demo/earlier", at: 1_000))
        ledger.add(Self.record("msg_b", nil))
        #expect(ledger.workingDirectories == ["/demo/earlier"])
    }
}
