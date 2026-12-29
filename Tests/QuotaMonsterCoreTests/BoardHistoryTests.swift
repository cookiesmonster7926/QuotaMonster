import Testing
import Foundation
@testable import QuotaMonsterCore

@Suite("BoardHistory")
struct BoardHistoryTests {

    typealias F = BoardFixture
    let fm = FileManager.default

    func make() throws -> (BoardHistory, URL) {
        let h = BoardHistory(home: try F.temporaryHome())
        return (h, h.directory.appendingPathComponent("\(F.id).json"))
    }

    func stored(_ h: BoardHistory) -> BoardSession? { h.load().first }

    @Test("存進 QuotaMonster 自己的目錄，讀回來一樣")
    func roundTrip() throws {
        let home = try F.temporaryHome()
        let h = BoardHistory(home: home)
        #expect(h.directory.path == home.path + "/Library/Application Support/QuotaMonster/board-history")
        let s = F.session(tickets: [
            F.ticket("t1", ["endTime": F.nowMs, "description": String(repeating: "a ", count: 400)]),
            F.ticket("t2", ["calls": NSNull(), "model": NSNull()]),
        ])
        #expect(h.save(s) == .written(s))
        #expect(h.load() == [s])
        #expect(h.save(s) == .unchanged(s))
    }

    @Test("裡面有工單描述：資料夾與檔案只有自己能讀；原本比較寬的存下一次就收緊")
    func privateToTheUser() throws {
        func mode(_ url: URL) throws -> Int? {
            try fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        }
        let (h, file) = try make()
        _ = h.save(F.session(at: F.nowMs, tickets: [F.ticket("t", ["calls": 1])]))
        #expect(try mode(h.directory) == 0o700)
        #expect(try mode(file) == 0o600)
        try chmod(h.directory, 0o755)
        try chmod(file, 0o644)
        _ = h.save(F.session(at: F.nowMs + 1000, tickets: [F.ticket("t", ["calls": 2])]))
        #expect(try mode(h.directory) == 0o700)
        #expect(try mode(file) == 0o600)
    }

    @Test("舊紀錄裡有、新檔裡沒有的工單要留著；同 id 以 at 較大的為準")
    func keepsDroppedTickets() throws {
        let (h, _) = try make()
        _ = h.save(F.session(at: F.nowMs, tickets: [
            F.ticket("old", ["startTime": 1.0]),
            F.ticket("both", ["startTime": 2.0, "status": "running", "calls": 3]),
        ]))
        _ = h.save(F.session(at: F.nowMs + 1000, tickets: [
            F.ticket("both", ["startTime": 2.0, "status": "completed", "calls": 9]),
            F.ticket("new", ["startTime": 3.0]),
        ]))
        let s = try #require(stored(h))
        #expect(s.tickets.map(\.id) == ["old", "both", "new"])
        #expect(s.tickets[1].status == .completed)
        #expect(s.tickets[1].calls == 9)
        #expect(s.atMs == F.nowMs + 1000)
    }

    @Test("比較舊的那份不蓋掉比較新的")
    func olderSnapshotLoses() throws {
        let (h, _) = try make()
        _ = h.save(F.session(at: F.nowMs, tickets: [F.ticket("t", ["calls": 9])]))
        _ = h.save(F.session(at: F.nowMs - 1000, tickets: [F.ticket("t", ["calls": 3])]))
        #expect(stored(h)?.tickets.first?.calls == 9)
        #expect(stored(h)?.atMs == F.nowMs)
    }

