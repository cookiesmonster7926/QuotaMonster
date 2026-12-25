import Testing
import Foundation
@testable import QuotaMonsterCore

/// 面板「回覆第一行」的取法。fixture 只模仿形狀，內容全部是編的。
@Suite("ReplyHeadline —— 最後一則 assistant 文字訊息的標記")
struct ReplyHeadlineTests {

    // ── 合成的 transcript 行 ───────────────────────────────────

    /// 一行一個區塊，同一則訊息的幾行共用 `id`（真實 transcript 的形狀）。
    func assistant(_ block: [String: Any], id: String, sidechain: Bool = false) -> [String: Any] {
        ["type": "assistant", "isSidechain": sidechain,
         "message": ["id": id, "role": "assistant", "content": [block]]]
    }

    func text(_ s: String, id: String, sidechain: Bool = false) -> [String: Any] {
        assistant(["type": "text", "text": s], id: id, sidechain: sidechain)
    }

    func toolUse(id: String) -> [String: Any] {
        assistant(["type": "tool_use", "id": "toolu_fake", "name": "Fake", "input": [:]], id: id)
    }

    func user(_ content: Any, extra: [String: Any] = [:]) -> [String: Any] {
        var d: [String: Any] = ["type": "user", "message": ["role": "user", "content": content]]
        for (k, v) in extra { d[k] = v }
        return d
    }

    var toolResult: [String: Any] {
        user([["type": "tool_result", "tool_use_id": "toolu_fake", "content": "假的輸出"]])
    }

    func headline(_ lines: [[String: Any]]) -> TurnHeadline? {
        var r = ReplyHeadline()
        for l in lines { r.ingest(l) }
        return r.headline
    }

    let decide = TurnHeadline(kind: .decide, text: "示範甲")

    // ── 取法 ───────────────────────────────────────────────────

    @Test("有文字的 assistant 訊息就更新，最後一則贏")
    func lastTextWins() {
        #expect(headline([text("需要你決定：示範甲\n\n後面的細節", id: "m1")]) == decide)
        #expect(headline([text("需要你決定：示範甲", id: "m1"),
                          text("需要你看：示範乙", id: "m2")])
                == TurnHeadline(kind: .look, text: "示範乙"))
        // 最後一則沒照固定句型 → 不知道，不是沿用上一則。
        #expect(headline([text("需要你決定：示範甲", id: "m1"),
                          text("隨便一段話", id: "m2")]) == nil)
    }

    @Test("只看第一個非空行")
    func firstNonEmptyLine() {
        #expect(headline([text("\n\n需要你決定：示範甲", id: "m1")]) == decide)
        #expect(headline([text("前言\n需要你決定：示範甲", id: "m1")]) == nil)
    }

    @Test("只有 tool_use 或 thinking 的訊息：標題不清掉、也不拿它當標題")
    func toolUseOnlyIsSkipped() {
        #expect(headline([text("需要你決定：示範甲", id: "m1"), toolUse(id: "m2"),
                          assistant(["type": "thinking", "thinking": "需要你看：假的"], id: "m3")])
                == decide)
        #expect(headline([toolUse(id: "m1")]) == nil)
        // 空白的 text 區塊也不算「有文字」。
        #expect(headline([text("需要你決定：示範甲", id: "m1"), text("  \n ", id: "m2")]) == decide)
    }

    @Test("同一則訊息的第二個文字區塊不蓋掉第一行")
    func laterBlockOfSameMessage() {
        #expect(headline([text("需要你決定：示範甲", id: "m1"), toolUse(id: "m1"),
                          text("接著說別的", id: "m1")]) == decide)
    }

    @Test("真人訊息清掉（字串與區塊兩種形狀、中斷標記）")
    func humanClears() {
        let before = text("需要你決定：示範甲", id: "m1")
        #expect(headline([before, user("好")]) == nil)
        #expect(headline([before, user([["type": "text", "text": "好"]])]) == nil)
        #expect(headline([before, user([["type": "text",
                                         "text": "[Request interrupted by user]"]])]) == nil)
        // 清掉之後，同一個 message id 再出現也照新的算。
        #expect(headline([before, user("好"), text("需要你決定：示範甲", id: "m1")]) == decide)
    }

    @Test("tool_result、meta、背景通知、compact 摘要都不清")
    func harnessLinesDoNotClear() {
        let before = text("需要你決定：示範甲", id: "m1")
        #expect(headline([before, toolResult]) == decide)
        #expect(headline([before, user("假的提示", extra: ["isMeta": true])]) == decide)
        #expect(headline([before, user("<task-notification>假的</task-notification>")]) == decide)
        #expect(headline([before, user("假的摘要", extra: ["isCompactSummary": true])]) == decide)
    }

    @Test("sidechain 的行不算：不更新也不清")
    func sidechainIgnored() {
        let before = text("需要你決定：示範甲", id: "m1")
        #expect(headline([before, text("需要你看：subagent 的", id: "s1", sidechain: true)])
                == decide)
        #expect(headline([before, user("subagent 的指示", extra: ["isSidechain": true])]) == decide)
    }

    // ── 接在既有的增量讀取上 ───────────────────────────────────

    func json(_ d: [String: Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: d), as: UTF8.self) + "\n"
    }

    @Test("TranscriptLedger：下一拍只讀新增的行，標記跟著更新")
    func ledgerCarriesHeadline() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-headline-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(try json(text("需要你決定：示範甲", id: "m1")).utf8).write(to: url)

        var ledger = TranscriptLedger()
        #expect(ledger.headline(of: url) == nil)            // 整個沒看到
        _ = ledger.closeTick(completion: ["s": url])
        #expect(ledger.headline(of: url) == decide)
        #expect(ledger.linesIngested == 1)

        let h = try FileHandle(forWritingTo: url)
        try h.seekToEnd()
        try h.write(contentsOf: Data(try json(user("好")).utf8))
        try h.close()
        _ = ledger.closeTick(completion: ["s": url])
        #expect(ledger.headline(of: url) == nil)
        #expect(ledger.linesIngested == 2)                  // 沒有整份重讀
    }

    // ── 忙碌時不顯示 ───────────────────────────────────────────

    @Test("BUSY 不顯示；閒置、等待、剛完成才顯示")
    func hiddenWhileBusy() {
        let finish = SessionFinish(sessionId: "s", finishedAt: Date(timeIntervalSince1970: 0),
                                   ranFor: nil)
        #expect(TurnHeadline.shown(decide, status: .busy) == nil)
        #expect(TurnHeadline.shown(decide, status: .idle) == decide)
        #expect(TurnHeadline.shown(decide, status: .finished(finish)) == decide)
        #expect(TurnHeadline.shown(nil, status: .idle) == nil)
    }
}
