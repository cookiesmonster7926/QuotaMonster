import Testing
import Foundation
@testable import QuotaMonsterCore

/// 「分段讀、bytes 先篩」之後，交出的行與累積的事實必須與舊寫法**完全相同**。
///
/// 舊寫法在這裡的樣子：整份讀進來、用 `\n` 切、每行寬鬆解碼成 `String`、每行都解 JSON
/// （`TranscriptFacts.ingest(_: [String])` 那條路沒有篩選，就是它）。
@Suite("分段讀 — 與整份讀的結果相同，而且真的分段")
struct TranscriptStreamingTests {

    static let chunkSizes = [1, 7, 64, 1 << 20]

    // ── 工具 ───────────────────────────────────────────────────

    func file(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-stream-\(UUID().uuidString).jsonl")
        try data.write(to: url)
        return url
    }

    func append(_ data: Data, to url: URL) throws {
        let h = try FileHandle(forWritingTo: url)
        defer { try? h.close() }
        try h.seekToEnd()
        try h.write(contentsOf: data)
    }

    /// 舊寫法：到最後一個換行為止，切行、丟掉空行。
    func legacyLines(_ data: Data) -> [String] {
        guard let last = data.lastIndex(of: 0x0A) else { return [] }
        return data[..<last].split(separator: 0x0A, omittingEmptySubsequences: true)
            .map { String(decoding: $0, as: UTF8.self) }
    }

    func legacyFacts(_ data: Data) -> TranscriptFacts {
        var f = TranscriptFacts()
        f.ingest(legacyLines(data))
        return f
    }

    /// 一次 `stream`，交出的行收起來。
    func streamed(_ cursor: inout TranscriptCursor, _ url: URL, chunk: Int,
                  into facts: inout TranscriptFacts) -> (lines: [Data], begins: [Bool], ok: Bool) {
        var lines: [Data] = []
        var begins: [Bool] = []
        let ok = cursor.stream(url, chunkSize: chunk, begin: {
            begins.append($0)
            if $0 { facts = TranscriptFacts() }
        }, line: {
            lines.append(Data($0))
            facts.ingest(lineBytes: $0)
        })
        return (lines, begins, ok)
    }

    // ── 合成的紀錄（名稱全是編的）──────────────────────────────

    /// JSON 裡 ESC 字元的跳脫寫法（六個字面字元）。
    static let esc = "\\" + "u001b"

