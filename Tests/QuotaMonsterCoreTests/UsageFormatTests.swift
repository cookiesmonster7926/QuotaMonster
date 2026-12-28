import Testing
import Foundation
@testable import QuotaMonsterCore

@Suite("TokenFormat")
struct UsageFormatTests {

    @Test("萬與億的寫法與進位", arguments: [
        (0, "0"), (7, "7"), (999, "999"), (1_000, "1,000"), (9_999, "9,999"),
        (10_000, "1 萬"), (14_999, "1 萬"), (15_000, "2 萬"), (12_340_000, "1,234 萬"),
        (99_994_999, "9,999 萬"), (99_995_000, "1.0 億"), (100_000_000, "1.0 億"),
        (1_500_000_000, "15.0 億"), (4_560_000_000, "45.6 億"),
        (9_994_999_999, "99.9 億"), (9_995_000_000, "100 億"), (10_000_000_000, "100 億"),
        (32_100_000_000, "321 億"), (1_234_500_000_000, "12,345 億"),
    ])
    func formatsCounts(_ n: Int, _ text: String) {
        #expect(TokenFormat.count(n) == text)
    }

    @Test("不知道寫 —；最大的整數不會溢位")
    func unknownAndHuge() {
        #expect(TokenFormat.count(nil) == "—")
        #expect(TokenFormat.count(Int.max).hasSuffix(" 億"))
    }

    @Test("K／M／B 的寫法與進位", arguments: [
        (0, "0"), (7, "7"), (999, "999"), (1_000, "1.0K"), (1_049, "1.0K"), (1_050, "1.1K"),
        (9_999, "10.0K"), (10_000, "10.0K"), (64_290, "64.3K"),
        (999_949, "999.9K"), (999_950, "1.0M"), (1_000_000, "1.0M"), (64_290_000, "64.3M"),
        (999_949_999, "999.9M"), (999_950_000, "1.0B"), (8_160_000_000, "8.2B"),
        (22_300_000_000, "22.3B"), (999_950_000_000, "1,000.0B"), (1_234_500_000_000, "1,234.5B"),
    ])
    func formatsShortCounts(_ n: Int, _ text: String) {
        #expect(TokenFormat.count(n, unit: .kmb) == text)
    }

    @Test("K／M／B：不知道寫 —；最大的整數不會溢位")
    func shortUnknownAndHuge() {
        #expect(TokenFormat.count(nil, unit: .kmb) == "—")
        #expect(TokenFormat.count(Int.max, unit: .kmb) == "9,223,372,036.9B")
    }

    @Test("單位的名字與預設")
    func unitLabels() {
        #expect(TokenUnit.standard == .wanYi)
        #expect(TokenUnit.allCases.map(\.label) == ["萬／億", "K／M／B"])
        #expect(ProjectGroupingMode.standard == .repository)
        #expect(ProjectGroupingMode.allCases.map(\.label) == ["依 repo", "依資料夾"])
    }

    @Test("百分比：不足 1% 寫 <1%，合計 0 寫 —", arguments: [
        (96, 100, "96%"), (1, 100, "1%"), (1, 1000, "<1%"), (99, 10_000, "<1%"),
        (0, 10, "0%"), (0, 0, "—"), (5, 0, "—"), (2, 3, "67%"), (10, 10, "100%"),
    ])
    func formatsPercent(_ part: Int, _ whole: Int, _ text: String) {
        #expect(TokenFormat.percent(part, of: whole) == text)
    }

    @Test("不是全部就最多寫 99%", arguments: [
        (995, 1_000, "99%"), (999_999, 1_000_000, "99%"), (1_000, 1_000, "100%"), (994, 1_000, "99%"),
    ])
    func neverRoundsUpToAll(_ part: Int, _ whole: Int, _ text: String) {
        #expect(TokenFormat.percent(part, of: whole) == text)
    }
}
