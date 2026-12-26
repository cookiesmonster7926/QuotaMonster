import Testing
import Foundation
@testable import QuotaMonsterCore

/// 一拍裡「哪些 transcript 的事實要留下來」（issue #27）。
///
/// ⚠️ 這裡守的是一個**只在效能上看得出來**的不變式：清理排在完成偵測補讀之前的話，
/// 檔案讀得到時，每個答案仍然是對的，只是補讀的那些每拍整份重讀〔讀碼〕。
/// 所以斷言量的是 `linesIngested`，不是答案。
@Suite("TranscriptLedger — 一拍要留哪些 transcript")
struct TranscriptLedgerTests {

    func file(_ contents: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-ledger-\(UUID().uuidString).jsonl")
        try Data(contents.utf8).write(to: url)
        return url
    }

    func append(_ text: String, to url: URL) throws {
        let h = try FileHandle(forWritingTo: url)
        try h.seekToEnd(); try h.write(contentsOf: Data(text.utf8)); try h.close()
    }

    /// 合成的真人訊息。內容是編的，只模仿形狀。
    func human(_ iso: String) -> String {
        #"{"type":"user","timestamp":""# + iso
            + #"","message":{"role":"user","content":"跑一下測試"}}"# + "\n"
    }

    static let first = "2026-01-01T00:00:00.000Z"
    static let later = "2026-01-01T01:00:00.000Z"
    static let firstAt = Date(timeIntervalSince1970: 1_767_225_600)
    static let laterAt = Date(timeIntervalSince1970: 1_767_229_200)

    @Test("⚠️ 只有完成偵測讀的那些，下一拍不可以整份重讀")
    func caughtUpTranscriptsSurviveTheTick() throws {
        // `tree` 有兄弟目錄（建樹讀得到），`bare` 沒有（只有完成偵測補讀得到）。
        let tree = try file(human(Self.first))
        let bare = try file(human(Self.first))
        var ledger = TranscriptLedger()

        for tick in 1...3 {
            _ = ledger.read(tree)
            let openings = ledger.closeTick(completion: ["T": tree, "B": bare])
            #expect(openings["T"] == .human(Self.firstAt))
            #expect(openings["B"] == .human(Self.firstAt))
            #expect(ledger.watchedCount == 2)
            #expect(ledger.linesIngested == 2, "第 \(tick) 拍重新解析了舊的行")
        }
    }

    @Test("沒有開完成偵測時，建樹讀過的那些照樣留著")
    func treeTranscriptsSurviveWithoutCompletionDetection() throws {
        let tree = try file(human(Self.first))
        var ledger = TranscriptLedger()

        for _ in 1...3 {
            _ = ledger.read(tree)
            #expect(ledger.closeTick(completion: [:]).isEmpty)
        }
        #expect(ledger.watchedCount == 1)
        #expect(ledger.linesIngested == 1)
    }

    @Test("這一拍沒有人讀的就放掉 —— session 死了之後事實不常駐")
    func deadSessionsAreForgotten() throws {
        let tree = try file(human(Self.first))
        let bare = try file(human(Self.first))
        var ledger = TranscriptLedger()
        _ = ledger.read(tree)
        _ = ledger.closeTick(completion: ["T": tree, "B": bare])
        #expect(ledger.watchedCount == 2)

        // 沒有兄弟目錄的那個死了。
        _ = ledger.read(tree)
        _ = ledger.closeTick(completion: ["T": tree])
        #expect(ledger.watchedCount == 1)

        // 剩下那個也死了。
        _ = ledger.closeTick(completion: [:])
        #expect(ledger.watchedCount == 0)
    }

    @Test("補讀是每拍都做的 —— 新的真人訊息下一拍就看得到")
    func catchUpReadsAgainEveryTick() throws {
        let bare = try file(human(Self.first))
        var ledger = TranscriptLedger()
        _ = ledger.closeTick(completion: ["B": bare])

        try append(human(Self.later), to: bare)
        let openings = ledger.closeTick(completion: ["B": bare])

        #expect(openings["B"] == .human(Self.laterAt))
        #expect(ledger.linesIngested == 2)
    }

    @Test("⚠️ 讀不到的那一拍也算讀過 —— 游標與事實不可以丟")
    func unreadableTickStillCountsAsRead() throws {
        let bare = try file(human(Self.first))
        var ledger = TranscriptLedger()
        _ = ledger.closeTick(completion: ["B": bare])

        // 移走再移回來（同一個 inode），游標留著的話就不必重讀。
        let aside = bare.appendingPathExtension("aside")
        try FileManager.default.moveItem(at: bare, to: aside)
        #expect(ledger.closeTick(completion: ["B": bare])["B"] == .human(Self.firstAt))

        try FileManager.default.moveItem(at: aside, to: bare)
        #expect(ledger.closeTick(completion: ["B": bare])["B"] == .human(Self.firstAt))
        #expect(ledger.linesIngested == 1, "讀不到那一拍把游標丟了，回來後整份重讀")
    }

    @Test("同一拍建樹讀過的，結算時不再讀第二次 —— 樹與回合起點看的是同一份")
    func treeReadIsNotRepeatedAtClose() throws {
        let tree = try file(human(Self.first))
        var ledger = TranscriptLedger()
        _ = ledger.read(tree)
        try append(human(Self.later), to: tree)

        #expect(ledger.closeTick(completion: ["T": tree])["T"] == .human(Self.firstAt))
        #expect(ledger.linesIngested == 1)
    }

    @Test("從沒讀到過的 transcript 沒有回合起點 —— 整個沒看到，不是沒有真人訊息")
    func unseenTranscriptHasNoOpening() {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-ledger-nope-\(UUID().uuidString).jsonl")
        var ledger = TranscriptLedger()
        #expect(ledger.closeTick(completion: ["B": missing])["B"] == nil)
        #expect(ledger.watchedCount == 0)
    }
}