    @Test("新檔不知道而舊紀錄知道的值保留舊的")
    func keepsKnownValues() throws {
        let (h, _) = try make()
        let end = F.nowMs - 100
        _ = h.save(F.session(at: F.nowMs, tickets: [F.ticket("t", ["endTime": end])]))
        _ = h.save(F.session(at: F.nowMs + 1000, tickets: [F.ticket(
            "t", ["calls": NSNull(), "tokens": NSNull(), "model": NSNull(), "unnamed": true,
                  "description": "沒有名字"])]))
        let t = try #require(stored(h)?.tickets.first)
        #expect(t.endMs == end)
        #expect(t.calls == 10)
        #expect(t.tokens == 1000)
        #expect(t.model == "sonnet")
        #expect(t.description == "工單 t")
        #expect(t.isUnnamed == false)
    }

    @Test("狀態又回到進行中：舊的結束時間拿掉")
    func runningAgainClearsEnd() throws {
        let (h, _) = try make()
        _ = h.save(F.session(at: F.nowMs, tickets: [F.ticket("t", ["endTime": F.nowMs])]))
        _ = h.save(F.session(at: F.nowMs + 1000, tickets: [F.ticket("t", ["status": "running"])]))
        let t = try #require(stored(h)?.tickets.first)
        #expect(t.status == .running)
        #expect(t.endMs == nil)
    }

    @Test("舊的結束時間早於新的開始時間就不沿用")
    func staleEndBeforeStartIsNotCarried() throws {
        let (h, _) = try make()
        _ = h.save(F.session(at: F.nowMs, tickets: [F.ticket("t", ["endTime": F.nowMs])]))
        let next = F.session(at: F.nowMs + 9000, tickets: [F.ticket(
            "t", ["startTime": F.nowMs + 5000])])
        // 看回傳給呼叫端的那一份：讀回磁碟時解析器會再擋一次，看不出合併有沒有做對
        #expect(h.save(next) == .written(next))
    }

    @Test("自己的紀錄不受看板 200 張上限限制")
    func historyIsNotCapped() throws {
        let (h, _) = try make()
        // 要三批：第三次存的時候，舊紀錄本身已經超過 200 張
        for batch in 0..<3 {
            _ = h.save(F.session(at: F.nowMs + Double(batch), tickets: (0..<150).map {
                F.ticket("b\(batch)-\($0)", ["startTime": Double(batch * 1000 + $0)])
            }))
        }
        #expect(stored(h)?.tickets.count == 450)
    }

    @Test("只有 at 變了（心跳）不寫；內容變了才寫")
    func unchangedContentIsNotRewritten() throws {
        let (h, url) = try make()
        _ = h.save(F.session(at: F.nowMs, tickets: [F.ticket("t")]))
        let marker = Date(timeIntervalSince1970: 1000)
        try fm.setAttributes([.modificationDate: marker], ofItemAtPath: url.path)
        let before = try Data(contentsOf: url)

        let beat = F.session(at: F.nowMs + 30_000, tickets: [F.ticket("t")])
        #expect(h.save(beat) == .unchanged(beat))
        #expect(try Data(contentsOf: url) == before)
        #expect(try fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date == marker)

        let changed = F.session(at: F.nowMs + 60_000, tickets: [F.ticket("t", ["calls": 11])])
        #expect(h.save(changed) == .written(changed))
        #expect(try Data(contentsOf: url) != before)
    }

