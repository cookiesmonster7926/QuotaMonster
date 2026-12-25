import Foundation
import QuotaMonsterCore

/// `--render-panel --demo-quota <狀態>` 的合成資料。
///
/// 「沒有 5 小時窗口」與「有」兩種版面，一台機器只會遇到其中一種 ——
/// 沒有這個開關，另一種永遠看不到。**數字全部是編的。**
enum DemoQuota {
    static let states = ["5h", "no5h"]

    static func snapshot(_ state: String, now: Date) -> UsageSnapshot? {
        guard states.contains(state) else { return nil }
        let five = UsageWindow(percent: 37, resetsAt: now.addingTimeInterval(2 * 3600 + 14 * 60))
        return UsageSnapshot(
            fiveHour: state == "5h" ? five : nil,
            sevenDay: UsageWindow(percent: 61, resetsAt: now.addingTimeInterval(3 * 86400)),
            perModel: [:], freshness: .live, fetchedAt: now,
            hasNoFiveHourWindow: state == "no5h")
    }
}
