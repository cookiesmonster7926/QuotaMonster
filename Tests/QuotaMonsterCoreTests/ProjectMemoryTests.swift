import Testing
import Foundation
@testable import QuotaMonsterCore

/// 記住 `cwd` 屬於哪個專案。路徑都是編的。
@Suite("ProjectMemory")
struct ProjectMemoryTests {

    typealias Disk = ProjectResolverTests.Disk

    static let home = "/demo/home"
    static let alpha = "/demo/home/work/alpha"
    static let lane = "/demo/home/trees/lane"

    /// 工作樹還在的磁碟。
    static func before(lane: String = lane) -> Disk {
        let disk = Disk()
        disk.repository(alpha)
        disk.worktree(lane, of: alpha, name: "lane")
        return disk
    }

    static func resolver(_ disk: Disk, _ remembered: [String: String] = [:]) -> ProjectResolver {
        ProjectResolver(home: home, fileSystem: disk.system, remembered: remembered)
    }

    /// 工作樹還在時確認到的記憶。
    static func memory(of cwds: [String], on disk: Disk) -> [String: String] {
        var resolver = resolver(disk)
        _ = resolver.grouping(of: cwds)
        return resolver.remembered
    }

    // MARK: - 解析

    @Test("工作樹刪掉後用記住的；主 repo 也不在了照用")
    func deletedPathUsesTheMemory() {
        let memory = Self.memory(of: [Self.lane, Self.lane + "/src"], on: Self.before())
        #expect(memory == [Self.lane: Self.alpha, Self.lane + "/src": Self.alpha])

        let onlyMain = Disk()
        onlyMain.repository(Self.alpha)
        for disk in [onlyMain, Disk()] {
            var resolver = Self.resolver(disk, memory)
            let project = resolver.project(for: Self.lane)
            let confirmed = resolver.isInGit(Self.lane + "/src")
            #expect(project.id == Self.alpha)
            #expect(project.name == "alpha")
            #expect(confirmed)
            #expect(resolver.remembered == memory)
        }
    }

    @Test("記住的比往上找到的別的 repo 優先")
    func memoryBeatsAnOuterRepository() {
        let lane = "/demo/home/work/outer/trees/lane"
        let memory = Self.memory(of: [lane], on: Self.before(lane: lane))
        let after = Disk()
        after.repository("/demo/home/work/outer")
        var resolver = Self.resolver(after, memory)
        #expect(resolver.project(for: lane).id == Self.alpha)
    }

    @Test("記住的結果不會再被併進上層或暫存類")
    func rememberedIsNotGathered() {
        let parent = "/demo/home/work/plain"
        let cwds = [parent, parent + "/lane", "/private/tmp/demo/lane"]
        let memory = [parent + "/lane": Self.alpha, "/private/tmp/demo/lane": Self.alpha]
        var resolver = Self.resolver(Disk(), memory)
        let grouping = resolver.grouping(of: cwds)
        #expect(cwds.map(grouping.id(of:)) == [parent, Self.alpha, Self.alpha])
    }

    @Test("路徑還在就以磁碟現況為準，並更新記憶")
    func existingPathFollowsTheDisk() {
        let disk = Disk()
        disk.repository("/demo/home/work/beta")
        disk.worktree(Self.lane, of: "/demo/home/work/beta", name: "lane")
        var resolver = Self.resolver(disk, [Self.lane: Self.alpha])
        let project = resolver.project(for: Self.lane)
        #expect(project.id == "/demo/home/work/beta")
        #expect(resolver.remembered == [Self.lane: "/demo/home/work/beta"])
    }

    @Test("路徑還在但 git 確認不了：這次照磁碟，確認過的那筆留著")
    func aLeftoverFolderDoesNotEraseTheMemory() {
        let leftover = Disk()
        leftover.directory(Self.lane)
        var resolver = Self.resolver(leftover, [Self.lane: Self.alpha])
        let project = resolver.project(for: Self.lane)
        #expect(project.id == Self.lane)
        #expect(resolver.remembered == [Self.lane: Self.alpha])
    }

