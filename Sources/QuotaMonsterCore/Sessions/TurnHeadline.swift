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

    public let kind: Kind
    /// 冒號後面的內容，去頭尾空白，不會是空的。
    public let text: String

    public init(kind: Kind, text: String) {
        self.kind = kind
        self.text = text
    }

    /// 這一列現在該不該帶著這個標記。在跑的那一輪還沒講完，手上那一句是上一輪的。
    /// 歸區（`PanelSections`）、畫那一行（`PanelCaption.needLine`）與 `--dump` 都問這一支。
    public static func shown(_ headline: TurnHeadline?, status: SessionRowStatus) -> TurnHeadline? {
        status == .busy ? nil : headline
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
