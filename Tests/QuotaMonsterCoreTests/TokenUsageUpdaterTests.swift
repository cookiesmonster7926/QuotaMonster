import Testing
import Foundation
@testable import QuotaMonsterCore

/// 掃紀錄檔 → 帳本 → 存檔。所有資料都是編的。
@Suite("TokenUsageUpdater")
struct TokenUsageUpdaterTests {

    /// 一次測試用的暫存區：`projects/` 放紀錄檔，`store/` 放帳本。
    struct Sandbox {
        let root: URL
        var projects: URL { root.appendingPathComponent("projects") }
        var store: URL { root.appendingPathComponent("store") }
        var ledgerFile: URL { store.appendingPathComponent("ledger.tsv") }
        var progressFile: URL { store.appendingPathComponent("progress.json") }

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("qm-tokens-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        }

        func url(_ path: String) -> URL { projects.appendingPathComponent(path) }

        @discardableResult
        func write(_ path: String, _ text: String) throws -> URL {
            let u = url(path)
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            // 不用 atomically：保留 inode，才分得出「就地改」與「換檔」。
            if FileManager.default.fileExists(atPath: u.path) {
                let h = try FileHandle(forWritingTo: u)
                try h.truncate(atOffset: 0)
                try h.write(contentsOf: Data(text.utf8))
                try h.close()
            } else {
                try Data(text.utf8).write(to: u)
            }
            return u
        }

        func append(_ path: String, _ text: String) throws {
            try Self.append(to: url(path), text)
        }

        static func append(to url: URL, _ text: String) throws {
            let h = try FileHandle(forWritingTo: url)
            try h.seekToEnd()
            try h.write(contentsOf: Data(text.utf8))
            try h.close()
        }

        func update(chunkSize: Int = 1 << 20,
                    isCancelled: @escaping @Sendable () -> Bool = { false }) async throws -> TokenUpdate {
            try await TokenUsageUpdater.update(projects: projects, store: store,
                                               chunkSize: chunkSize, isCancelled: isCancelled)
        }

        func storeNames() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: store.path).sorted()
        }

