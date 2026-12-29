import Testing
import Foundation
@testable import QuotaMonsterCore

/// 一棵假的 `projects/`。名稱全部是編的。
struct FakeProjects {
    let root: URL
    let fm = FileManager.default

    init(slugs: Int = 0) throws {
        root = fm.temporaryDirectory.appendingPathComponent("qm-locator-\(UUID().uuidString)",
                                                            isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        for i in 0..<slugs { try makeSlug(Self.slug(i)) }
    }

    static func slug(_ i: Int) -> String { String(format: "-tmp-proj-%03d", i) }
    /// 編的 sessionId：第 n 個。
    static func id(_ n: Int) -> String { String(format: "%08d-1111-4111-8111-aaaaaaaaaaaa", n) }

    func path(_ relative: String) -> String { root.path + "/" + relative }

    func makeSlug(_ slug: String) throws {
        try fm.createDirectory(atPath: path(slug), withIntermediateDirectories: true)
    }
    func put(_ relative: String, _ text: String = "{}\n", modified: Date? = nil) throws {
        let full = path(relative)
        try fm.createDirectory(atPath: (full as NSString).deletingLastPathComponent,
                               withIntermediateDirectories: true)
        try Data(text.utf8).write(to: URL(fileURLWithPath: full))
        if let modified { try stamp(relative, modified) }
    }
    func stamp(_ relative: String, _ date: Date) throws {
        try fm.setAttributes([.modificationDate: date], ofItemAtPath: path(relative))
    }
    func transcript(_ slug: String, _ id: String, modified: Date? = nil) throws {
        try put("\(slug)/\(id).jsonl", modified: modified)
    }
    func sessionDir(_ slug: String, _ id: String) throws {
        try fm.createDirectory(atPath: path("\(slug)/\(id)"), withIntermediateDirectories: true)
    }
    func remove(_ relative: String) throws { try fm.removeItem(atPath: path(relative)) }
    func destroy() { try? fm.removeItem(at: root) }
}

@Suite("SessionLocator — 跨拍記住位置")
struct SessionLocatorTests {

    /// 120 個專案資料夾；第 0 號有兄弟目錄、第 1 號沒有、2–5 號整個找不到。
    func world() throws -> FakeProjects {
        let p = try FakeProjects(slugs: 120)
        try p.transcript(FakeProjects.slug(7), FakeProjects.id(0))
        try p.sessionDir(FakeProjects.slug(7), FakeProjects.id(0))
        try p.transcript(FakeProjects.slug(33), FakeProjects.id(1))
        return p
    }

    func ask(_ locator: inout SessionLocator, _ ids: [Int], _ p: FakeProjects) {
        for n in ids {
            _ = locator.locate(sessionId: FakeProjects.id(n), projectsRoot: p.root)
            _ = locator.transcript(sessionId: FakeProjects.id(n), projectsRoot: p.root)
        }
    }

    @Test("第二拍只列一次根目錄，查檔案的次數只跟找得到的 session 有關")
    func theSecondTickDoesNotRescan() throws {
        let p = try world()
        defer { p.destroy() }
        var locator = SessionLocator()
        locator.beginTick()
        ask(&locator, Array(0...5), p)
        #expect(locator.listings == 121, "第一拍：根目錄＋120 個專案資料夾各一次")

        let (listings, probes, stamps) = (locator.listings, locator.probes, locator.stamps)
        locator.beginTick()
        ask(&locator, Array(0...5), p)
        #expect(locator.listings - listings == 1)
        #expect(locator.stamps - stamps == 120, "每個專案資料夾一拍只看一次 mtime，跟幾個 session 無關")
        // 第 0 號：locate 查目錄＋transcript，transcript() 查 transcript＋目錄。
        // 第 1 號：只有 transcript() 查一次 transcript。找不到的四個：零次。
        #expect(locator.probes - probes == 5)
    }

    @Test("找不到的 session 不為自己查任何檔案")
    func missingSessionsCostNothing() throws {
        let p = try world()
        defer { p.destroy() }
        var locator = SessionLocator()
        locator.beginTick()
        ask(&locator, [2, 3, 4, 5], p)
        locator.beginTick()
        ask(&locator, [2, 3, 4, 5], p)
        #expect(locator.probes == 0)
        #expect(locator.listings == 122)
    }

    @Test("新出現的紀錄檔下一拍就找到，而且只重列有變的那個資料夾")
    func aNewTranscriptIsFoundOnTheNextTick() throws {
        let p = try world()
        defer { p.destroy() }
        var locator = SessionLocator()
        let id = FakeProjects.id(2)
        locator.beginTick()
        #expect(locator.transcript(sessionId: id, projectsRoot: p.root) == nil)

        try p.transcript(FakeProjects.slug(90), id)
        let before = locator.listings
        locator.beginTick()
        #expect(locator.transcript(sessionId: id, projectsRoot: p.root)?.path
                == p.path("\(FakeProjects.slug(90))/\(id).jsonl"))
        #expect(locator.listings - before == 2)
    }

