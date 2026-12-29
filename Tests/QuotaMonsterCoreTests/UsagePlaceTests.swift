import Testing
import Foundation
@testable import QuotaMonsterCore

/// 撞名專案的「上層路徑」要跟著到頁面的每一個地方。資料全部是編的。
@Suite("用量頁的上層路徑")
struct UsagePlaceTests {
    private typealias F = UsageFixture

    private static func page(_ records: [TokenRecord], scope: UsageScope = .all) -> UsagePage {
        F.book(records).page(scope: scope, now: F.date("2025-03-20", 15))
    }

    private static let twins = [
        F.record("2025-03-20", 30, cwd: "/demo/work/api"),
        F.record("2025-03-20", 20, cwd: "/demo/play/api"),
        F.record("2025-03-20", 10, cwd: "/demo/solo"),
    ]

    @Test("左欄與單日卡：名字與上層路徑分開給，完整寫法接得起來")
    func rowsAndDayCard() throws {
        let p = Self.page(Self.twins)
        #expect(p.projects.map(\.name) == ["api", "api", "solo"])
        #expect(p.projects.map(\.place) == ["work", "play", nil])
        #expect(p.projects.map(\.fullName) == ["api，在 work", "api，在 play", "solo"])
        #expect(p.allRow.place == nil && p.allRow.fullName == "全部專案")
        let card = try #require(p.dayCard)
        #expect(card.projects.map(\.name) == ["api", "api", "solo"])
        #expect(card.projects.map(\.place) == ["work", "play", nil])
        #expect(card.projects.map(\.fullName) == ["api，在 work", "api，在 play", "solo"])
    }

    @Test("頁首：只有第一格、只有撞名的專案帶上層路徑")
    func tile() {
        let one = Self.page(Self.twins, scope: .project("/demo/play/api"))
        #expect(one.total.title == "api")
        #expect(one.total.place == "play")
        #expect([one.month, one.week, one.today].allSatisfy { $0.place == nil })
        #expect(Self.page(Self.twins).total.place == nil)
        #expect(Self.page(Self.twins, scope: .project("/demo/solo")).total.place == nil)
    }

    @Test("同名、同量的專案，單日卡照上層路徑排，每次都一樣")
    func dayCardTies() throws {
        let places = ["a", "b", "c", "d", "e"]
        let records = places.reversed().map { F.record("2025-03-20", 5, cwd: "/demo/\($0)/api") }
        let card = try #require(Self.page(records).dayCard)
        #expect(card.projects.map(\.place) == places)
    }
}
