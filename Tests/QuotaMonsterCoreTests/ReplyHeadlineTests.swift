import Testing
import Foundation
@testable import QuotaMonsterCore

/// 面板「回覆第一行」的取法。fixture 只模仿形狀，內容全部是編的。
@Suite("ReplyHeadline —— 最後一則 assistant 文字訊息的標記")
struct ReplyHeadlineTests {

    // ── 合成的 transcript 行 ───────────────────────────────────

    /// 一行一個區塊，同一則訊息的幾行共用 `id`（真實 transcript 的形狀）。
    /// `stop` ＝ `message.stop_reason`，同一則訊息的每一行都帶同一個值。
    func assistant(_ block: [String: Any], id: String, sidechain: Bool = false,
                   stop: String? = nil) -> [String: Any] {
        var message: [String: Any] = ["id": id, "role": "assistant", "content": [block]]
        if let stop { message["stop_reason"] = stop }
        return ["type": "assistant", "isSidechain": sidechain, "message": message]
    }

    func text(_ s: String, id: String, sidechain: Bool = false,
              stop: String? = nil) -> [String: Any] {
        assistant(["type": "text", "text": s], id: id, sidechain: sidechain, stop: stop)
    }

    func toolUse(id: String, stop: String? = nil) -> [String: Any] {
        assistant(["type": "tool_use", "id": "toolu_fake", "name": "Fake", "input": [:]],
                  id: id, stop: stop)
    }

    func thinking(id: String, stop: String? = nil) -> [String: Any] {
        assistant(["type": "thinking", "thinking": "需要你看：假的"], id: id, stop: stop)
    }

    func user(_ content: Any, extra: [String: Any] = [:]) -> [String: Any] {
        var d: [String: Any] = ["type": "user", "message": ["role": "user", "content": content]]
        for (k, v) in extra { d[k] = v }
        return d
    }

    var toolResult: [String: Any] {
        user([["type": "tool_result", "tool_use_id": "toolu_fake", "content": "假的輸出"]])
    }

    /// 不比訊息 id（`messageId()` 那一則另外看）。
    func headline(_ lines: [[String: Any]]) -> TurnHeadline? {
        var r = ReplyHeadline()
        for l in lines { r.ingest(l) }
        var out = r.headline
        out?.messageId = nil
        return out
    }

