import Foundation

/// 一份母 transcript 裡「最後一則 assistant 文字訊息」的標記（`TurnHeadline`）。
///
/// 往前掃的時候順手記（掛在 `TranscriptFacts` 上），不另外讀檔。
///
/// - 每遇到一則有文字的 assistant 訊息就更新；那一則不是固定句型 → nil，不沿用更早的。
/// - 只有 `tool_use`／`thinking` 的：不清掉、也不拿它當標記，但記下「之後又動了」
///   （`TurnHeadline.Turn.movedOn`）。
/// - 那一則的 `stop_reason` 是 `end_turn`、之後沒有新活動 → `.ended`。
/// - 真人訊息 → nil：新的回合開始了，舊的那一句不再成立。「真人」的判準只有一份
///   （`TurnCompletionReader.isHuman`），`tool_result`、meta、背景通知都不清。
/// - sidechain 的行整行不看。
/// - API 錯誤的合成訊息（`isApiErrorMessage`，或 `message.model` 是 `<synthetic>`）整行不看：
///   那是 Claude Code 自己寫的，不是一則回覆，不更新、不清掉、也不算「之後又動了」。
///
/// ⚠️ 忙不忙不在這裡判斷，畫不畫由 `TurnHeadline.shown` 決定。
public struct ReplyHeadline: Equatable, Sendable {

    public private(set) var headline: TurnHeadline?
    /// 決定了 `headline` 的那一則訊息。一則訊息會拆成好幾行（一行一個區塊），
    /// 「第一個非空行」在它的第一個文字區塊裡。
    private var messageId: String?

    public init() {}

    public mutating func ingest(_ d: [String: Any]) {
        guard d["isSidechain"] as? Bool != true else { return }
        if TurnCompletionReader.isHuman(d) {
            headline = nil
            messageId = nil
            return
        }
        guard d["type"] as? String == "assistant",
              let message = d["message"] as? [String: Any],
              let blocks = message["content"] as? [[String: Any]],
              d["isApiErrorMessage"] as? Bool != true,
              message["model"] as? String != "<synthetic>" else { return }
        let id = message["id"] as? String
        // 同一則訊息的其他行：不蓋掉第一行，也不算「之後的活動」。
        if let id, id == messageId { return }
        let texts = blocks.lazy.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
        guard let text = texts.first(where: { $0.contains { !$0.isWhitespace } }) else {
            headline?.turn = .movedOn
            return
        }
        messageId = id
        headline = TurnHeadline.parse(text)
        headline?.messageId = id
        // 〔實測，唯讀掃最近 60 份 transcript、499 則含文字的訊息〕同一則訊息的
        // 各行 `stop_reason` 一致（tool_use 295、end_turn 204），所以看這一行就夠。
        if message["stop_reason"] as? String == "end_turn" { headline?.turn = .ended }
    }
}
