import Foundation

// 用量頁與面板要的所有型別。字串都在這裡算好，畫面只排版。
// 「nil／—」＝不知道（還沒開始記）；「0」＝有在記、但沒有用。

/// 頁面看的是全部、還是某一個專案。
public enum UsageScope: Hashable, Sendable {
    case all
    /// 專案識別；nil ＝ 那些訊息沒寫 `cwd`。
    case project(String?)
}

/// 頂上四格的一格。
public struct UsageTile: Equatable, Sendable {
    /// 第一格是範圍名稱（「全部專案」或專案名）。
    public let title: String
    /// 只有第一格在看撞名的專案時有。
    public var place: String? = nil
    /// 大字。第一格帶「 token」。
    public let value: String
    /// `value` 背後的數字；nil ＝ 不知道。
    public let amount: Int?
    /// 小字。
    public let note: String
}

/// 左欄一列。
public struct UsageProjectRow: Equatable, Sendable {
    public let scope: UsageScope
    public let name: String
    public var place: String? = nil
    public var fullName: String { UsageBook.fullName(name, in: place) }
    /// 近 30 天。nil ＝ 這 30 天一天都沒看過。
    public let month: Int?
    public let monthText: String
    /// 歷來總量。
    public let total: Int
    /// 近 30 天的長條高度（0…1，由舊到新，平方根，這一列自己的最高＝1）。nil ＝ 還沒開始記。
    public let bars: [Double?]
}

public enum UsageHeatState: Equatable, Sendable {
    /// 今天之後。
    case future
    /// 整本帳最早那一天之前（還沒開始記）。
    case beforeRecords
    /// 手上的結果沒看過這一天（最後一次更新在它之前）。不知道有沒有用。
    case unseen
    /// 有在記、那天沒有用。
    case unused
    /// 1（少）…4（多）。分級規則見 `UsageHeatmap`。
    case used(Int)
}

public struct UsageHeatCell: Equatable, Sendable {
    /// 那一天的開始。
    public let date: Date
    /// 幾號。
    public let day: Int
    /// `.future`／`.beforeRecords`／`.unseen` 是 nil，`.unused` 是 0。
    public let total: Int?
    public let state: UsageHeatState
}

public struct UsageMonthLabel: Equatable, Sendable {
    /// 第幾欄（0 是最左）。
    public let column: Int
    /// 「8月」。
    public let text: String
}

/// 以週為欄、週日在最上面的日期熱圖。
///
/// 分級：拿這個範圍（全部、或選到的那個專案自己）歷來**有用量**的日子，由小到大排成
/// `v[0..<n]`，三個切點是 `v[n/4]`、`v[n/2]`、`v[n*3/4]`（整數除法）。某天的級數＝
/// 1＋「小於等於它的切點個數」。所以只有一天有用量時那天是第 4 級。
/// 切點看歷來全部，不是畫面上這 21 週：翻頁時同一天的顏色不會變。
public struct UsageHeatmap: Equatable, Sendable {
    public static let weekCount = 21

    /// `columns[週][星期]`：由舊到新，每欄 7 格，第 0 格是週日。
    public let columns: [[UsageHeatCell]]
    public let months: [UsageMonthLabel]
    /// 「8 月–12 月」；不在今年時帶年份。
    public let title: String
    /// 0 ＝ 含這一週的那一段，1 ＝ 再往前 21 週。超出範圍的要求會夾回來。
    public let page: Int
    public let canGoOlder: Bool
    public let canGoNewer: Bool
}

/// 分段橫條的一段。
public enum UsageShareKind: Hashable, Sendable {
    case cacheRead
    /// 寫入快取＋新輸入。
    case cacheWriteAndInput
    case output
    case subagent
    case mainThread
    case family(TokenModelFamily)
}

public struct UsageShare: Equatable, Sendable {
    public let kind: UsageShareKind
    public let label: String
    public let amount: Int
    public let amountText: String
    /// 「96%」、「<1%」；合計是 0 時「—」。
    public let percentText: String
    /// 0…1；合計是 0 時 0。
    public let fraction: Double
}

/// 24 小時。
public struct UsageHours: Equatable, Sendable {
    /// 固定 24 格。
    public let totals: [Int]
    /// 固定 24 格，0…1（照實際比例，最高＝1；全部是 0 就都是 0）。
    public let heights: [Double]
    /// 固定 24 格，每一格數量的寫法（停留說明用）。
    public let amountTexts: [String]
}