    @Test("寫失敗：回報失敗、舊檔原封不動")
    func writeFailureKeepsOldFile() throws {
        let (h, url) = try make()
        _ = h.save(F.session(tickets: [F.ticket("t")]))
        let before = try Data(contentsOf: url)
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: h.directory.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: h.directory.path) }

        let next = F.session(at: F.nowMs + 1000, tickets: [F.ticket("t", ["calls": 11])])
        #expect(h.save(next) == .failed)
        #expect(try Data(contentsOf: url) == before)
    }

    @Test("舊紀錄壞掉：改名留著，再寫新的；第二次壞不蓋掉第一份")
    func brokenRecordIsSetAside() throws {
        let (h, url) = try make()
        let s = F.session(tickets: [F.ticket("t")])
        try F.write(Data("first".utf8), url.lastPathComponent, in: h.directory)
        #expect(h.save(s) == .written(s))
        try F.write(Data("second".utf8), url.lastPathComponent, in: h.directory)
        #expect(h.save(s) == .written(s))
        let kept = try F.names(h.directory).filter { $0 != url.lastPathComponent }.map {
            String(decoding: try Data(contentsOf: h.directory.appendingPathComponent($0)), as: UTF8.self)
        }
        #expect(Set(kept) == ["first", "second"])
        #expect(h.load() == [s])
    }

    @Test("舊紀錄只壞了一張工單也要留一份原樣，不可以默默少掉")
    func partlyBrokenRecordIsSetAside() throws {
        let (h, url) = try make()
        let original = F.file(tickets: [F.ticket("t"), F.ticket("x", ["status": "paused"])])
        try F.write(original, url.lastPathComponent, in: h.directory)
        _ = h.save(F.session(at: F.nowMs + 1000, tickets: [F.ticket("u")]))
        let kept = F.names(h.directory).filter { $0 != url.lastPathComponent }
        #expect(kept.count == 1)
        let name = try #require(kept.first)
        #expect(try Data(contentsOf: h.directory.appendingPathComponent(name)) == original)
        // 讀得懂的那幾張併進新紀錄
        #expect(Set(stored(h)?.tickets.map(\.id) ?? []) == ["t", "u"])
    }

    @Test("舊紀錄讀不到（不是不存在）：不覆蓋、回報失敗")
    func unreadableRecordIsNotOverwritten() throws {
        let (h, url) = try make()
        _ = h.save(F.session(tickets: [F.ticket("t")]))
        let before = try Data(contentsOf: url)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }

        #expect(h.save(F.session(at: F.nowMs + 1000, tickets: [F.ticket("u")])) == .failed)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        #expect(try Data(contentsOf: url) == before)
        #expect(F.names(h.directory) == [url.lastPathComponent])
    }

    @Test("session id 帶路徑 → 不寫任何東西")
    func rejectsPathyId() throws {
        let (h, _) = try make()
        var s = F.session(tickets: [F.ticket("t")])
        s.sessionId = "../escape"
        #expect(h.save(s) == .failed)
        #expect(!fm.fileExists(atPath: h.directory.deletingLastPathComponent()
            .appendingPathComponent("escape.json").path))
    }

    @Test("超過 180 天的刪掉，剛好 180 天留著")
    func retention() throws {
        let (h, _) = try make()
        let limit = 180.0 * 86_400 * 1000
        _ = h.save(F.session(F.id, at: F.nowMs - limit, tickets: [F.ticket("t")]))
        _ = h.save(F.session(F.other, at: F.nowMs - limit - 1000, tickets: [F.ticket("t")]))
        #expect(h.prune(now: F.now) == 1)
        #expect(F.names(h.directory) == ["\(F.id).json"])
    }

    @Test("刪除只碰檔名像 session id、讀得懂、而且是一般檔的")
    func pruneScope() throws {
        let (h, _) = try make()
        let ancient = F.file("old1", at: 1, tickets: [])
        try F.write(ancient, "old1.json", in: h.directory)
        // 要有一份新的，清理才會動手
        try F.write(F.file("new1", tickets: []), "new1.json", in: h.directory)
        try F.write(ancient, "old1.json.broken", in: h.directory)
        try F.write(ancient, "old1.bak", in: h.directory)
        try F.write(F.file("a.b", at: 1, tickets: []), "a.b.json", in: h.directory)
        try F.write(Data("garbage".utf8), "junk.json", in: h.directory)
        try fm.createDirectory(at: h.directory.appendingPathComponent("adir.json"),
                               withIntermediateDirectories: false)
        let outside = try F.temporaryHome().appendingPathComponent("target.json")
        try F.file("link1", at: 1, tickets: []).write(to: outside)
        try fm.createSymbolicLink(at: h.directory.appendingPathComponent("link1.json"),
                                  withDestinationURL: outside)
        #expect(h.prune(now: F.now) == 1)
        #expect(F.names(h.directory) == ["new1.json", "old1.json.broken", "old1.bak", "a.b.json",
                                         "junk.json", "adir.json", "link1.json"])
    }

    @Test("整個流程跑完，看板目錄的檔案清單與位元組都沒變")
    func boardDirectoryIsNeverTouched() throws {
        let home = try F.temporaryHome()
        let board = home.appendingPathComponent("Library/Application Support/ticket-board/sessions")
        try F.write(F.file(tickets: [F.ticket("t")]), "\(F.id).json", in: board)
        // 很舊的、壞的、寫到一半的：都不是 app 可以動的
        try F.write(F.file(F.other, at: 1, tickets: [F.ticket("t")]), "\(F.other).json", in: board)
        try F.write(Data("{".utf8), "broken1.json", in: board)
        try F.write(Data("{".utf8), "half.json.tmp", in: board)
        func snapshot() throws -> [String: Data] {
            var out: [String: Data] = [:]
            for n in F.names(board) {
                out[n] = try Data(contentsOf: board.appendingPathComponent(n))
            }
            return out
        }
        let before = try snapshot()

        let h = BoardHistory(home: home)
        // 要有一份不在看板上的近期紀錄，清理才會動手
        _ = h.save(F.session("00000000-0000-4000-8000-0000000000c3", tickets: [F.ticket("v")]))
        let first = h.sync(now: F.now)
        _ = h.sync(now: F.now.addingTimeInterval(400 * 86_400))

        #expect(try snapshot() == before)
        #expect(Set(first.sessions?.map(\.sessionId) ?? []) == [F.id, F.other])
        #expect(first.failedIds.isEmpty)
        // 流程真的有做事：很舊的那一筆在同一次 sync 就清掉了
        #expect(first.pruned == 1)
    }

    // ── 快取 ───────────────────────────────────────────────────

    private func chmod(_ url: URL, _ mode: Int) throws {
        try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
    }

    @Test("帶快取讀：沒變的檔不再打開；改寫、新增、刪掉都跟得上")
    func cachedLoadFollowsTheDisk() throws {
        let (h, url) = try make()
        var cache = BoardHistoryCache()
        _ = h.save(F.session(tickets: [F.ticket("t")]))
        #expect(h.load(cache: &cache) == h.load())

        // 權限只動 ctime：大小、mtime、inode 都沒變，真的去開就讀不到。
        try chmod(url, 0o000)
        #expect(h.load(cache: &cache).map(\.sessionId) == [F.id])
        #expect(h.load() == [])
        try chmod(url, 0o600)

        _ = h.save(F.session(at: F.nowMs + 1000, tickets: [F.ticket("t", ["calls": 11])]))
        _ = h.save(F.session(F.other, at: F.nowMs + 2000, tickets: [F.ticket("u")]))
        #expect(h.load(cache: &cache) == h.load())
        #expect(h.load(cache: &cache).map(\.sessionId) == [F.other, F.id])

        try fm.removeItem(at: url)
        #expect(h.load(cache: &cache).map(\.sessionId) == [F.other])
    }

    enum Change: CaseIterable { case size, modified, inode }

    @Test("大小、mtime、inode 任一個變了就重讀", arguments: Change.allCases)
    func anyOfTheThreeInvalidates(_ change: Change) throws {
        let (h, url) = try make()
        var cache = BoardHistoryCache()
        let stamp = Date(timeIntervalSince1970: 2_000_000)
        func put(_ data: Data, at date: Date) throws {
            // 就地改寫：inode 不變。
            if fm.fileExists(atPath: url.path) {
                let handle = try FileHandle(forWritingTo: url)
                try handle.truncate(atOffset: 0)
                try handle.write(contentsOf: data)
                try handle.close()
            } else {
                try F.write(data, url.lastPathComponent, in: h.directory)
            }
            try fm.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        }
        let first = F.file(tickets: [F.ticket("t", ["calls": 1])])
        var second = F.file(tickets: [F.ticket("t", ["calls": 2])])
        try put(first, at: stamp)
        #expect(h.load(cache: &cache).first?.tickets.first?.calls == 1)

        switch change {
        case .size:
            second.append(Data(" ".utf8))
            try put(second, at: stamp)
        case .modified:
            try put(second, at: stamp.addingTimeInterval(1))
        case .inode:
            let next = h.directory.appendingPathComponent("next")
            try second.write(to: next)
            try fm.setAttributes([.modificationDate: stamp], ofItemAtPath: next.path)
            #expect(Darwin.rename(next.path, url.path) == 0)
        }
        #expect(h.load(cache: &cache).first?.tickets.first?.calls == 2)
    }

    @Test("讀不到的檔不記成壞的：讀得到之後就出現")
    func anUnreadableFileIsRetried() throws {
        let (h, url) = try make()
        var cache = BoardHistoryCache()
        _ = h.save(F.session(tickets: [F.ticket("t")]))
        try chmod(url, 0o000)
        #expect(h.load(cache: &cache) == [])
        try chmod(url, 0o600)
        #expect(h.load(cache: &cache).map(\.sessionId) == [F.id])
    }

    @Test("帶快取同步：清理一天最多一次；時鐘往回撥不會因此停擺")
    func prunesAtMostOncePerDay() throws {
        let (h, _) = try make()
        var cache = BoardHistoryCache()
        let old = F.nowMs - 181 * 86_400 * 1000
        let ancient = h.directory.appendingPathComponent("\(F.other).json")
        func plant() throws {
            try F.write(F.file(F.other, at: old, tickets: []), ancient.lastPathComponent,
                        in: h.directory)
        }
        // 要有一份新的，清理才會動手
        _ = h.save(F.session(tickets: [F.ticket("t")]))
        try plant()
        #expect(h.sync(now: F.now, cache: &cache).pruned == 1)

        try plant()
        #expect(h.sync(now: F.now.addingTimeInterval(86_399), cache: &cache).pruned == 0)
        #expect(fm.fileExists(atPath: ancient.path))
        #expect(h.sync(now: F.now.addingTimeInterval(86_400), cache: &cache).pruned == 1)

        try plant()
        #expect(h.sync(now: F.now.addingTimeInterval(3600), cache: &cache).pruned == 1)
    }

    @Test("清掉的紀錄不會留在快取裡；不帶快取的同步每次都清")
    func pruneAndCacheAgree() throws {
        let (h, _) = try make()
        var cache = BoardHistoryCache()
        _ = h.save(F.session(tickets: [F.ticket("t")]))
        #expect(h.load(cache: &cache).count == 1)
        let later = F.now.addingTimeInterval(181 * 86_400)
        // 那一天另外有一份新的，清理才會動手
        _ = h.save(F.session(F.other, at: later.timeIntervalSince1970 * 1000,
                             tickets: [F.ticket("u")]))
        #expect(h.sync(now: later, cache: &cache).pruned == 1)
        #expect(h.load(cache: &cache).map(\.sessionId) == [F.other])

        _ = h.save(F.session(tickets: [F.ticket("t")]))
        #expect(h.sync(now: later).pruned == 1)
        _ = h.save(F.session(tickets: [F.ticket("t")]))
        #expect(h.sync(now: later).pruned == 1)
    }

    @Test("時鐘往前跳超過 180 天：一份都不刪")
    func aClockJumpErasesNothing() throws {
        let (h, _) = try make()
        _ = h.save(F.session(tickets: [F.ticket("t")]))
        _ = h.save(F.session(F.other, at: F.nowMs - 86_400_000, tickets: [F.ticket("u")]))
        let jumped = F.now.addingTimeInterval(181 * 86_400)
        #expect(h.prune(now: jumped) == 0)
        #expect(h.sync(now: jumped).pruned == 0)
        #expect(F.names(h.directory).count == 2)
        // 最新的那一份剛好 180 天：照常清掉更舊的
        #expect(h.prune(now: F.now.addingTimeInterval(180 * 86_400)) == 1)
        #expect(F.names(h.directory) == ["\(F.id).json"])
    }

    @Test("時鐘跳掉時看板上有 session 開著：它的時刻也跳了，不算數")
    func aLiveSessionDoesNotVouchForTheClock() throws {
        let home = try F.temporaryHome()
        let h = BoardHistory(home: home)
        _ = h.save(F.session(tickets: [F.ticket("t")]))
        let jumped = F.now.addingTimeInterval(400 * 86_400)
        try F.write(F.file(F.other, at: jumped.timeIntervalSince1970 * 1000,
                           tickets: [F.ticket("u")]),
                    "\(F.other).json",
                    in: home.appendingPathComponent(BoardShareReader.relativeDirectory))
        let synced = h.sync(now: jumped)
        #expect(synced.sessions?.map(\.sessionId) == [F.other])
        #expect(synced.pruned == 0)
        #expect(F.names(h.directory).contains("\(F.id).json"))
    }

    @Test("時鐘跳掉那次算清理過了：一天內不再整份讀")
    func aSkippedPruneStillCounts() throws {
        let (h, _) = try make()
        var cache = BoardHistoryCache()
        _ = h.save(F.session(tickets: [F.ticket("t")]))
        let jumped = F.now.addingTimeInterval(400 * 86_400)
        #expect(h.sync(now: jumped, cache: &cache).pruned == 0)
        // 之後有了新的紀錄，也要等滿一天
        _ = h.save(F.session(F.other, at: jumped.timeIntervalSince1970 * 1000,
                             tickets: [F.ticket("u")]))
        #expect(h.sync(now: jumped.addingTimeInterval(60), cache: &cache).pruned == 0)
        #expect(h.sync(now: jumped.addingTimeInterval(86_400), cache: &cache).pruned == 1)
    }

    @Test("帶快取同步不留解析結果；丟掉解析結果後清理時間還在")
    func syncKeepsNothingParsed() throws {
        let (h, _) = try make()
        var cache = BoardHistoryCache()
        _ = h.save(F.session(tickets: [F.ticket("t")]))
        _ = h.sync(now: F.now, cache: &cache)
        #expect(cache.fileCount == 0)

        #expect(h.load(cache: &cache).count == 1)
        #expect(cache.fileCount == 1)
        cache.dropFiles()
        #expect(cache.fileCount == 0)
        #expect(cache.prunedAt == F.now)
    }

    @Test("寫不進去的那一份：回傳的仍併著之前記下的工單")
    func aFailedSaveStillCarriesHistory() throws {
        let home = try F.temporaryHome()
        let h = BoardHistory(home: home)
        let board = home.appendingPathComponent(BoardShareReader.relativeDirectory)
        _ = h.save(F.session(at: F.nowMs - 1000, tickets: [F.ticket("old", ["startTime": 1.0])]))
        try F.write(F.file(tickets: [F.ticket("new")]), "\(F.id).json", in: board)
        try chmod(h.directory, 0o500)
        defer { try? chmod(h.directory, 0o700) }

        let result = h.sync(now: F.now)
        #expect(result.failedIds == [F.id])
        #expect(result.sessions?.first?.tickets.map(\.id) == ["old", "new"])
    }

    @Test("看板目錄不存在：sessions 是 nil（不知道），不建立它")
    func noBoard() throws {
        let home = try F.temporaryHome()
        let h = BoardHistory(home: home)
        #expect(h.sync(now: F.now).sessions == nil)
        #expect(!fm.fileExists(atPath: home.appendingPathComponent(
            "Library/Application Support/ticket-board").path))
    }
}
