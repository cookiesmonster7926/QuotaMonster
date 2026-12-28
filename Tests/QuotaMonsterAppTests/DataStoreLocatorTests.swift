import Testing
import Foundation
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// `SessionLocator` 有沒有真的接到 `DataStore.refresh()` 上：少了每拍的 `beginTick()`，
/// 型別自己的測試全綠，而 app 永遠看不到新出現的紀錄檔。
@Suite("DataStore — 跨拍的 session 查找器，接線")
@MainActor
struct DataStoreLocatorTests {

    @Test("第二拍找得到剛出現的 session 目錄，之後的拍不再重列專案資料夾")
    func refreshBeginsATickAndReusesTheListing() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("qm-locate-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: home) }
        let id = "cccccccc-1111-4111-8111-cccccccccccc"
        let projects = home.appendingPathComponent(".claude/projects")
        for i in 0..<10 {
            try fm.createDirectory(at: projects.appendingPathComponent("-tmp-proj-\(i)"),
                                   withIntermediateDirectories: true)
        }
        // 活著的 session：就是測試自己這個行程。
        let pid = getpid()
        let started = try #require(ProcessLiveness.processStartTime(pid))
        let sessions = home.appendingPathComponent(".claude/sessions")
        try fm.createDirectory(at: sessions, withIntermediateDirectories: true)
        try Data("""
        {"pid":\(pid),"sessionId":"\(id)","cwd":"/tmp/fake-work","status":"busy",
         "startedAt":\(Int(started.timeIntervalSince1970 * 1000))}
        """.utf8).write(to: sessions.appendingPathComponent("\(pid).json"))

        let store = DataStore(home: home)
        store.refresh()
        #expect(store.sessions.count == 1)          // 前提：session 看得到
        #expect(store.trees[id] == nil)

        let slug = projects.appendingPathComponent("-tmp-proj-4")
        let subagents = slug.appendingPathComponent("\(id)/subagents")
        try fm.createDirectory(at: subagents, withIntermediateDirectories: true)
        try Data("{}\n".utf8).write(to: slug.appendingPathComponent("\(id).jsonl"))
        try Data(#"{"agentType":"general-purpose","description":"fake","spawnDepth":1}"#.utf8)
            .write(to: subagents.appendingPathComponent("agent-k1.meta.json"))
        try Data("{}\n".utf8).write(to: subagents.appendingPathComponent("agent-k1.jsonl"))

        store.refresh()
        #expect(store.trees[id]?.agents.map(\.meta.agentId) == ["k1"])

        let before = store.resolver.listings
        store.refresh()
        #expect(store.resolver.listings - before == 1)
        #expect(store.trees[id]?.agents.count == 1)
    }
}
