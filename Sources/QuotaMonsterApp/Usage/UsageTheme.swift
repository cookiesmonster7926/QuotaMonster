import SwiftUI
import QuotaMonsterCore

/// 用量頁的顏色。照樣張；Haiku 與「其他」樣張沒有，另外挑的。
///
/// 五色用深底 `1E1E1E` 驗過（所有兩兩組合，含色覺異常模擬）。顏色跟著家族走，不跟名次。
enum UsageTheme {
    static let blue = hex(0x338CED)
    static let green = hex(0x00A888)
    static let orange = hex(0xE76624)
    static let purple = hex(0x884DCB)
    static let rose = hex(0xAC5371)
    /// 熱圖四級，少到多。
    static let ramp = [hex(0x17365C), hex(0x20569B), blue, hex(0x9BCBFF)]
    static let emptyCell = Color.white.opacity(0.07)
    static let dayCard = Color.white.opacity(0.06)
    /// 最不重要的小字，跟工單頁同一個。
    static let quiet = TicketsTheme.quiet

    static func family(_ family: TokenModelFamily) -> Color {
        switch family {
        case .opus: blue
        case .sonnet: green
        case .fable: orange
        case .haiku: purple
        case .other: rose
        }
    }

    static func share(_ kind: UsageShareKind) -> Color {
        switch kind {
        case .cacheRead, .subagent: blue
        case .cacheWriteAndInput, .mainThread: green
        case .output: orange
        case .family(let model): family(model)
        }
    }

    static func hex(_ value: UInt32) -> Color {
        Color(.sRGB, red: Double(value >> 16 & 0xFF) / 255, green: Double(value >> 8 & 0xFF) / 255,
              blue: Double(value & 0xFF) / 255)
    }
}