    /// 每一種會影響事實的形狀都有，夾著不影響的行、壞 bytes、跳脫寫法與多位元組字元。
    static func transcript() -> Data {
        var out = Data()
        func line(_ s: String) { out.append(Data((s + "\n").utf8)) }

        line(#"{"type":"user","timestamp":"2026-01-01T00:00:00.000Z","message":{"role":"user","content":"請看 WIN-DESKTOP 的結果 🧪"}}"#)
        line(#"{"type":"file-history-snapshot","snapshot":{"trackedFileBackups":{}}}"#)
        line(#"{"type":"assistant","message":{"id":"msg_a1","role":"assistant","content":[{"type":"thinking","thinking":"想想"}],"stop_reason":"tool_use"}}"#)
        line(#"{"type":"assistant","message":{"id":"msg_a1","role":"assistant","content":[{"type":"tool_use","id":"toolu_fake1","name":"Agent","input":{"prompt":""#
             + String(repeating: "長", count: 700) + #""}}],"stop_reason":"tool_use"}}"#)
        line(#"{"type":"attachment","attachment":{"type":"hook_success","content":""# + esc + "[32m綠" + esc + #"[0m"}}"#)
        line(#"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_fake1","content":"ok"}]},"toolUseResult":{"agentId":"aaaa0001","status":"async_launched"}}"#)
        line(#"{"type":"user","timestamp":"2026-01-01T00:01:00.000Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_fake2","content":"ok"}]},"toolUseResult":{"agentId":"aaaa0002","status":"completed"}}"#)
        out.append(0x0A)          // 空行
        line("\r")
        line("不是 JSON 的一行 \"assistant\"")
        line(#"{"type":"queue-operation","operation":"enqueue","timestamp":"2026-01-01T00:02:00.000Z","content":"<task-notification>\n<task-id>aaaa0001</task-id>\n<status>completed</status>\n<summary>Agent \"fake\" finished</summary>\n</task-notification>"}"#)
        line(#"{"type":"queue-operation","operation":"remove","content":"<task-notification>\n<task-id>aaaa0009</task-id>\n<status>failed</status>\n<summary>Agent \"fake\" finished</summary>\n</task-notification>"}"#)
        line(#"{"type":"progress","data":{"type":"bash_progress","output":"跑到一半"}}"#)
        line(#"{"type":"user","message":{"role":"user","content":[{"type":"text","text":"[Request interrupted by user]"}]}}"#)
        // 壞 UTF-8：舊寫法寬鬆解碼成 U+FFFD 之後照樣解得開。
        out.append(Data(#"{"type":"assistant","message":{"id":"msg_a2","content":[{"type":"tool_use","id":"toolu_bad"#.utf8))
        out.append(contentsOf: [0xFF, 0xE4, 0xB8])
        line(#""}],"stop_reason":"tool_use"}}"#)
        // 跳脫寫法：唯一的線索被寫成 \u00XX。
        line(#"{"type":"queue-operation","operation":"enqueue","content":"\u003ctask-notification>\n<task-id>aaaa0003</task-id>\n<status>killed</status>\n<summary>Agent \"fake\" stopped</summary>"}"#)
        line(#"{"\u0074oolUseResult":{"agentId":"aaaa0004","status":"completed"}}"#)
        line(#"{"type":"user","timestamp":"2026-01-01T00:03:00.000Z","message":{"role":"user","content":"下一步"}}"#)
        line(#"{"type":"\u0061ssistant","message":{"id":"msg_a3","content":[{"type":"text","text":"需要你看：acct-a 的報表"}],"stop_reason":"end_turn"}}"#)
        line(#"{"type":"system","subtype":"turn_duration","durationMs":1}"#)
        out.append(Data(#"{"type":"user","message":{"content":"寫到一半"#.utf8))   // 沒換行
        return out
    }

    // ── 對照 ───────────────────────────────────────────────────

    @Test("合成紀錄的前提：每一種事實都真的有東西可比")
    func theFixtureIsNotVacuous() {
        let f = legacyFacts(Self.transcript())
        #expect(f.toolUseIds.count == 2)
        #expect(f.toolUseIds.contains("toolu_fake1"))
        #expect(f.outcomes.keys.sorted() == ["aaaa0001", "aaaa0002", "aaaa0003", "aaaa0004"])
        #expect(f.opener != TurnOpener())
        #expect(f.reply.headline?.text == "acct-a 的報表")
        #expect(f.reply.headline?.turn == .ended)
    }

    @Test("各種段長：交出的行與事實都與整份讀相同", arguments: chunkSizes)
    func everyChunkSizeGivesTheSameLinesAndFacts(chunk: Int) throws {
        let data = Self.transcript()
        let url = try file(data)
        var cursor = TranscriptCursor()
        var facts = TranscriptFacts()
        let r = streamed(&cursor, url, chunk: chunk, into: &facts)
        #expect(r.ok)
        #expect(r.begins == [true])            // 「從頭開始」只講一次
        #expect(r.lines.map { String(decoding: $0, as: UTF8.self) } == legacyLines(data))
        #expect(facts == legacyFacts(data))
        #expect(cursor.offset == UInt64(data.count))
    }

    @Test("追加：切在任意 byte（含字元中間）上，每一拍都與整份讀相同", arguments: chunkSizes)
    func appendsCutAnywhereStayEqual(chunk: Int) throws {
        let data = Self.transcript() + Data("的\"}}\n".utf8)
        let url = try file(Data())
        var cursor = TranscriptCursor()
        var facts = TranscriptFacts()
        var written = 0
        var step = 0
        let steps = [1, 2, 3, 250, 5, 97, 311, 13]
        while written < data.count {
            let n = min(steps[step % steps.count], data.count - written)
            try append(data.subdata(in: written..<(written + n)), to: url)
            written += n
            step += 1
            let r = streamed(&cursor, url, chunk: chunk, into: &facts)
            #expect(r.ok)
            #expect(facts == legacyFacts(data.subdata(in: 0..<written)), "寫到 \(written)")
        }
    }

    @Test("單行比一段長很多（3 MB，預設段長 1 MB）也接得回來")
    func aLineMuchLongerThanAChunk() throws {
        let long = String(repeating: "字", count: 1_000_000)
        let data = Data((#"{"type":"assistant","message":{"id":"m","content":[{"type":"tool_use","id":"toolu_long","input":""#
                         + long + #""}]}}"# + "\nb\n").utf8)
        let url = try file(data)
        var cursor = TranscriptCursor()
        var facts = TranscriptFacts()
        let r = streamed(&cursor, url, chunk: TranscriptCursor.defaultChunkSize, into: &facts)
        #expect(r.lines.map(\.count) == [data.count - 3, 1])
        #expect(facts.toolUseIds == ["toolu_long"])
        #expect(facts == legacyFacts(data))
    }

    /// 超長行如果用 `Data.append` 一路倍增接起來，配置器每條扣住約一條行那麼大的記憶體不還。
    /// 單元測試量不準行程的記憶體，量得準的是**那塊緩衝區是不是 malloc 給的**
    /// （`malloc_size` 對匿名 mmap 的位址回 0）。
    @Test("⚠️ 超長行接在 mmap 上，不在 malloc 堆上；交出去之後仍然讀得到")
    func longLinesAreAssembledOutsideTheHeap() throws {
        let long = String(repeating: "x", count: 2_000_000)
        let url = try file(Data((long + "\nshort\n").utf8))
        var cursor = TranscriptCursor()
        var kept: [Data] = []
        var onHeap: [Bool] = []
        _ = cursor.stream(url, begin: { _ in }, line: { line in
            onHeap.append(line.withUnsafeBytes { malloc_size($0.baseAddress) > 0 })
            kept.append(line)
        })
        #expect(kept.first?.count == 2_000_000)
        #expect(onHeap.first == false)
        #expect(kept.first == Data(long.utf8))      // 呼叫結束之後那塊記憶體還在
        #expect(kept.last == Data("short".utf8))
    }

    @Test("超長的半行跨好幾拍：接起來一個 byte 都不差", arguments: [64, 256 * 1024])
    func aLongPartialLineSurvivesAcrossTicks(chunk: Int) throws {
        let a = String(repeating: "a", count: 700_000)
        let b = String(repeating: "b", count: 700_000)
        let c = String(repeating: "c", count: 900_000)
        let url = try file(Data(a.utf8))
        var cursor = TranscriptCursor()
        var facts = TranscriptFacts()
        #expect(streamed(&cursor, url, chunk: chunk, into: &facts).lines.isEmpty)
        try append(Data(b.utf8), to: url)
        #expect(streamed(&cursor, url, chunk: chunk, into: &facts).lines.isEmpty)
        try append(Data(("\n" + c + "\nd").utf8), to: url)
        let lines = streamed(&cursor, url, chunk: chunk, into: &facts).lines
        #expect(lines == [Data((a + b).utf8), Data(c.utf8)])
        try append(Data("\n".utf8), to: url)
        #expect(streamed(&cursor, url, chunk: chunk, into: &facts).lines == [Data("d".utf8)])
    }

    // ── 游標語意在分段之下照舊 ─────────────────────────────────

    @Test("開頭指紋跨段長滿：第 200 個 byte 的就地重寫照樣抓得到", arguments: [1, 7, 64])
    func theHeadGrowsAcrossChunks(chunk: Int) throws {
        let url = try file(Data((String(repeating: "a", count: 300) + "\n").utf8))
        var cursor = TranscriptCursor()
        var facts = TranscriptFacts()
        _ = streamed(&cursor, url, chunk: chunk, into: &facts)

        let rewritten = String(repeating: "a", count: 200) + String(repeating: "b", count: 200) + "\n"
        let h = try FileHandle(forWritingTo: url)
        try h.truncate(atOffset: 0)
        try h.write(contentsOf: Data(rewritten.utf8))
        try h.close()

        let r = streamed(&cursor, url, chunk: chunk, into: &facts)
        #expect(r.begins == [true])
        #expect(r.lines == [Data(rewritten.dropLast().utf8)])
    }

    @Test("讀不到：不叫 begin、不動 offset")
    func unreadableNeverBegins() throws {
        let url = try file(Data("a\n".utf8))
        var cursor = TranscriptCursor()
        var facts = TranscriptFacts()
        _ = streamed(&cursor, url, chunk: 7, into: &facts)
        let r = streamed(&cursor, url.appendingPathExtension("missing"), chunk: 7, into: &facts)
        #expect(!r.ok)
        #expect(r.begins.isEmpty)
        #expect(cursor.offset == 2)
    }

    // ── 真的分段 ───────────────────────────────────────────────

    /// 第一行交出來的當下把**後面**的 bytes 就地改掉：分段讀的人看到新的，整份讀好的人看到舊的。
    @Test("⚠️ 是一段一段讀的：第一行交出來時，後面還沒讀進來")
    func laterBytesAreNotReadYetWhenTheFirstLineArrives() throws {
        let url = try file(Data("first\nsecond\nthird\nOLD\n".utf8))
        var cursor = TranscriptCursor()
        var lines: [String] = []
        _ = cursor.stream(url, chunkSize: 8, begin: { _ in }, line: {
            lines.append(String(decoding: $0, as: UTF8.self))
            if lines.count == 1, let h = try? FileHandle(forWritingTo: url) {
                try? h.seek(toOffset: 19)
                try? h.write(contentsOf: Data("NEW".utf8))
                try? h.close()
            }
        })
        #expect(lines == ["first", "second", "third", "NEW"])
    }

    @Test("⚠️ 每一段自己一個 autoreleasepool：前面段落留下的暫時物件在後面段落已經放掉")
    func eachChunkDrainsItsOwnPool() throws {
        let url = try file(Data("aaaaaaaaaa\nbbbbbbbbbb\ncccccccccc\n".utf8))
        var cursor = TranscriptCursor()
        weak var first: NSObject?
        var seen = 0
        var stillAliveAtTheLastLine = true
        _ = cursor.stream(url, chunkSize: 8, begin: { _ in }, line: { _ in
            seen += 1
            if seen == 1 {
                let o = NSObject()
                first = o
                _ = Unmanaged.passRetained(o).autorelease()
            }
            if seen == 3 { stillAliveAtTheLastLine = first != nil }
        })
        #expect(seen == 3)
        #expect(!stillAliveAtTheLastLine)
    }

    /// `LineWatcher` 用的是預設段長（約 1 MB），不是整份。
    struct Probe: LineFacts {
        nonisolated(unsafe) static var onFirstLine: (@Sendable () -> Void)?
        var last = ""
        init() {}
        mutating func ingest(_ lines: [String]) {}
        mutating func ingest(lineBytes: Data) -> Bool {
            last = String(decoding: lineBytes, as: UTF8.self)
            Self.onFirstLine?()
            Self.onFirstLine = nil
            return true
        }
    }

    @Test("⚠️ LineWatcher 也是分段讀的（3 MB 的檔，改最後一行看得到）")
    func theWatcherReadsInChunksToo() throws {
        let filler = String(repeating: String(repeating: "x", count: 1023) + "\n", count: 3 * 1024)
        let url = try file(Data((filler + "OLD\n").utf8))
        let at = UInt64(filler.utf8.count)
        Probe.onFirstLine = {
            guard let h = try? FileHandle(forWritingTo: url) else { return }
            try? h.seek(toOffset: at)
            try? h.write(contentsOf: Data("NEW".utf8))
            try? h.close()
        }
        var watcher = LineWatcher<Probe>()
        #expect(watcher.update(url).last == "NEW")
        #expect(watcher.linesIngested == 3 * 1024 + 1)
    }

    // ── bytes 先篩 ─────────────────────────────────────────────

    /// 一行只帶**一種**線索。拿掉任何一種篩選條件，對應那一行就解不到。
    static let soleClueLines = [
        #"{"type":"user","message":{"content":"hi"}}"#,
        #"{"type":"assistant","message":{"id":"m1","content":[{"type":"text","text":"需要你看：x"}],"stop_reason":"end_turn"}}"#,
        #"{"message":{"content":[{"type":"tool_use","id":"toolu_x"}]}}"#,
        #"{"toolUseResult":{"agentId":"ag1","status":"completed"}}"#,
        #"{"type":"queue-operation","operation":"enqueue","content":"<task-notification><task-id>ag2</task-id><status>failed</status><summary>Agent \"fake\" x</summary>"}"#,
    ]

    @Test("每一種線索單獨出現都會被解", arguments: soleClueLines)
    func everyClueAloneIsEnough(line: String) {
        var old = TranscriptFacts()
        old.ingest(line)
        #expect(old != TranscriptFacts(), "前提：舊寫法真的從這一行拿到東西")
        var new = TranscriptFacts()
        let decoded = new.ingest(lineBytes: Data(line.utf8))
        #expect(decoded)
        #expect(new == old)
    }

    @Test("跟事實無關的行不解 JSON —— 但仍然算讀過")
    func irrelevantLinesAreNotDecoded() throws {
        let irrelevant = [
            #"{"type":"file-history-snapshot","snapshot":{}}"#,
            #"{"type":"attachment","userType":"external","attachment":{"content":""# + Self.esc + #"[0m \n 說了 \"user\" 與 \"assistant\""}}"#,
            #"{"type":"progress","data":{"output":"說到 tool_use 與 toolUseResult"}}"#,
            #"{"type":"system","subtype":"x"}"#,
        ]
        for l in irrelevant {
            var f = TranscriptFacts()
            let decoded = f.ingest(lineBytes: Data(l.utf8))
            #expect(!decoded, "\(l)")
        }
        let url = try file(Data((irrelevant.joined(separator: "\n") + "\n" + Self.soleClueLines[0] + "\n").utf8))
        var watcher = TranscriptWatcher()
        _ = watcher.update(url)
        #expect(watcher.linesIngested == 5)
        #expect(watcher.linesDecoded == 1)
    }

    // ── 超長行瘦身 ─────────────────────────────────────────────

    static let long = String(repeating: "長", count: 100_000)          // 300 KB

    /// 長字串在**沒人讀**的位置 —— 解之前清得掉。
    static let unreadLongLines: [String] = [
        // tool_result 的內容 + toolUseResult 底下的檔案內容
        #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t","content":""# + long
            + #""}]},"toolUseResult":{"file":{"content":""# + long + #""},"agentId":"ag1","status":"completed"}}"#,
        // tool_result 的內容是陣列（更深一層的 text 也沒人讀）
        #"{"type":"user","message":{"content":[{"type":"tool_result","content":[{"type":"text","text":""# + long
            + #""}]}]}}"#,
        // tool_use 的輸入
        #"{"type":"assistant","message":{"id":"m1","content":[{"type":"tool_use","id":"toolu_big","input":{"content":""#
            + long + #""}}],"stop_reason":"tool_use"}}"#,
        // thinking 與 signature
        #"{"type":"assistant","message":{"id":"m2","content":[{"type":"thinking","thinking":""# + long
            + #"","signature":""# + long + #""}],"stop_reason":"end_turn"}}"#,
        // 貼圖的 base64
        #"{"type":"user","message":{"content":[{"type":"text","text":"看圖"},{"type":"image","source":{"data":""#
            + long + #""}}]}}"#,
        // 整個 toolUseResult 是一個字串（錯誤訊息）
        #"{"type":"user","message":{"content":[{"type":"tool_result","content":"x"}]},"toolUseResult":""# + long + #""}"#,
        // 被清掉的字串裡有引號、反斜線與括號，後面的欄位不可以跟著壞掉
        #"{"type":"user","message":{"content":[{"type":"tool_result","content":""# + long + #"\"}]}, \\"}]},"toolUseResult":{"stdout":""#
            + long + #"{[\\","agentId":"ag2","status":"completed"}}"#,
    ]

    /// 長字串在**有人讀**的位置 —— 原封不動。
    static let readLongLines: [String] = [
        #"{"type":"user","message":{"content":"問題 "# + long + #""}}"#,
        #"{"type":"user","message":{"content":"<system-reminder>"# + long + #""}}"#,
        #"{"type":"user","message":{"content":[{"type":"text","text":""# + long + #""}]}}"#,
        #"{"type":"assistant","message":{"id":"m3","content":[{"type":"text","text":"需要你看："# + long
            + #""}],"stop_reason":"end_turn"}}"#,
        // 鍵用跳脫寫的：認不出來就不清
        #"{"type":"assistant","message":{"id":"m4","content":[{"type":"text","t\u0065xt":"需要你看："# + long
            + #""}],"stop_reason":"end_turn"}}"#,
        #"{"type":"queue-operation","operation":"enqueue","content":"<task-notification>\n<result>"# + long
            + #"</result>\n<task-id>ag3</task-id>\n<status>failed</status>\n<summary>Agent \"fake\" x</summary>"}"#,
        #"{"type":"user","message":{"content":"<task-notification>\n<task-id>ag4</task-id>\n<status>killed</status>\n<summary>Agent \"fake\" x</summary>\n<result>"#
            + long + #"</result>"}}"#,
    ]

    func expectSameFacts(_ line: String) {
        var old = TranscriptFacts()
        old.ingest(#"{"type":"user","message":{"content":"先有一則"}}"#)
        var new = old
        old.ingest(line)
        new.ingest(lineBytes: Data(line.utf8))
        #expect(new == old, "\(line.prefix(120))")
    }

    @Test("超長行：沒人讀的長字串清空後事實相同，而且真的變小", arguments: unreadLongLines.indices.map { $0 })
    func unreadStringsAreBlanked(i: Int) {
        let line = Self.unreadLongLines[i]
        #expect(line.utf8.count > TranscriptFacts.slimLineOver, "前提")
        expectSameFacts(line)
        #expect(TranscriptFacts.slimmed(Data(line.utf8)).count < 2_000)
    }

    @Test("超長行：有人讀的長字串一個 byte 都不動", arguments: readLongLines.indices.map { $0 })
    func readStringsAreKept(i: Int) {
        let line = Self.readLongLines[i]
        #expect(line.utf8.count > TranscriptFacts.slimLineOver, "前提")
        expectSameFacts(line)
        #expect(TranscriptFacts.slimmed(Data(line.utf8)) == Data(line.utf8))
    }

    /// 在會被清掉的字串裡放一個 JSON 不允許的原始控制字元：整行照原樣解會失敗，
    /// 清掉之後解得開。這不是要的行為，只是唯一看得出**瘦身有接上**的地方
    /// （Claude Code 不會寫出這種行）。
    @Test("⚠️ ingest(lineBytes:) 對超長行真的先瘦身")
    func longLinesGoThroughSlimming() {
        let line = #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"toolu_w","input":{"a":""#
            + Self.long + "\u{01}" + #""}}]}}"#
        var old = TranscriptFacts()
        old.ingest(line)
        #expect(old.toolUseIds.isEmpty, "前提：照原樣解不開")
        var new = TranscriptFacts()
        new.ingest(lineBytes: Data(line.utf8))
        #expect(new.toolUseIds == ["toolu_w"])
    }

    // ── journal ────────────────────────────────────────────────

    static func journal() -> Data {
        var out = Data()
        out.append(Data((#"{"type":"launched"}"# + "\n").utf8))
        out.append(Data((#"{"type":"started","agentId":"a1","phase":"掃描"}"# + "\n").utf8))
        out.append(Data((#"{"type":"started","\u0061gentId":"a2"}"# + "\n").utf8))
        out.append(Data(#"{"type":"started","agentId":"a3","phase":"壞"#.utf8))
        out.append(0xFF)
        out.append(Data("\"}\n".utf8))
        out.append(Data((#"{"type":"result","agentId":"a1","result":""# + String(repeating: "長", count: 500) + "\"}\n").utf8))
        out.append(Data("{壞掉的一行\n".utf8))
        out.append(Data(#"{"type":"failed","agentId":"a2"}"#.utf8))   // 沒換行
        return out
    }

    @Test("一次讀完的 reader：各種段長都與整份讀相同，沒換行的最後一行照樣解", arguments: chunkSizes)
    func theJournalReaderMatchesTheWholeFileRead(chunk: Int) throws {
        let data = Self.journal()
        var old = WorkflowJournal()
        old.ingest(data.split(separator: 0x0A).map { String(decoding: $0, as: UTF8.self) })
        #expect(old.spawns.count == 3 && old.finished == ["a1", "a2"], "前提")
        #expect(WorkflowJournalReader().read(try file(data), chunkSize: chunk) == old)
    }

    @Test("journal 的游標版：沒有 agentId 的行不解")
    func theJournalWatcherSkipsMarkerLines() throws {
        let url = try file(Self.journal())
        var watcher = WorkflowJournalWatcher()
        let j = watcher.update(url)
        #expect(j.finished == ["a1"])
        #expect(j.spawns.map(\.agentId) == ["a1", "a2", "a3"])
        #expect(watcher.linesIngested == 6)
        #expect(watcher.linesDecoded == 4)
    }
}