    @Test("記住的位置不見了就重找到新的那個")
    func aMovedSessionIsFoundAgain() throws {
        let p = try world()
        defer { p.destroy() }
        var locator = SessionLocator()
        let id = FakeProjects.id(0)
        locator.beginTick()
        #expect(locator.locate(sessionId: id, projectsRoot: p.root) != nil)

        try p.remove("\(FakeProjects.slug(7))/\(id)")
        try p.remove("\(FakeProjects.slug(7))/\(id).jsonl")
        locator.beginTick()
        #expect(locator.locate(sessionId: id, projectsRoot: p.root) == nil)
        #expect(locator.transcript(sessionId: id, projectsRoot: p.root) == nil)

        try p.transcript(FakeProjects.slug(8), id)
        try p.sessionDir(FakeProjects.slug(8), id)
        locator.beginTick()
        #expect(locator.locate(sessionId: id, projectsRoot: p.root)?.sessionDirectory.path
                == p.path("\(FakeProjects.slug(8))/\(id)"))
    }

    @Test("原本沒有兄弟目錄，別處長出有目錄的那一份就換過去")
    func aSiblingDirectoryGrowingLaterWins() throws {
        let p = try FakeProjects(slugs: 4)
        defer { p.destroy() }
        let id = FakeProjects.id(9)
        let old = Date(timeIntervalSinceNow: -5000), new = Date(timeIntervalSinceNow: -100)
        try p.transcript(FakeProjects.slug(0), id, modified: old)
        try p.transcript(FakeProjects.slug(1), id, modified: new)
        var locator = SessionLocator()
        locator.beginTick()
        #expect(locator.transcript(sessionId: id, projectsRoot: p.root)?.path
                == p.path("\(FakeProjects.slug(1))/\(id).jsonl"))

        try p.sessionDir(FakeProjects.slug(0), id)
        locator.beginTick()
        #expect(locator.transcript(sessionId: id, projectsRoot: p.root)?.path
                == p.path("\(FakeProjects.slug(0))/\(id).jsonl"))
    }

    @Test("大小寫不分的檔案系統上，結果跟舊寫法一樣")
    func caseDiffersBetweenIdAndFileName() throws {
        let lower = "abcdef00-1111-4111-8111-aaaaaaaaaaaa"
        let upper = lower.uppercased()
        // 檔名小寫、id 大寫，以及反過來。
        for (onDisk, asked) in [(lower, upper), (upper, lower)] {
            let p = try FakeProjects(slugs: 3)
            defer { p.destroy() }
            try p.transcript(FakeProjects.slug(2), onDisk)
            try p.sessionDir(FakeProjects.slug(2), onDisk)
            var locator = SessionLocator()
            locator.beginTick()
            let plain = SessionDirectoryResolver()
            #expect(locator.locate(sessionId: asked, projectsRoot: p.root)
                    == plain.locate(sessionId: asked, projectsRoot: p.root))
            #expect(locator.transcript(sessionId: asked, projectsRoot: p.root)
                    == plain.transcript(sessionId: asked, projectsRoot: p.root))
        }
    }

    @Test("列不出來但進得去的專案資料夾照樣找得到")
    func anUnlistableSlugIsStillProbed() throws {
        let p = try FakeProjects(slugs: 3)
        let slug = FakeProjects.slug(1)
        defer {
            try? p.fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: p.path(slug))
            p.destroy()
        }
        let id = FakeProjects.id(0)
        try p.transcript(slug, id)
        try p.sessionDir(slug, id)
        try p.fm.setAttributes([.posixPermissions: 0o311], ofItemAtPath: p.path(slug))
        var locator = SessionLocator()
        locator.beginTick()
        #expect(locator.locate(sessionId: id, projectsRoot: p.root) != nil)
        #expect(locator.transcript(sessionId: id, projectsRoot: p.root) != nil)
    }

    @Test("根目錄還不存在時回 nil，之後出現就找得到；換根目錄不沿用舊清單")
    func missingThenAppearingRootAndRootChange() throws {
        let p = try FakeProjects()
        p.destroy()
        defer { p.destroy() }
        let id = FakeProjects.id(0)
        var locator = SessionLocator()
        locator.beginTick()
        #expect(locator.transcript(sessionId: id, projectsRoot: p.root) == nil)
        try p.transcript(FakeProjects.slug(0), id)
        locator.beginTick()
        #expect(locator.transcript(sessionId: id, projectsRoot: p.root) != nil)

        let other = try FakeProjects(slugs: 1)
        defer { other.destroy() }
        #expect(locator.transcript(sessionId: id, projectsRoot: other.root) == nil)
    }

    @Test("長得不像 sessionId 的字串一個檔案都不查")
    func hostileIdsAreRejected() throws {
        let p = try FakeProjects(slugs: 1)
        defer { p.destroy() }
        var locator = SessionLocator()
        locator.beginTick()
        for hostile in ["../../etc", "a/b", "..", ""] {
            #expect(locator.locate(sessionId: hostile, projectsRoot: p.root) == nil)
            #expect(locator.transcript(sessionId: hostile, projectsRoot: p.root) == nil)
        }
        #expect(locator.listings == 0 && locator.probes == 0)
    }

    @Test("SessionPaths 的目錄明講是目錄 —— 不在磁碟上也一樣")
    func directoriesAreDeclaredAsDirectories() {
        let base = URL(fileURLWithPath: "/tmp/qm-nope-\(UUID().uuidString)/s", isDirectory: true)
        let paths = SessionPaths(transcript: base.appendingPathComponent("t.jsonl", isDirectory: false),
                                 sessionDirectory: base)
        #expect(paths.subagents.hasDirectoryPath)
        #expect(paths.workflowRuns.hasDirectoryPath)
    }
}
