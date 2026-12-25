import Testing
import Foundation
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// `--bench-refresh --with-completions` 打開的那條路。
///
/// 它要守兩件事：完成偵測**真的跑了**（否則量到的是「沒有這一段」的時間，
/// issue #26），而且**只有**完成偵測被打開 —— 通知不送、狀態檔與時間序列不寫。
@Suite("DataStore — bench 只打開完成偵測")
@MainActor
struct DataStoreBenchCompletionTests {

    /// 送出端的替身。`resolve` 在通知那一段**每一拍**都會被呼叫，
    /// 所以它是「通知那一段有沒有被打開」的即時證據，不必等合併視窗。
    final class SpyPresenter: NotificationPresenting {
        var presented = 0
        var resolved = 0
        func present(_ event: NotificationEvent) { presented += 1 }
        func resolve(stillWaiting: Set<String>) { resolved += 1 }
    }

    static let withDirectory = "00000000-0000-0000-0000-00000000aaaa"
    static let withoutDirectory = "00000000-0000-0000-0000-00000000bbbb"

    /// 假家目錄：兩個「活著」的 session（pid 用測試行程自己的），都在等人；
    /// 一個有 `<sessionId>/` 兄弟目錄，一個沒有。
    func home() throws -> URL {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("qm-bench-\(UUID().uuidString)")
        let sessions = root.appendingPathComponent(".claude/sessions")
        let slug = root.appendingPathComponent(".claude/projects/-tmp-fake")
        try fm.createDirectory(at: sessions, withIntermediateDirectories: true)
        try fm.createDirectory(at: slug.appendingPathComponent(Self.withDirectory),
                               withIntermediateDirectories: true)

        let pid = getpid()
        let started = try #require(ProcessLiveness.processStartTime(pid))
        let ms = Int(started.timeIntervalSince1970 * 1000)
        for (n, id) in [Self.withDirectory, Self.withoutDirectory].enumerated() {
            let entry = """
            {"pid":\(pid),"sessionId":"\(id)","cwd":"/tmp/fake","startedAt":\(ms),\
            "status":"waiting","waitingFor":"permission prompt"}
            """
            try Data(entry.utf8).write(to: sessions.appendingPathComponent("\(n).json"))
            try Data("{\"type\":\"user\",\"message\":{\"content\":\"hi\"}}\n".utf8)
                .write(to: slug.appendingPathComponent("\(id).jsonl"))
        }
        return root
    }

    @Test("預設（沒打開）不做完成偵測")
    func offByDefault() throws {
        let store = DataStore(home: try home())
        store.refresh()
        #expect(store.sessions.count == 2)
        #expect(store.completionScan == nil)
    }

    @Test("打開之後看兩份 transcript，其中沒有兄弟目錄的那一份要補讀")
    func scansAndBackfills() throws {
        let store = DataStore(home: try home())
        store.enableCompletionDetectionForBench()
        store.refresh()
        let scan = try #require(store.completionScan)
        #expect(scan.transcripts == 2)
        #expect(scan.backfilled.map(\.lastPathComponent) == ["\(Self.withoutDirectory).jsonl"])
    }

    @Test("打開完成偵測不會順便打開通知、狀態檔與時間序列")
    func nothingElseIsTurnedOn() throws {
        let h = try home()
        let store = DataStore(home: h)
        let spy = SpyPresenter()
        store.attach(presenter: spy)
        store.enableCompletionDetectionForBench()
        store.refresh()
        store.refresh()
        #expect(store.completionScan != nil)   // 正向對照：那一段真的跑了
        #expect(spy.presented == 0)
        #expect(spy.resolved == 0)
        for path in [NotifyState.relativePath, WatchLog.relativePath,
                     UsageHistory.relativePath] {
            #expect(!FileManager.default.fileExists(
                atPath: h.appendingPathComponent(path).path), "\(path) 不該被寫出來")
        }
    }
}
