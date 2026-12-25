import Foundation

/// 一輪回覆第一行的固定標記：「需要你決定：…」「需要你看：…」「不需要你：…」。
///
/// 這是使用者自己定給 Claude 的回覆格式，不是 Claude Code 的功能 —— 沒有照這個格式寫的
/// 回覆一律是「不知道」（nil），不從內容猜。
public struct TurnHeadline: Equatable, Sendable {

    /// ⚠️ 「不需要你」那一格**不叫 `none`**：那會與 `Optional.none` 同名，
    /// `headline?.kind == .none` 比到的是「沒有 headline」（不知道），不是「不需要你」。
    public enum Kind: Equatable, Sendable {
        /// 需要你決定。
        case decide
        /// 需要你看。
        case look
        /// 不需要你。
        case noNeed
    }

    /// transcript 對「這句之後那一輪怎麼了」說了什麼（`ReplyHeadline` 填）。
    public enum Turn: Equatable, Sendable {
        /// 這句所在的訊息是最後一則 assistant 訊息、`stop_reason` 是 `end_turn`：
        /// 回合確實停在這句話上。**正面證據**。
        case ended
        /// 這句之後又有 assistant 活動（文字、`tool_use`、`thinking`）：已經往下做了。
        case movedOn
        /// 兩邊都沒有證據（例如這則訊息接著就要呼叫工具）。
        case unsettled
    }

    public let kind: Kind
    /// 冒號後面的內容，去頭尾空白，不會是空的。
    public let text: String
    public var turn: Turn

    public init(kind: Kind, text: String, turn: Turn = .unsettled) {
        self.kind = kind
        self.text = text
        self.turn = turn
    }

    /// 這一列現在該不該帶著這個標記。
    /// 歸區（`PanelSections`）、畫那一行（`PanelCaption.needLine`）與 `--dump` 都問這一支。
    ///
    /// ⚠️ **transcript 的正面證據壓過註冊表的 status。** 註冊表是黏著的（規矩 21）：
    /// 講完好一陣子仍報 busy／shell，而完成標記只活 10 分鐘 —— 只看 status 的話，
    /// 還沒回答的「需要你決定」會在標記過期後從面板上消失。
    public static func shown(_ headline: TurnHeadline?, status: SessionRowStatus) -> TurnHeadline? {
        switch headline?.turn {
        case nil, .movedOn?: return nil
        case .ended?:        return headline
        // 兩邊都沒有證據：退回看 status，在跑的那一輪還沒講完。
        case .unsettled?:    return status == .busy ? nil : headline
        }
    }

    /// Rex pane 狀態是第二個證據：pane 是 working → 「要你決定／要你看」不算數。
    /// done／idle／blocked 不改變 transcript 的判斷；不知道（沒有 pane、`rexStale`）也一樣。
    ///
    /// ⚠️ 「不需要你」不拿掉：它不畫字，作用是讓剛完成的列**不**進「需要你」。
    public static func unlessPaneWorking(_ headline: TurnHeadline?,
                                         placement: SessionPlacement?) -> TurnHeadline? {
        guard headline?.kind != .noNeed, let placement, !placement.rexStale,
              placement.rexPane?.state == .working
        else { return headline }
        return nil
    }

    private static let labels: [(String, Kind)] = [
        ("需要你決定", .decide), ("需要你看", .look), ("不需要你", .noNeed),
    ]

    /// 只看第一行。開頭允許空白、`>` 與 `**`；冒號全形半形都認。
    /// 不是那三個開頭、或冒號後面沒有東西 → nil。
    public static func parse(_ firstLine: String) -> TurnHeadline? {
        var rest = Substring(firstLine).drop(while: \.isWhitespace).prefix { !$0.isNewline }
        var boldOpen = false
        while true {
            if rest.hasPrefix("**") {
                rest = rest.dropFirst(2)
                boldOpen.toggle()
            } else if let c = rest.first, c == ">" || c.isWhitespace {
                rest = rest.dropFirst()
            } else {
                break
            }
        }
        guard let (label, kind) = labels.first(where: { rest.hasPrefix($0.0) }) else { return nil }
        rest = rest.dropFirst(label.count)
        // 「**需要你看**：」—— 粗體在冒號之前就收掉了。
        if boldOpen, rest.hasPrefix("**") {
            rest = rest.dropFirst(2)
            boldOpen = false
        }
        guard let colon = rest.first, colon == "：" || colon == ":" else { return nil }
        var text = String(rest.dropFirst())
        // 「**需要你看：**…」或「**需要你看：…**」—— 收尾的那一組不屬於內文。
        if boldOpen, let closing = text.range(of: "**") {
            text.removeSubrange(closing)
        }
        text = text.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : TurnHeadline(kind: kind, text: text)
    }
}
