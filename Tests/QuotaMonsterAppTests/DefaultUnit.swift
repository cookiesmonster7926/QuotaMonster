import Foundation
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

// 出貨的程式碼沒有單位的預設值（漏傳要是編譯錯誤）。這裡的捷徑只給測試用：
// 不是在驗單位的那些測試一律看預設的萬／億。

extension TokenFormat {
    static func count(_ n: Int?) -> String { count(n, unit: .standard) }
}

extension TicketsText {
    static func tokens(_ n: Int?, partial: Bool) -> String {
        tokens(n, partial: partial, unit: .standard)
    }
}

extension UsagePageModel {
    func show(book: UsageBook?, status: UsagePageStatus, now: Date) {
        show(book: book, status: status, now: now, unit: .standard)
    }
}

extension TicketsPageView {
    init(page: BoardPage?, state: TicketsPageState) {
        self.init(page: page, state: state, unit: .standard)
    }
}
