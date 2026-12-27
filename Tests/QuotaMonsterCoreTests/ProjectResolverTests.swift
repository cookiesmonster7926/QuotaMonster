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
                    return files[path]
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
}
