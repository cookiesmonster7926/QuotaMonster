import Foundation
@testable import QuotaMonsterCore

// 出貨的程式碼沒有單位的預設值（漏傳要是編譯錯誤）。這裡的捷徑只給測試用：
// 不是在驗單位的那些測試一律看預設的萬／億。

extension TokenFormat {
    static func count(_ n: Int?) -> String { count(n, unit: .standard) }
}

extension UsageBook {
    func page(scope: UsageScope = .all, selectedDay: Date? = nil, heatPage: Int = 0,
              now: Date) -> UsagePage {
        page(scope: scope, selectedDay: selectedDay, heatPage: heatPage, now: now, unit: .standard)
    }

    func panelSummary(now: Date) -> UsagePanelSummary { panelSummary(now: now, unit: .standard) }

    // 出貨的程式碼也一定要傳「資料是什麼時候的」；沒在驗新舊的測試＝結果是剛剛更新的。
    func page(scope: UsageScope = .all, selectedDay: Date? = nil, heatPage: Int = 0,
              now: Date, unit: TokenUnit) -> UsagePage {
        page(scope: scope, selectedDay: selectedDay, heatPage: heatPage, now: now, updatedAt: now,
             unit: unit)
    }

    func panelSummary(now: Date, unit: TokenUnit) -> UsagePanelSummary {
        panelSummary(now: now, updatedAt: now, unit: unit)
    }
}