    @Test("帶著說這句的那一則訊息的 id；同一則的其他行不換")
    func messageId() {
        var r = ReplyHeadline()
        r.ingest(text("需要你決定：示範甲", id: "m1"))
        r.ingest(text("後面的細節", id: "m1"))
        #expect(r.headline?.messageId == "m1")
        r.ingest(text("需要你決定：示範甲", id: "m2"))
        #expect(r.headline?.messageId == "m2")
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

    /// 內容留著（不拿 tool_use／thinking 當標題），但記下「之後又動了」——
    /// 畫不畫由 `TurnHeadline.shown` 決定。
    var decideMovedOn: TurnHeadline {
        TurnHeadline(kind: .decide, text: "示範甲", turn: .movedOn)
    }

    var decideEnded: TurnHeadline {
        TurnHeadline(kind: .decide, text: "示範甲", turn: .ended)
    }

    @Test("只有 tool_use 或 thinking 的訊息：標題不清掉、也不拿它當標題")
    func toolUseOnlyIsSkipped() {
        #expect(headline([text("需要你決定：示範甲", id: "m1"), toolUse(id: "m2"),
                          thinking(id: "m3")])
                == decideMovedOn)
        #expect(headline([toolUse(id: "m1")]) == nil)
        // 空白的 text 區塊也不算「有文字」。
        #expect(headline([text("需要你決定：示範甲", id: "m1"), text("  \n ", id: "m2")])
                == decideMovedOn)
    }

    // ── 那一輪停在哪裡 ─────────────────────────────────────────

    @Test("end_turn 而且之後沒有新活動 → ended")
    func endTurnIsEnded() {
        #expect(headline([text("需要你決定：示範甲", id: "m1", stop: "end_turn")]) == decideEnded)
        // thinking 與 text 是同一則訊息的兩行，不算「之後的活動」。
        #expect(headline([thinking(id: "m1", stop: "end_turn"),
                          text("需要你決定：示範甲", id: "m1", stop: "end_turn")]) == decideEnded)
        #expect(headline([text("需要你決定：示範甲", id: "m1", stop: "end_turn"),
                          text("第二個區塊", id: "m1", stop: "end_turn")]) == decideEnded)
    }

    @Test("end_turn 之後別的訊息有 text、tool_use 或 thinking → 不再是 ended")
    func laterActivityMovesOn() {
        let asked = text("需要你決定：示範甲", id: "m1", stop: "end_turn")
        #expect(headline([asked, toolUse(id: "m2", stop: "tool_use")]) == decideMovedOn)
        #expect(headline([asked, thinking(id: "m2")]) == decideMovedOn)
        // 有文字的新訊息照舊換掉標題。
        #expect(headline([asked, text("好的", id: "m2", stop: "end_turn")]) == nil)
    }

    @Test("stop_reason 不是 end_turn（或沒有）→ unsettled，不是 ended")
    func otherStopReasonsAreUnsettled() {
        #expect(headline([text("需要你決定：示範甲", id: "m1", stop: "tool_use"),
                          toolUse(id: "m1", stop: "tool_use")])?.turn == .unsettled)
        #expect(headline([text("需要你決定：示範甲", id: "m1")])?.turn == .unsettled)
        #expect(headline([text("需要你決定：示範甲", id: "m1", stop: "max_tokens")])?.turn
                == .unsettled)
    }

    @Test("sidechain 與 harness 注入的行不算新活動")
    func harnessLinesStayEnded() {
        let asked = text("需要你決定：示範甲", id: "m1", stop: "end_turn")
        #expect(headline([asked, assistant(["type": "tool_use", "id": "t", "name": "F",
                                            "input": [:]], id: "s1", sidechain: true)])
                == decideEnded)
        #expect(headline([asked, user("<task-notification>假的</task-notification>")])
                == decideEnded)
    }

    // ── 畫不畫 ─────────────────────────────────────────────────

    @Test("ended 不管註冊表報什麼都顯示；movedOn 一律不顯示")
    func shownFollowsTranscript() {
        let finish = SessionFinish(sessionId: "s", finishedAt: Date(timeIntervalSince1970: 0),
                                   ranFor: nil)
        for status in [SessionRowStatus.busy, .idle, .finished(finish)] {
            #expect(TurnHeadline.shown(decideEnded, status: status) == decideEnded)
            #expect(TurnHeadline.shown(decideMovedOn, status: status) == nil)
        }
    }

    // ── API 錯誤的合成訊息 ─────────────────────────────────────

    /// Claude Code 在 API 出錯時自己寫進 transcript 的一行。形狀照抄、內容是編的：
    /// `isApiErrorMessage`、`model` 是 `<synthetic>`、`stop_reason` 是 `stop_sequence`。
    /// 兩個記號分開給，才看得出各自守不守得住。
    func apiError(_ s: String, id: String, flag: Bool = true,
                  model: String = "<synthetic>") -> [String: Any] {
        var d = text(s, id: id, stop: "stop_sequence")
        if flag { d["isApiErrorMessage"] = true }
        var message = d["message"] as? [String: Any] ?? [:]
        message["model"] = model
        d["message"] = message
        return d
    }

    @Test("合成訊息整行不看：標題與那一輪的狀態都不變",
          arguments: [(true, "<synthetic>"), (true, "claude-fake"), (false, "<synthetic>")])
    func syntheticLineIgnored(flag: Bool, model: String) {
        let asked = text("需要你決定：示範甲", id: "m1", stop: "end_turn")
        let error = apiError("假的錯誤訊息", id: "e1", flag: flag, model: model)
        #expect(headline([asked, error]) == decideEnded)
        #expect(headline([asked, toolUse(id: "m2"), error]) == decideMovedOn)
        // 長得像固定句型也不拿它當標題。
        #expect(headline([apiError("需要你看：假的", id: "e2", flag: flag, model: model)]) == nil)
        // 不佔掉「目前是哪一則訊息」：之後同 id 的真訊息照常看。
        #expect(headline([apiError("假的錯誤訊息", id: "m1", flag: flag, model: model), asked])
                == decideEnded)
    }

    @Test("isApiErrorMessage 是 false 的一般訊息照常更新")
    func ordinaryLineStillCounts() {
        var d = text("需要你看：示範乙", id: "m2", stop: "end_turn")
        d["isApiErrorMessage"] = false
        var message = d["message"] as? [String: Any] ?? [:]
        message["model"] = "claude-fake"
        d["message"] = message
        #expect(headline([text("需要你決定：示範甲", id: "m1"), d])
                == TurnHeadline(kind: .look, text: "示範乙", turn: .ended))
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
        #expect(ledger.headline(of: url)?.text == decide.text)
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