    @Test(".git 檔讀不到：用記住的那筆，不蓋掉")
    func anUnreadableGitFileDoesNotEraseTheMemory() {
        let memory = Self.memory(of: [Self.lane, Self.lane + "/src"], on: Self.before())
        let disk = Self.before()
        disk.directory(Self.lane + "/src")
        disk.unreadable = [Self.lane + "/.git"]
        var resolver = Self.resolver(disk, memory)
        let grouping = resolver.grouping(of: [Self.lane, Self.lane + "/src"])
        #expect(grouping.id(of: Self.lane) == Self.alpha)
        #expect(grouping.id(of: Self.lane + "/src") == Self.alpha)
        #expect(resolver.remembered == memory)
    }

    @Test(".git 檔讀不到又沒記過：這次照舊算那一層自己，但不記")
    func anUnreadableGitFileIsNotRemembered() {
        let disk = Self.before()
        disk.unreadable = [Self.lane + "/.git"]
        var resolver = Self.resolver(disk)
        let project = resolver.project(for: Self.lane)
        let confirmed = resolver.isInGit(Self.lane)
        // 刪掉的工作樹：往前半段找，撞到的是同一個讀不到的檔。
        let inner = resolver.project(for: Self.lane + "/.claude/worktrees/gone")
        #expect(project.id == Self.lane)
        #expect(confirmed)
        #expect(inner.id == Self.lane)
        #expect(resolver.remembered.isEmpty)
    }

    @Test("讀得到但看不懂的 .git 檔：照舊以磁碟為準，連記憶一起更新")
    func aMeaninglessGitFileStillUpdatesTheMemory() {
        let disk = Disk()
        disk.file(Self.lane + "/.git", "")
        var resolver = Self.resolver(disk, [Self.lane: Self.alpha])
        #expect(resolver.project(for: Self.lane).id == Self.lane)
        #expect(resolver.remembered == [Self.lane: Self.lane])
    }

    @Test("退路的結果不存")
    func fallbacksAreNotRemembered() {
        let plain = "/demo/home/work/plain"
        let disk = Disk()
        disk.directory(plain + "/sub")
        disk.directory(Self.home)
        disk.directory("/private/tmp/demo/a")
        var resolver = Self.resolver(disk)
        _ = resolver.grouping(of: [
            plain, plain + "/sub", "/private/tmp/demo/a", Self.home, "demo/thing",
            "/demo/home/work/gone", "/demo/home/work/gone/.claude/worktrees/x",
        ])
        #expect(resolver.remembered.isEmpty)
    }

    @Test("同一個資料夾的不同寫法用同一筆記憶")
    func keysAreNormalised() {
        let memory = Self.memory(of: [Self.lane + "/"], on: Self.before())
        #expect(memory == [Self.lane: Self.alpha])
        var resolver = Self.resolver(Disk(), memory)
        #expect(resolver.project(for: Self.lane + "//.").id == Self.alpha)
    }

    // MARK: - 存檔