        func ledgerLines() throws -> Int {
            try String(contentsOf: ledgerFile, encoding: .utf8).split(separator: "\n").count
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    /// 紀錄檔的一行（含換行）。
    static func line(_ id: String, out: Int = 1, input: Int = 0, at second: Int = 0,
                     cwd: String = "/tmp/demo/alpha", pad: String = "") -> String {
        let escaped = cwd.replacingOccurrences(of: "\t", with: "\\t")
            .replacingOccurrences(of: "\n", with: "\\n")
        let time = String(format: "2030-01-02T03:04:%02dZ", second)
        return """
        {"type":"assistant","pad":"\(pad)","timestamp":"\(time)","cwd":"\(escaped)",\
        "requestId":"req_\(id)","message":{"id":"msg_\(id)","model":"claude-opus-demo",\
        "content":"SECRET-CONTENT","usage":{"input_tokens":\(input),"output_tokens":\(out)}}}

        """
    }

    /// 帳本 → `訊息 id: output`。
    static func outputs(_ ledger: TokenLedger) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: ledger.records().map { ($0.messageID, $0.counts.output) })
    }

    // MARK: - 掃描

    @Test("遞迴找 .jsonl；路徑含 subagents 這一段的是 subagent；其他副檔名不讀")
    func findsFilesAndMarksSubagents() async throws {
        let s = try Sandbox(); defer { s.remove() }
        try s.write("p/a.jsonl", Self.line("main"))
        try s.write("p/x/subagents/agent-1.jsonl", Self.line("sub"))
        try s.write("p/x/subagents/workflows/w/agent-2.jsonl", Self.line("deep"))
        try s.write("p/my-subagents/b.jsonl", Self.line("notsub"))
        try s.write("p/notes.txt", Self.line("txt"))

        let u = try await s.update()
        let sub = Dictionary(uniqueKeysWithValues: u.ledger.records().map { ($0.messageID, $0.isSubagent) })
        #expect(sub == ["msg_main": false, "msg_sub": true, "msg_deep": true, "msg_notsub": false])
        #expect(u.stats.filesFound == 4)
        #expect(u.stats.filesRead == 4)
        #expect(u.stats.records == 4)
    }

    @Test("資料夾本身是符號連結也掃得到；根目錄自己叫 subagents 不算")
    func followsASymlinkedRoot() async throws {
        let s = try Sandbox(); defer { s.remove() }
        try s.write("p/a.jsonl", Self.line("a"))
        let real = s.root.appendingPathComponent("subagents")
        try FileManager.default.moveItem(at: s.projects, to: real)
        try FileManager.default.createSymbolicLink(at: s.projects, withDestinationURL: real)

        let u = try await s.update()
        #expect(Self.outputs(u.ledger) == ["msg_a": 1])
        #expect(u.ledger.records().first?.isSubagent == false)
    }

    @Test("讀不到的檔跳過並計數，其他照讀")
    func countsUnreadableFiles() async throws {
        let s = try Sandbox(); defer { s.remove() }
        try s.write("p/a.jsonl", Self.line("a"))
        let locked = try s.write("p/b.jsonl", Self.line("b"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)

        let u = try await s.update()
        #expect(u.stats.filesUnreadable == 1)
        #expect(Self.outputs(u.ledger) == ["msg_a": 1])

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: locked.path)
        let again = try await s.update()
        #expect(Self.outputs(again.ledger) == ["msg_a": 1, "msg_b": 1])
    }

    @Test("不計的行分原因累計")
    func countsSkipReasons() async throws {
        let s = try Sandbox(); defer { s.remove() }
        try s.write("p/a.jsonl", "{\"type\":\"user\"}\n{\"usage\" broken\n" + Self.line("a"))
        let u = try await s.update()
        #expect(u.stats.skipped == [.notUsage: 1, .malformed: 1])
    }

    // MARK: - 增量讀

    @Test("只讀新增的部分")
    func readsOnlyWhatWasAppended() async throws {
        let s = try Sandbox(); defer { s.remove() }
        try s.write("p/a.jsonl", Self.line("a"))
        _ = try await s.update()
        let added = Self.line("b", out: 2)
        try s.append("p/a.jsonl", added)

        let u = try await s.update()
        #expect(u.stats.bytesRead == added.utf8.count)
        #expect(u.stats.filesRewritten == 0)
        #expect(Self.outputs(u.ledger) == ["msg_a": 1, "msg_b": 2])
    }

    @Test("最後半行留到下次，寫完之後算一次")
    func leavesAHalfLineForLater() async throws {
        let s = try Sandbox(); defer { s.remove() }
        let second = Self.line("b", out: 2)
        let half = String(second.dropLast(20))
        try s.write("p/a.jsonl", Self.line("a") + half)

        let first = try await s.update()
        #expect(Self.outputs(first.ledger) == ["msg_a": 1])
        #expect(first.stats.skipped[.malformed] == nil)

        try s.append("p/a.jsonl", String(second.suffix(20)))
        let u = try await s.update()
        #expect(Self.outputs(u.ledger) == ["msg_a": 1, "msg_b": 2])
    }

    @Test("沒換行的最後一行即使是完整的 JSON 也先不算")
    func aLineWithoutANewlineIsNotComplete() async throws {
        let s = try Sandbox(); defer { s.remove() }
        try s.write("p/a.jsonl", String(Self.line("a").dropLast()))
        let u = try await s.update()
        #expect(u.ledger.count == 0)
    }

    @Test("一行跨好幾個讀取區塊")
    func linesLongerThanAChunk() async throws {
        let s = try Sandbox(); defer { s.remove() }
        let text = Self.line("a") + Self.line("b", out: 2) + Self.line("c", out: 3)
        try s.write("p/a.jsonl", text)
        for chunk in [1, 7, 64, text.utf8.count] {
            try? FileManager.default.removeItem(at: s.store)
            let u = try await s.update(chunkSize: chunk)
            #expect(Self.outputs(u.ledger) == ["msg_a": 1, "msg_b": 2, "msg_c": 3])
            #expect(u.stats.bytesRead == text.utf8.count)
        }
    }

    /// `line` 拿到的是緩衝本身，不是複本：解出來的字串在緩衝還掉之後要照樣讀得到。
    @Test("比緩衝長很多的行：緩衝長大後內容完整，紀錄不指著緩衝", arguments: [64, 1 << 18])
    func stringsOutliveTheReadBuffer(_ chunkSize: Int) async throws {
        let s = try Sandbox(); defer { s.remove() }
        let long = "/tmp/demo/" + String(repeating: "長", count: 100_000)
        let other = "/tmp/demo/" + String(repeating: "b", count: 700_000)
        try s.write("p/a.jsonl", Self.line("a", cwd: long) + Self.line("b", out: 2, cwd: other))
        try s.write("p/b.jsonl", Self.line("c", out: 3))
        let u = try await s.update(chunkSize: chunkSize)
        let cwds = Dictionary(uniqueKeysWithValues: u.ledger.records().map { ($0.messageID, $0.cwd) })
        #expect(cwds == ["msg_a": long, "msg_b": other, "msg_c": "/tmp/demo/alpha"])
        // 再載一次：帳本的行比讀帳本的區塊長。
        let again = try await s.update(chunkSize: chunkSize)
        #expect(TokenLedgerTests.sorted(again.ledger) == TokenLedgerTests.sorted(u.ledger))
        #expect(again.stats.setAside == [])
    }

    @Test("整輪共用緩衝：上一個檔的殘行不接到下一個檔前面", arguments: [16, 4096, 1 << 18])
    func aHalfLineDoesNotLeakIntoTheNextFile(_ chunkSize: Int) async throws {
        let s = try Sandbox(); defer { s.remove() }
        try s.write("p/a.jsonl", Self.line("a") + String(Self.line("half").dropLast(20)))
        try s.write("p/b.jsonl", Self.line("b", out: 2))
        let u = try await s.update(chunkSize: chunkSize)
        #expect(Self.outputs(u.ledger) == ["msg_a": 1, "msg_b": 2])
        #expect(u.stats.skipped[.malformed] == nil)
    }

    @Test("整輪共用緩衝：短的檔不讀到上一個檔留在緩衝裡的東西")
    func aShortFileDoesNotSeeStaleBytes() async throws {
        let s = try Sandbox(); defer { s.remove() }
        try s.write("p/a.jsonl", Self.line("a") + Self.line("c", out: 3) + Self.line("d", out: 4))
        try s.write("p/b.jsonl", "{\"usage\"")
        let u = try await s.update()
        #expect(u.stats.records == 3)
        #expect(u.stats.skipped == [:])
    }

    @Test("大小與 inode 都沒變的檔不開檔")
    func unchangedFilesAreNotOpened() async throws {
        let s = try Sandbox(); defer { s.remove() }
        let file = try s.write("p/a.jsonl", Self.line("a"))
        _ = try await s.update()
        // 開不了的檔：真的去開就會算成讀不到。
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)

        let u = try await s.update()
        #expect(u.stats.filesUnchanged == 1)
        #expect(u.stats.filesUnreadable == 0)
        #expect(u.stats.filesRead == 0)
    }

    @Test("換了 inode（開頭沒變、變長）→ 從頭讀")
    func aReplacedFileIsReadFromTheStart() async throws {
        let s = try Sandbox(); defer { s.remove() }
        // 第一行超過指紋長度：開頭一樣，只有 inode 看得出換了檔。
        let head = Self.line("head", pad: String(repeating: "x", count: 400))
        let file = try s.write("p/a.jsonl", head + Self.line("old"))
        _ = try await s.update()

        let next = s.root.appendingPathComponent("next")
        try Data((head + Self.line("new") + Self.line("more")).utf8).write(to: next)
        _ = try FileManager.default.replaceItemAt(file, withItemAt: next)

        let u = try await s.update()
        #expect(u.stats.filesRewritten == 1)
        #expect(Set(Self.outputs(u.ledger).keys) == ["msg_head", "msg_old", "msg_new", "msg_more"])
    }

    @Test("變短 → 從頭讀")
    func aShorterFileIsReadFromTheStart() async throws {
        let s = try Sandbox(); defer { s.remove() }
        let head = Self.line("head", pad: String(repeating: "x", count: 400))
        try s.write("p/a.jsonl", head + Self.line("old") + Self.line("old2"))
        _ = try await s.update()
        try s.write("p/a.jsonl", head + Self.line("new"))

        let u = try await s.update()
        #expect(u.stats.filesRewritten == 1)
        #expect(Self.outputs(u.ledger)["msg_new"] == 1)
    }

    @Test("截短後又長得更長、開頭一樣：上次讀到的地方不是行尾 → 從頭讀")
    func aTruncatedThenRegrownFileIsReadFromTheStart() async throws {
        let s = try Sandbox(); defer { s.remove() }
        let head = Self.line("head", pad: String(repeating: "x", count: 400))
        try s.write("p/a.jsonl", head + Self.line("old"))
        _ = try await s.update()
        // 同一個 inode、比原本長；原本的結尾落在 `new` 那一行中間。
        try s.write("p/a.jsonl", head + Self.line("new", pad: String(repeating: "y", count: 300))
                    + Self.line("more"))

        let u = try await s.update()
        #expect(u.stats.filesRewritten == 1)
        #expect(Set(Self.outputs(u.ledger).keys) == ["msg_head", "msg_old", "msg_new", "msg_more"])
    }

    @Test("同一個 inode、變長、開頭不同 → 從頭讀")
    func aRewrittenHeadIsReadFromTheStart() async throws {
        let s = try Sandbox(); defer { s.remove() }
        try s.write("p/a.jsonl", Self.line("old"))
        _ = try await s.update()
        try s.write("p/a.jsonl", Self.line("new") + Self.line("more"))

        let u = try await s.update()
        #expect(u.stats.filesRewritten == 1)
        #expect(Set(Self.outputs(u.ledger).keys) == ["msg_old", "msg_new", "msg_more"])
    }

    @Test("大小一樣但換了 inode → 照樣讀")
    func aSameSizedReplacementIsRead() async throws {
        let s = try Sandbox(); defer { s.remove() }
        let file = try s.write("p/a.jsonl", Self.line("old"))
        _ = try await s.update()
        let next = s.root.appendingPathComponent("next")
        try Data(Self.line("new").utf8).write(to: next)
        _ = try FileManager.default.replaceItemAt(file, withItemAt: next)

        let u = try await s.update()
        #expect(u.stats.filesUnchanged == 0)
        #expect(Set(Self.outputs(u.ledger).keys) == ["msg_old", "msg_new"])
    }

    // MARK: - 去重

    @Test("跨檔重複只算一次；重讀不重複計，帳本檔也不長大")
    func rereadingDoesNotCountTwice() async throws {
        let s = try Sandbox(); defer { s.remove() }
        let text = Self.line("a", out: 5) + Self.line("b", out: 7)
        try s.write("p/a.jsonl", text)
        try s.write("p/b.jsonl", text)
        let first = try await s.update()
        #expect(Self.outputs(first.ledger) == ["msg_a": 5, "msg_b": 7])
        let size = try Data(contentsOf: s.ledgerFile).count
        #expect(try s.ledgerLines() == 3)   // 標頭 ＋ 兩筆

        // 兩個檔都換 inode，整份重讀。
        for name in ["p/a.jsonl", "p/b.jsonl"] {
            let next = s.root.appendingPathComponent("next")
            try Data((text + "{}\n").utf8).write(to: next)
            _ = try FileManager.default.replaceItemAt(s.url(name), withItemAt: next)
        }
        let again = try await s.update()
        #expect(again.stats.filesRewritten == 2)
        #expect(again.stats.changed == 0)
        #expect(Self.outputs(again.ledger) == ["msg_a": 5, "msg_b": 7])
        #expect(try Data(contentsOf: s.ledgerFile).count == size)
    }

    @Test("數字變大、時間變早都要寫進帳本，重新載入後一樣")
    func changesArePersisted() async throws {
        let s = try Sandbox(); defer { s.remove() }
        try s.write("p/a.jsonl", Self.line("a", out: 5, at: 30) + Self.line("b", out: 1, at: 30))
        _ = try await s.update()
        try s.append("p/a.jsonl", Self.line("a", out: 9, at: 40)
                     + Self.line("b", out: 1, at: 10, cwd: "/tmp/demo/zeta"))
        _ = try await s.update()

        let u = try await s.update()
        #expect(u.stats.filesRead == 0)
        #expect(Self.outputs(u.ledger) == ["msg_a": 9, "msg_b": 1])
        #expect(u.ledger.records().first { $0.messageID == "msg_b" }?.cwd == "/tmp/demo/zeta")
    }

    @Test("只有時間變早（數字與專案都一樣）也要寫進帳本")
    func anEarlierTimestampAloneIsPersisted() async throws {
        let s = try Sandbox(); defer { s.remove() }
        try s.write("p/a.jsonl", Self.line("a", at: 30))
        _ = try await s.update()
        try s.append("p/a.jsonl", Self.line("a", at: 10))
        let changed = try await s.update()
        #expect(changed.stats.changed == 1)

        let u = try await s.update()
        #expect(u.ledger.records().first?.timestampMillis == changed.ledger.records().first?.timestampMillis)
        #expect(try s.ledgerLines() == 3)
    }

    // MARK: - 存檔

    @Test("紀錄檔刪掉了，帳本裡的歷史還在")
    func historyOutlivesTheTranscript() async throws {
        let s = try Sandbox(); defer { s.remove() }
        let file = try s.write("p/a.jsonl", Self.line("a", out: 5))
        _ = try await s.update()
        try FileManager.default.removeItem(at: file)

        let u = try await s.update()
        #expect(Self.outputs(u.ledger) == ["msg_a": 5])
        let again = try await s.update()
        #expect(Self.outputs(again.ledger) == ["msg_a": 5])
    }

    @Test("projects 資料夾不在：帳本照樣讀得出來，讀取進度不丟")
    func aMissingProjectsFolderKeepsEverything() async throws {
        let s = try Sandbox(); defer { s.remove() }
        try s.write("p/a.jsonl", Self.line("a"))
        _ = try await s.update()
        let away = s.root.appendingPathComponent("away")
        try FileManager.default.moveItem(at: s.projects, to: away)

        let u = try await s.update()
        #expect(u.stats.projectsMissing)
        #expect(Self.outputs(u.ledger) == ["msg_a": 1])

        try FileManager.default.moveItem(at: away, to: s.projects)
        let back = try await s.update()
        #expect(back.stats.filesUnchanged == 1)
        #expect(!back.stats.projectsMissing)
    }

    @Test("帳本沒寫成功，讀取進度就不可以前進")
    func progressIsNotWrittenBeforeTheLedger() async throws {
        let s = try Sandbox(); defer { s.remove() }
        try s.write("p/a.jsonl", Self.line("a"))
        _ = try await s.update()
        try s.append("p/a.jsonl", Self.line("b", out: 2))
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: s.ledgerFile.path)
        let before = try Data(contentsOf: s.progressFile)

        await #expect(throws: TokenStoreError.self) { _ = try await s.update() }
        #expect(try Data(contentsOf: s.progressFile) == before)

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: s.ledgerFile.path)
        let u = try await s.update()
        #expect(Self.outputs(u.ledger) == ["msg_a": 1, "msg_b": 2])
    }

    @Test("帳本不見了（或變短了）→ 進度作廢，重新讀")
    func progressIsDroppedWhenTheLedgerIsShort() async throws {
        let s = try Sandbox(); defer { s.remove() }
        try s.write("p/a.jsonl", Self.line("a"))
        _ = try await s.update()
        let header = try String(contentsOf: s.ledgerFile, encoding: .utf8).split(separator: "\n")[0]

        try Data((header + "\n").utf8).write(to: s.ledgerFile)
        let short = try await s.update()
        #expect(Self.outputs(short.ledger) == ["msg_a": 1])

        try FileManager.default.removeItem(at: s.ledgerFile)
        let gone = try await s.update()
        #expect(Self.outputs(gone.ledger) == ["msg_a": 1])
    }

    @Test("帳本結尾寫到一半：跳過那一行，新的一行不黏在它後面")
    func aTornTailIsDroppedBeforeAppending() async throws {
        let s = try Sandbox(); defer { s.remove() }
        try s.write("p/a.jsonl", Self.line("a"))
        _ = try await s.update()
        try Sandbox.append(to: s.ledgerFile, "msg_torn\treq_torn\t12")

        let torn = try await s.update()
        #expect(Self.outputs(torn.ledger) == ["msg_a": 1])
        #expect(torn.stats.setAside == [])

        try s.append("p/a.jsonl", Self.line("b", out: 2))
        _ = try await s.update()
        let u = try await s.update()
        #expect(Self.outputs(u.ledger) == ["msg_a": 1, "msg_b": 2])
        #expect(u.stats.setAside == [])
        #expect(try s.ledgerLines() == 3)
    }

    @Test("版本比較新的帳本改名留著，不覆寫")
    func aNewerLedgerIsKept() async throws {
        let s = try Sandbox(); defer { s.remove() }
        try s.write("p/a.jsonl", Self.line("a"))
        _ = try await s.update()
        let newer = Data("qm-token-ledger\t2\nsomething from the future\n".utf8)
        try newer.write(to: s.ledgerFile)

        let u = try await s.update()
        #expect(Self.outputs(u.ledger) == ["msg_a": 1])
        #expect(u.stats.setAside == ["ledger.tsv.newer"])
        #expect(try Data(contentsOf: s.store.appendingPathComponent("ledger.tsv.newer")) == newer)

        // 第二次遇到不可以蓋掉上一次留下的那一份。
        try Data("qm-token-ledger\t3\n".utf8).write(to: s.ledgerFile)
        let again = try await s.update()
        #expect(again.stats.setAside == ["ledger.tsv.newer-1"])
        #expect(try Data(contentsOf: s.store.appendingPathComponent("ledger.tsv.newer")) == newer)
    }

    @Test("整份壞掉的帳本改名留著，重新掃", arguments: ["garbage\n", "", "qm-token-ledger\t1"])
    func abrokenLedgerIsKept(_ content: String) async throws {
        let s = try Sandbox(); defer { s.remove() }
        try s.write("p/a.jsonl", Self.line("a"))
        _ = try await s.update()
        try Data(content.utf8).write(to: s.ledgerFile)

        let u = try await s.update()
        #expect(Self.outputs(u.ledger) == ["msg_a": 1])
        #expect(u.stats.setAside == ["ledger.tsv.corrupt"])
        #expect(try Data(contentsOf: s.store.appendingPathComponent("ledger.tsv.corrupt"))
                == Data(content.utf8))
    }

    @Test("中間有壞行：原檔留著，好的那些不丟，紀錄重新讀")
    func aBadLineInTheMiddleKeepsTheOriginal() async throws {
        let s = try Sandbox(); defer { s.remove() }
        let gone = try s.write("p/gone.jsonl", Self.line("gone", out: 3))
        try s.write("p/a.jsonl", Self.line("a"))
        _ = try await s.update()
        try FileManager.default.removeItem(at: gone)
        try Sandbox.append(to: s.ledgerFile, "not a record\n")
        let damaged = try Data(contentsOf: s.ledgerFile)

        let u = try await s.update()
        #expect(Self.outputs(u.ledger) == ["msg_a": 1, "msg_gone": 3])
        #expect(u.stats.setAside == ["ledger.tsv.corrupt"])
        #expect(u.stats.filesRead == 1)
        #expect(try Data(contentsOf: s.store.appendingPathComponent("ledger.tsv.corrupt")) == damaged)
        let again = try await s.update()
        #expect(again.stats.setAside == [])
        #expect(Self.outputs(again.ledger) == ["msg_a": 1, "msg_gone": 3])
    }

    @Test("壞帳本一直寫不回去：同樣的內容只留一份備份")
    func oneBackupForTheSameDamage() async throws {
        let s = try Sandbox(); defer { s.remove() }
        try s.write("p/a.jsonl", Self.line("a"))
        _ = try await s.update()
        try Sandbox.append(to: s.ledgerFile, "not a record\n")
        let damaged = try Data(contentsOf: s.ledgerFile)
        // 重寫用的暫存檔位置是一個非空資料夾：帳本一定寫不回去。
        try FileManager.default.createDirectory(
            at: s.store.appendingPathComponent("ledger.tsv.tmp/x"), withIntermediateDirectories: true)

        for _ in 0..<3 {
            await #expect(throws: TokenStoreError.self) { _ = try await s.update() }
        }
        func backups() throws -> [String] { try s.storeNames().filter { $0.contains(".corrupt") } }
        #expect(try backups() == ["ledger.tsv.corrupt"])

        // 壞的內容不一樣了就要另外留一份，之後兩份都認得。
        try Sandbox.append(to: s.ledgerFile, "another bad one\n")
        for _ in 0..<2 {
            await #expect(throws: TokenStoreError.self) { _ = try await s.update() }
        }
        #expect(try backups() == ["ledger.tsv.corrupt", "ledger.tsv.corrupt-1"])
        #expect(try Data(contentsOf: s.store.appendingPathComponent("ledger.tsv.corrupt")) == damaged)

        // 回到第一種壞法：比對要看得到每一份，回報的是那一份的名字。
        try damaged.write(to: s.ledgerFile)
        try FileManager.default.removeItem(at: s.store.appendingPathComponent("ledger.tsv.tmp"))
        let u = try await s.update()
        #expect(u.stats.setAside == ["ledger.tsv.corrupt"])
        #expect(try backups() == ["ledger.tsv.corrupt", "ledger.tsv.corrupt-1"])
    }

    @Test("帳本讀不回去的時間不會進帳本，也不會每一輪整份重讀")
    func aFarFutureLineDoesNotPoisonTheLedger() async throws {
        let s = try Sandbox(); defer { s.remove() }
        let far = Self.line("far").replacingOccurrences(of: "2030-01-02", with: "9999-01-02")
        try s.write("p/a.jsonl", far + Self.line("a"))
        let first = try await s.update()
        #expect(first.stats.skipped == [.badTimestamp: 1])
        let u = try await s.update()
        #expect(u.stats.badLines == 0)
        #expect(u.stats.setAside == [])
        #expect(u.stats.filesUnchanged == 1)
        #expect(Self.outputs(u.ledger) == ["msg_a": 1])
    }

    /// 掃描對每個檔都會先問一次取消沒：沒被問過就是沒掃。
    private func expectNoScan(_ s: Sandbox) async {
        let seen = Seen()
        await #expect(throws: TokenStoreError.self) {
            _ = try await s.update { seen.note(true); return false }
        }
        #expect(seen.values.isEmpty)
    }

    @Test("第一次就存不進去：不掃紀錄檔，直接失敗")
    func doesNotScanWhenTheStoreCannotBeWritten() async throws {
        let s = try Sandbox(); defer { s.remove() }
        try s.write("p/a.jsonl", Self.line("a"))
        // 資料夾裡有別人的檔（權限不會被改回來），而且不准新增檔案。
        try FileManager.default.createDirectory(at: s.store, withIntermediateDirectories: true)
        try Data().write(to: s.store.appendingPathComponent("lock"))
        try Data().write(to: s.store.appendingPathComponent("mine.txt"))
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: s.store.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700],
                                                       ofItemAtPath: s.store.path) }
        await expectNoScan(s)
        #expect(try s.storeNames() == ["lock", "mine.txt"])
    }

    @Test("帳本不能追加：不掃紀錄檔")
    func doesNotScanWhenTheLedgerIsReadOnly() async throws {
        let s = try Sandbox(); defer { s.remove() }
        try s.write("p/a.jsonl", Self.line("a"))
        _ = try await s.update()
        try s.append("p/a.jsonl", Self.line("b"))
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: s.ledgerFile.path)
        await expectNoScan(s)
    }

    @Test("壞掉或版本較新的讀取進度改名留著，重新讀也不重複計",
          arguments: [("garbage", "progress.json.corrupt"),
                      ("{\"version\":9}", "progress.json.newer")])
    func abrokenProgressIsKept(_ content: String, _ kept: String) async throws {
        let s = try Sandbox(); defer { s.remove() }
        try s.write("p/a.jsonl", Self.line("a", out: 5))
        _ = try await s.update()
        try Data(content.utf8).write(to: s.progressFile)

        let u = try await s.update()
        #expect(u.stats.setAside == [kept])
        #expect(u.stats.filesRead == 1)
        #expect(u.stats.changed == 0)
        #expect(Self.outputs(u.ledger) == ["msg_a": 5])
        #expect(try Data(contentsOf: s.store.appendingPathComponent(kept)) == Data(content.utf8))
    }

    @Test("帳本行數超過實際筆數兩倍就整理，資料不變")
    func compactsAWastefulLedger() async throws {
        let s = try Sandbox(); defer { s.remove() }
        let gone = try s.write("p/a.jsonl", Self.line("a", out: 5) + Self.line("b", out: 7))
        let first = try await s.update()
        try FileManager.default.removeItem(at: gone)

        var lines = try String(contentsOf: s.ledgerFile, encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        let body = lines.dropFirst()
        lines += body          // 4 行、2 筆：剛好兩倍，不整理
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: s.ledgerFile)
        let twice = try await s.update()
        #expect(!twice.stats.compacted)
        #expect(try s.ledgerLines() == 5)

        try Sandbox.append(to: s.ledgerFile, body.first! + "\n")
        let u = try await s.update()
        #expect(u.stats.compacted)
        #expect(try s.ledgerLines() == 3)
        #expect(TokenLedgerTests.sorted(u.ledger) == TokenLedgerTests.sorted(first.ledger))
        let again = try await s.update()
        #expect(TokenLedgerTests.sorted(again.ledger) == TokenLedgerTests.sorted(first.ledger))
    }

    @Test("路徑裡有 tab、換行、反斜線，存檔再讀回來一樣")
    func escapesStrings() async throws {
        let s = try Sandbox(); defer { s.remove() }
        let odd = "/tmp/demo/a\tb\nc"
        try s.write("p/a.jsonl", Self.line("a", cwd: odd) + Self.line("b", cwd: "/tmp/demo/\\\\t"))
        let first = try await s.update()
        let u = try await s.update()
        #expect(TokenLedgerTests.sorted(u.ledger) == TokenLedgerTests.sorted(first.ledger))
        #expect(u.ledger.records().first { $0.messageID == "msg_a" }?.cwd == odd)
        #expect(u.stats.setAside == [])
    }

    @Test("帳號欄位存得回來")
    func keepsTheAccount() {
        var record = TokenLedgerTests.record(account: "acct-demo")
        #expect(TokenLedgerStore.decode(TokenLedgerStore.encode(record)[...].dropLast()) == record)
        record.account = nil
        record.cwd = nil
        record.model = nil
        record.isSubagent = true
        #expect(TokenLedgerStore.decode(TokenLedgerStore.encode(record)[...].dropLast()) == record)
    }

    @Test("資料夾 0700、檔案 0600、不存對話內容")
    func storesNoContentWithTightPermissions() async throws {
        let s = try Sandbox(); defer { s.remove() }
        try s.write("p/a.jsonl", Self.line("a"))
        _ = try await s.update()
        func mode(_ url: URL) throws -> Int {
            let a = try FileManager.default.attributesOfItem(atPath: url.path)
            return try #require(a[.posixPermissions] as? NSNumber).intValue
        }
        #expect(try mode(s.store) == 0o700)
        for name in try s.storeNames() {
            let url = s.store.appendingPathComponent(name)
            #expect(try mode(url) == 0o600, "\(name)")
            #expect(try !String(contentsOf: url, encoding: .utf8).contains("SECRET"), "\(name)")
        }
        #expect(try s.storeNames().contains("ledger.tsv"))
        #expect(try s.storeNames().contains("progress.json"))
    }

    @Test("別人已經在用的資料夾不改它的權限")
    func doesNotChmodAForeignFolder() async throws {
        let s = try Sandbox(); defer { s.remove() }
        try FileManager.default.createDirectory(at: s.store, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: s.store.path)
        try Data("x".utf8).write(to: s.store.appendingPathComponent("mine.txt"))
        try s.write("p/a.jsonl", Self.line("a"))
        _ = try await s.update()
        let a = try FileManager.default.attributesOfItem(atPath: s.store.path)
        #expect((a[.posixPermissions] as? NSNumber)?.intValue == 0o755)
    }

    @Test("存檔位置在紀錄資料夾或 .claude 底下 → 拒絕，什麼都不寫",
          arguments: ["projects/cache", ".claude/token-ledger", "link/cache"])
    func neverWritesUnderClaude(_ path: String) async throws {
        let s = try Sandbox(); defer { s.remove() }
        try FileManager.default.createSymbolicLink(at: s.root.appendingPathComponent("link"),
                                                   withDestinationURL: s.projects)
        let store = s.root.appendingPathComponent(path)
        await #expect(throws: TokenStoreError.forbiddenLocation) {
            _ = try await TokenUsageUpdater.update(projects: s.projects, store: store)
        }
        #expect(!FileManager.default.fileExists(atPath: store.path))
    }

    @Test("同一個存檔資料夾同時只有一個更新")
    func refusesASecondWriter() async throws {
        let s = try Sandbox(); defer { s.remove() }
        try s.write("p/a.jsonl", Self.line("a"))
        _ = try await s.update()
        let fd = open(s.store.appendingPathComponent("lock").path, O_RDWR)
        #expect(flock(fd, LOCK_EX | LOCK_NB) == 0)
        await #expect(throws: TokenStoreError.busy) { _ = try await s.update() }
        close(fd)
        _ = try await s.update()
    }

    // MARK: - 取消與執行緒

    /// 第 `after` 次被問起之後回 true。
    final class Switch: @unchecked Sendable {
        private let lock = NSLock()
        private var asked = 0
        let after: Int
        init(after: Int) { self.after = after }
        func isCancelled() -> Bool {
            lock.lock(); defer { lock.unlock() }
            asked += 1
            return asked > after
        }
    }

    @Test("中途取消（檔與檔之間、檔的中間），下一次接著做完，結果相同")
    func cancellationLeavesAConsistentState() async throws {
        let s = try Sandbox(); defer { s.remove() }
        for name in ["a", "b", "c"] {
            try s.write("p/\(name).jsonl",
                        Self.line(name + "1") + Self.line(name + "2") + Self.line(name + "3"))
        }
        let all = ["a", "b", "c"].flatMap { n in ["1", "2", "3"].map { "msg_" + n + $0 } }
        var partial = false
        for after in [0, 1, 2, 3, 5, 8] {
            try? FileManager.default.removeItem(at: s.store)
            let gate = Switch(after: after)
            let stopped = try await s.update(chunkSize: 200) { gate.isCancelled() }
            #expect(stopped.stats.cancelled)
            #expect(stopped.ledger.count < all.count)
            if stopped.ledger.count > 0 { partial = true }
            let u = try await s.update()
            #expect(!u.stats.cancelled)
            #expect(Set(Self.outputs(u.ledger).keys) == Set(all), "after \(after)")
        }
        #expect(partial)   // 至少有一次是「做了一部分」才停的
    }

    @Test("一個很大的檔讀到一半就能停，不必等整個讀完")
    func cancelsInTheMiddleOfAFile() async throws {
        let s = try Sandbox(); defer { s.remove() }
        let text = Self.line("a") + Self.line("b") + Self.line("c") + Self.line("d")
        try s.write("p/a.jsonl", text)
        let gate = Switch(after: 2)   // 開檔前一次、第一塊一次
        let stopped = try await s.update(chunkSize: Self.line("a").utf8.count) { gate.isCancelled() }
        #expect(stopped.stats.cancelled)
        #expect(Set(Self.outputs(stopped.ledger).keys) == ["msg_a"])
        #expect(stopped.stats.bytesRead < text.utf8.count)

        let u = try await s.update()
        #expect(u.ledger.count == 4)
        #expect(u.stats.bytesRead == text.utf8.count - Self.line("a").utf8.count)
    }

    @Test("從 main actor 呼叫也不在主執行緒上跑")
    @MainActor
    func runsOffTheMainThread() async throws {
        let s = try Sandbox(); defer { s.remove() }
        try s.write("p/a.jsonl", Self.line("a"))
        // 掃描那一圈有在跑，這個測試與上面「沒掃」的兩個才有意義。
        let seen = Seen()
        _ = try await s.update { seen.note(Thread.isMainThread); return false }
        #expect(seen.values == [false])
    }

    final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var set: Set<Bool> = []
        func note(_ value: Bool) { lock.lock(); set.insert(value); lock.unlock() }
        var values: Set<Bool> { lock.lock(); defer { lock.unlock() }; return set }
    }

    @Test("預設存檔位置在 Application Support 底下")
    func defaultStoreLocation() {
        let home = URL(fileURLWithPath: "/tmp/demo/home")
        #expect(TokenUsageUpdater.defaultStore(home: home).path
                == "/tmp/demo/home/Library/Application Support/QuotaMonster/token-ledger")
    }

    // MARK: - 只讀帳本

    @Test("load：不看紀錄檔就拿回上一次的帳本，不寫任何東西")
    func loadReadsOnlyTheStore() async throws {
        let s = try Sandbox(); defer { s.remove() }
        try s.write("p/a.jsonl", Self.line("a", out: 5) + Self.line("b", out: 7))
        _ = try await s.update()
        // 紀錄檔拿掉、又寫了新的：load 兩樣都看不到。
        try FileManager.default.removeItem(at: s.url("p/a.jsonl"))
        try s.write("p/new.jsonl", Self.line("c", out: 9))
        func snapshot() throws -> [String: Data] {
            try Dictionary(uniqueKeysWithValues: s.storeNames().map {
                ($0, try Data(contentsOf: s.store.appendingPathComponent($0)))
            })
        }
        let before = try snapshot()
        let ledger = try await TokenUsageUpdater.load(projects: s.projects, store: s.store)
        #expect(Self.outputs(ledger) == ["msg_a": 5, "msg_b": 7])
        #expect(try snapshot() == before)
    }

    @Test("load：帳本整份壞掉就丟錯、檔案不動；下一次更新才另存並回報",
          arguments: [("garbage\n", "corrupt"), ("qm-token-ledger\t7\nfuture\n", "newer")])
    func loadLeavesABrokenLedger(_ content: String, _ kind: String) async throws {
        let s = try Sandbox(); defer { s.remove() }
        try s.write("p/a.jsonl", Self.line("a"))
        _ = try await s.update()
        try Data(content.utf8).write(to: s.ledgerFile)
        let names = try s.storeNames()
        await #expect(throws: TokenStoreError.io("ledger.tsv: \(kind)")) {
            _ = try await TokenUsageUpdater.load(projects: s.projects, store: s.store)
        }
        #expect(try s.storeNames() == names)
        #expect(try Data(contentsOf: s.ledgerFile) == Data(content.utf8))
        #expect(try await s.update().stats.ledgerDamaged)
    }

    @Test("load：中間壞一行也丟錯，不安靜地少算；檔案不動，下一次更新才另存並回報")
    func loadRefusesABadLine() async throws {
        let s = try Sandbox(); defer { s.remove() }
        try s.write("p/a.jsonl", Self.line("a"))
        _ = try await s.update()
        try Sandbox.append(to: s.ledgerFile, "not a record\n")
        let damaged = try Data(contentsOf: s.ledgerFile)
        await #expect(throws: TokenStoreError.self) {
            _ = try await TokenUsageUpdater.load(projects: s.projects, store: s.store)
        }
        #expect(try Data(contentsOf: s.ledgerFile) == damaged)
        #expect(try await s.update().stats.ledgerDamaged)
    }

    @Test("load：沒有帳本丟錯，不拿一本空的冒充")
    func loadWithoutALedgerFails() async throws {
        let s = try Sandbox(); defer { s.remove() }
        await #expect(throws: TokenStoreError.io("沒有帳本")) {
            _ = try await TokenUsageUpdater.load(projects: s.projects, store: s.store)
        }
    }

    @Test("load：別人正在更新是 busy；做完自己也有放鎖")
    func loadSharesTheLock() async throws {
        let s = try Sandbox(); defer { s.remove() }
        try s.write("p/a.jsonl", Self.line("a"))
        _ = try await s.update()
        let other = try TokenLedgerStore(directory: s.store, projects: s.projects)
        await #expect(throws: TokenStoreError.busy) {
            _ = try await TokenUsageUpdater.load(projects: s.projects, store: s.store)
        }
        other.close()
        _ = try await TokenUsageUpdater.load(projects: s.projects, store: s.store)
        let after = try TokenLedgerStore(directory: s.store, projects: s.projects)
        after.close()
    }
}
