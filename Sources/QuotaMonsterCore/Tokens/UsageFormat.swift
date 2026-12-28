import Foundation

/// token 數量用哪一套單位寫。使用者在設定頁選。
public enum TokenUnit: String, Equatable, Sendable, Codable, CaseIterable {
    case wanYi, kmb

    public static let standard: TokenUnit = .wanYi

    public var label: String {
        switch self {
        case .wanYi: "萬／億"
        case .kmb: "K／M／B"
        }
    }
}

/// token 數量與百分比的寫法，全 app 共用這一支。不跟系統語系走。
///
/// （`ContextPressure` 的「13 萬／40 萬」是另一件事：context 視窗大小、無條件捨去、只有萬，沒有改它。）
public enum TokenFormat {

    /// 單位**沒有預設值**：漏傳要是編譯錯誤，不是悄悄寫成萬／億。nil ＝ 不知道。
    ///
    /// - `wanYi`：不到一萬照寫（`9,999`）；萬取整數（`1,234 萬`）；不到一百億取一位小數
    ///   （`45.6 億`），再大取整數（`321 億`）。
    /// - `kmb`：不到一千照寫；K、M、B 一律一位小數（`9.9K`、`64.3M`、`1,234.5B`）。
    ///
    /// 一律四捨五入，而且用**進位後**的值決定單位，
    /// 所以不會出現「10,000 萬」「100.0 億」「1000.0K」。
    public static func count(_ n: Int?, unit: TokenUnit) -> String {
        guard let n else { return "—" }
        if unit == .kmb { return short(n) }
        if n < 10_000 { return grouped(n) }
        // 不用「先加一半再除」：很大的數會溢位。
        func rounded(_ unit: Int) -> Int { n / unit + (n % unit >= unit / 2 ? 1 : 0) }
        let tenThousands = rounded(10_000)
        if tenThousands < 10_000 { return "\(grouped(tenThousands)) 萬" }
        let tenths = rounded(10_000_000)
        if tenths < 1000 { return "\(tenths / 10).\(tenths % 10) 億" }
        return "\(grouped(rounded(100_000_000))) 億"
    }

    /// `96%`。有用到但不足 1% 寫 `<1%`，不是全部就最多寫 `99%`；`whole` 是 0 寫「—」。
    public static func percent(_ part: Int, of whole: Int) -> String {
        guard whole > 0 else { return "—" }
        guard part > 0 else { return "0%" }
        let share = Double(part) / Double(whole)
        if share < 0.01 { return "<1%" }
        let rounded = Int((share * 100).rounded())
        return "\(part < whole ? min(rounded, 99) : rounded)%"
    }

    /// 整數運算（不經過浮點）：取到一位小數，進位後滿 1000.0 就升一級。
    private static func short(_ n: Int) -> String {
        if n < 1000 { return grouped(n) }
        func tenths(_ unit: Int) -> Int {
            let step = unit / 10
            return n / step + (n % step >= step / 2 ? 1 : 0)
        }
        for (unit, suffix) in [(1_000, "K"), (1_000_000, "M")] {
            let value = tenths(unit)
            if value < 10_000 { return "\(value / 10).\(value % 10)\(suffix)" }
        }
        let value = tenths(1_000_000_000)
        return "\(grouped(value / 10)).\(value % 10)B"
    }

    private static func grouped(_ n: Int) -> String {
        var text = String(n)
        var i = text.count - 3
        while i > 0 {
            text.insert(",", at: text.index(text.startIndex, offsetBy: i))
            i -= 3
        }
        return text
    }
}