    final class Sandbox {
        let root: URL
        var projects: URL { root.appendingPathComponent("projects") }
        var store: URL { root.appendingPathComponent("store") }
        var file: URL { store.appendingPathComponent("projects.json") }

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("qm-memory-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        }

        func remove() { try? FileManager.default.removeItem(at: root) }

        func group(_ cwds: [String], _ disk: Disk, store: URL? = nil) -> ProjectMemory.Outcome {
            ProjectMemory.grouping(of: cwds, home: ProjectMemoryTests.home,
                                   store: store ?? self.store, projects: projects,
                                   fileSystem: disk.system)
        }

        func attribute(_ url: URL, _ key: FileAttributeKey) throws -> Int {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            return try #require(attributes[key] as? NSNumber).intValue
        }

        func names() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: store.path).sorted()
        }
    }

    @Test("存在帳本的資料夾、0700／0600；下一次工作樹沒了還是同一個專案")
    func survivesARestart() throws {
        let s = try Sandbox(); defer { s.remove() }
        let first = s.group([Self.lane], Self.before())
        #expect(first.grouping.id(of: Self.lane) == Self.alpha)
        #expect(first.failure == nil)
        #expect(first.setAside == nil)
        #expect(try s.attribute(s.store, .posixPermissions) == 0o700)
        #expect(try s.attribute(s.file, .posixPermissions) == 0o600)
        #expect(try s.names() == ["lock", "projects.json"])

        let later = s.group([Self.lane], Disk())
        #expect(later.grouping.id(of: Self.lane) == Self.alpha)
        #expect(later.failure == nil)
    }

    @Test("這次沒問到的 cwd 不會從記憶裡掉出去")
    func unaskedEntriesAreKept() throws {
        let s = try Sandbox(); defer { s.remove() }
        _ = s.group([Self.lane], Self.before())
        _ = s.group([Self.alpha], Self.before())
        let later = s.group([Self.lane, Self.alpha], Disk())
        #expect(later.grouping.id(of: Self.lane) == Self.alpha)
    }

    @Test("沒有變化就不重寫")
    func unchangedMemoryIsNotRewritten() throws {
        let s = try Sandbox(); defer { s.remove() }
        _ = s.group([Self.lane], Self.before())
        let inode = try s.attribute(s.file, .systemFileNumber)
        _ = s.group([Self.lane], Self.before())
        _ = s.group([Self.lane], Disk())
        #expect(try s.attribute(s.file, .systemFileNumber) == inode)
    }

    @Test("壞掉或版本較新的檔改名留著，不覆寫",
          arguments: [("garbage", "projects.json.corrupt"),
                      ("{\"version\":1,\"projects\":[1]}", "projects.json.corrupt"),
                      ("{\"version\":9,\"other\":true}", "projects.json.newer"),
                      ("{\"version\":2,\"projects\":{}}", "projects.json.newer")])
    func aBadFileIsKept(_ content: String, _ kept: String) throws {
        let s = try Sandbox(); defer { s.remove() }
        _ = s.group([Self.lane], Self.before())
        try Data(content.utf8).write(to: s.file)

        let outcome = s.group([Self.lane], Self.before())
        #expect(outcome.setAside == kept)
        #expect(outcome.failure == nil)
        #expect(outcome.grouping.id(of: Self.lane) == Self.alpha)
        #expect(try Data(contentsOf: s.store.appendingPathComponent(kept)) == Data(content.utf8))
        #expect(s.group([Self.lane], Disk()).grouping.id(of: Self.lane) == Self.alpha)
    }

    @Test("檔在但讀不到：不覆寫它，報表照出")
    func anUnreadableFileIsNotOverwritten() throws {
        let s = try Sandbox(); defer { s.remove() }
        _ = s.group([Self.lane], Self.before())
        let original = try Data(contentsOf: s.file)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: s.file.path)

        let outcome = s.group([Self.alpha], Self.before())
        #expect(outcome.failure != nil)
        #expect(outcome.grouping.id(of: Self.alpha) == Self.alpha)

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: s.file.path)
        #expect(try Data(contentsOf: s.file) == original)
    }

    @Test("寫不進去：這次的歸類照用記住的與磁碟的，舊檔不動")
    func aFailedWriteDoesNotTouchTheReport() throws {
        let s = try Sandbox(); defer { s.remove() }
        _ = s.group([Self.lane], Self.before())
        let original = try Data(contentsOf: s.file)
        // 暫存檔的位置是一個非空資料夾：寫入一定失敗。
        try FileManager.default.createDirectory(
            at: s.store.appendingPathComponent("projects.json.tmp/x"), withIntermediateDirectories: true)
        let disk = Disk()
        disk.repository("/demo/home/work/beta")

        let outcome = s.group([Self.lane, "/demo/home/work/beta/src"], disk)
        #expect(outcome.failure != nil)
        #expect(outcome.grouping.id(of: Self.lane) == Self.alpha)
        #expect(outcome.grouping.id(of: "/demo/home/work/beta/src") == "/demo/home/work/beta")
        #expect(try Data(contentsOf: s.file) == original)
    }

    @Test("存檔位置不准寫：照樣歸類，什麼都不寫")
    func aForbiddenStoreIsNotWritten() throws {
        let s = try Sandbox(); defer { s.remove() }
        let store = s.root.appendingPathComponent(".claude/memory")
        let outcome = s.group([Self.lane], Self.before(), store: store)
        #expect(outcome.failure == .forbiddenLocation)
        #expect(outcome.grouping.id(of: Self.lane) == Self.alpha)
        #expect(!FileManager.default.fileExists(atPath: store.path))
    }

    @Test("帳本更新正鎖著資料夾：記憶照讀，不寫")
    func readsTheMemoryWhileTheStoreIsBusy() throws {
        let s = try Sandbox(); defer { s.remove() }
        _ = s.group([Self.lane], Self.before())
        let original = try Data(contentsOf: s.file)
        let fd = open(s.store.appendingPathComponent("lock").path, O_RDWR)
        defer { close(fd) }
        #expect(flock(fd, LOCK_EX | LOCK_NB) == 0)

        let disk = Disk()
        disk.repository(Self.alpha)
        disk.repository("/demo/home/work/beta")
        let outcome = s.group([Self.lane, "/demo/home/work/beta"], disk)
        #expect(outcome.failure == .busy)
        #expect(outcome.grouping.id(of: Self.lane) == Self.alpha)
        #expect(try Data(contentsOf: s.file) == original)
    }

    @Test("多了這個檔，帳本更新仍把資料夾當自己的、收回 0700")
    func theFolderStaysOurs() async throws {
        let s = try Sandbox(); defer { s.remove() }
        _ = s.group([Self.lane], Self.before())
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: s.store.path)
        _ = try await TokenUsageUpdater.update(projects: s.projects, store: s.store)
        #expect(try s.attribute(s.store, .posixPermissions) == 0o700)
    }

    @Test("真的磁碟：.git 一時讀不到，projects.json 原本那筆不動")
    func realUnreadableGitFile() throws {
        let s = try Sandbox(); defer { s.remove() }
        let fm = FileManager.default
        let base = s.root.path
        let admin = base + "/alpha/.git/worktrees/lane"
        try fm.createDirectory(atPath: admin, withIntermediateDirectories: true)
        try fm.createDirectory(atPath: base + "/lane", withIntermediateDirectories: true)
        try "../..\n".write(toFile: admin + "/commondir", atomically: true, encoding: .utf8)
        try "gitdir: \(admin)\n".write(toFile: base + "/lane/.git", atomically: true, encoding: .utf8)
        let cwd = base + "/lane"
        func group() -> ProjectGrouping {
            ProjectMemory.grouping(of: [cwd], home: Self.home, store: s.store,
                                   projects: s.projects).grouping
        }
        #expect(group().id(of: cwd) == base + "/alpha")
        let saved = try Data(contentsOf: s.file)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: cwd + "/.git")
        #expect(group().id(of: cwd) == base + "/alpha")
        #expect(try Data(contentsOf: s.file) == saved)
    }

    @Test("真的磁碟：工作樹做完刪掉，歷史還在主 repo")
    func realWorktreeRemoval() throws {
        let s = try Sandbox(); defer { s.remove() }
        let fm = FileManager.default
        let base = s.root.path
        let admin = base + "/alpha/.git/worktrees/lane"
        try fm.createDirectory(atPath: admin, withIntermediateDirectories: true)
        try fm.createDirectory(atPath: base + "/lane/src", withIntermediateDirectories: true)
        try "../..\n".write(toFile: admin + "/commondir", atomically: true, encoding: .utf8)
        try "gitdir: \(admin)\n".write(toFile: base + "/lane/.git", atomically: true, encoding: .utf8)
        let cwd = base + "/lane/src"
        func group() -> ProjectGrouping {
            ProjectMemory.grouping(of: [cwd], home: Self.home, store: s.store,
                                   projects: s.projects).grouping
        }
        #expect(group().id(of: cwd) == base + "/alpha")
        try fm.removeItem(atPath: base + "/lane")
        try fm.removeItem(atPath: base + "/alpha")
        #expect(group().id(of: cwd) == base + "/alpha")
    }
}