public struct UsageTopProject: Equatable, Sendable {
    public let scope: UsageScope
    public let name: String
    public var place: String? = nil
    public var fullName: String { UsageBook.fullName(name, in: place) }
    public let total: Int
    public let totalText: String
    /// 0…1，相對第一名。
    public let fraction: Double
}

/// 右上的單日卡。
public struct UsageDayCard: Equatable, Sendable {
    public let date: Date
    /// 「3 月 19 日 週三」。
    public let title: String
    public let total: Int
    public let totalText: String
    /// 範圍是全部時：前 5 個專案。單一專案時是空的。
    public let projects: [UsageTopProject]
    /// 單一專案時：家族分佈（只列有用到的）。全部時是空的。
    public let families: [UsageShare]
    /// 單一專案時：subagent、主線。全部時是空的。
    public let who: [UsageShare]
    public let hours: UsageHours
}

public struct UsageDailySegment: Equatable, Sendable {
    public let family: TokenModelFamily
    public let amount: Int
    /// 相對最高那天的總量。
    public let fraction: Double
}

public struct UsageDailyBar: Equatable, Sendable {
    public let date: Date
    /// nil ＝ 還沒開始記，或沒看過（`isUnseen`）。
    public let total: Int?
    /// 由上而下的堆疊順序（`UsageFamilies.order`），只列有用到的。
    public let segments: [UsageDailySegment]
    /// 手上的結果沒看過這一天。
    public var isUnseen = false
}

public struct UsageLegendItem: Equatable, Sendable {
    public let family: TokenModelFamily
    public let label: String
}

/// 每日用量（近 30 天，實際比例）。
public struct UsageDaily: Equatable, Sendable {
    /// 固定 30 天，由舊到新，最後一個是今天。
    public let days: [UsageDailyBar]
    /// 這 30 天有出現的家族。
    public let legend: [UsageLegendItem]
    /// 最高那天在 `days` 的位置（同高取最近的）；30 天都沒有用量是 nil。
    public let peakIndex: Int?
    /// 「最高 45.6 億」。
    public let peakText: String?
    /// 左、中、右三個刻度：「2/19」「3/6」「今天」。
    public let axisLabels: [String]
}

public struct UsagePage: Equatable, Sendable {
    /// 實際畫的範圍（要求的專案不在帳裡時退回 `.all`）。
    public let scope: UsageScope
    public let total: UsageTile
    public let month: UsageTile
    public let week: UsageTile
    public let today: UsageTile
    /// 左欄第一列「全部專案」。
    public let allRow: UsageProjectRow
    /// 左欄其他列，不設上限。
    public let projects: [UsageProjectRow]
    public let heatmap: UsageHeatmap
    /// nil ＝ 這個範圍一天都沒有用量、又沒有指定日子。
    public let dayCard: UsageDayCard?
    public let daily: UsageDaily
    /// 一天裡什麼時候用（近 30 天）。
    public let hours: UsageHours
    /// 幾種 token（近 30 天）：重讀快取、寫入快取＋新輸入、模型輸出。
    public let kinds: [UsageShare]
    /// 誰用的（近 30 天）：subagent、主線。
    public let who: [UsageShare]
}

/// 面板的用量小區塊。
public struct UsagePanelSummary: Equatable, Sendable {
    /// 帳本裡有沒有今天以前的紀錄。跟「這 7 天有沒有數字」是兩件事：資料太舊時那 7 天全沒看過。
    public let hasRecords: Bool
    public let today: Int?
    public let todayText: String
    /// 這 7 天（含今天）。
    public let week: Int?
    public let weekText: String
    /// 近 14 天的長條高度（平方根，最高＝1），由舊到新。nil ＝ 還沒開始記。
    public let bars: [Double?]
}

public enum UsageFamilies {
    /// 圖例與堆疊的順序。
    public static let order: [TokenModelFamily] = [.opus, .sonnet, .fable, .haiku, .other]

    public static func label(_ family: TokenModelFamily) -> String {
        switch family {
        case .opus: "Opus"
        case .sonnet: "Sonnet"
        case .fable: "Fable"
        case .haiku: "Haiku"
        case .other: "其他"
        }
    }
}
