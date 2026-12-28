import Testing
import Foundation
@testable import QuotaMonsterCore

/// 用量頁的測試共用的編造資料。
enum UsageFixture {
    static func calendar(_ zone: String) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: zone)!
        return c
    }
    static let taipei = calendar("Asia/Taipei")
    static let home = "/demo/home"
    static let alpha = "/demo/work/alpha"
    static let beta = "/demo/work/beta"

    /// "2025-03-04" 在那個時區的某個整點。
    static func date(_ day: String, _ hour: Int = 12, _ calendar: Calendar = taipei) -> Date {
        let p = day.split(separator: "-").compactMap { Int($0) }
        return calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2], hour: hour))!
    }

    static func record(_ day: String, _ output: Int = 0, cwd: String? = alpha, hour: Int = 12,
                       model: String? = "claude-opus-demo", subagent: Bool = false,
                       input: Int = 0, cacheCreation: Int = 0, cacheRead: Int = 0,
                       calendar: Calendar = taipei) -> TokenRecord {
        TokenRecord(messageID: UUID().uuidString, requestID: "req",
                    timestampMillis: Int64(date(day, hour, calendar).timeIntervalSince1970 * 1000),
                    cwd: cwd, model: model, isSubagent: subagent,
                    counts: TokenCounts(input: input, cacheCreation: cacheCreation,
                                        cacheRead: cacheRead, output: output))
    }

    static func ledger(_ records: [TokenRecord]) -> TokenLedger {
        var ledger = TokenLedger()
        for record in records { ledger.add(record) }
        return ledger
    }

    static func book(_ records: [TokenRecord], _ calendar: Calendar = taipei) -> UsageBook {
        UsageBook(ledger: ledger(records), calendar: calendar, home: home, projectID: { $0 })
    }
}

@Suite("UsageBook")
struct UsageBookTests {
    private typealias F = UsageFixture

    private static func mixed() -> [TokenRecord] {
        [F.record("2025-03-01", 5, hour: 1, input: 1, cacheCreation: 2, cacheRead: 3),
         F.record("2025-03-01", 7, cwd: F.beta, hour: 1, model: "claude-sonnet-demo", subagent: true),
         F.record("2025-03-01", 11, cwd: nil, hour: 23, model: nil),
         F.record("2025-03-02", 13, cwd: F.alpha + "/sub", hour: 9, model: "claude-fable-demo"),
         F.record("2025-03-03", 17, cwd: F.beta, hour: 9, model: "claude-haiku-demo"),
         F.record("2025-03-03", 19, hour: 9, subagent: true)]
    }

    private static func merged(_ cwd: String) -> String {
        cwd == F.alpha + "/sub" ? F.alpha : cwd
    }

    @Test("全部的每日彙總跟 report 一模一樣")
    func matchesTheReport() {
        let ledger = F.ledger(Self.mixed())
        let book = UsageBook(ledger: ledger, calendar: F.taipei, home: F.home, projectID: Self.merged)
        let report = ledger.report(from: F.date("2025-01-01"), through: F.date("2025-12-31"),
                                   calendar: F.taipei, projectID: Self.merged)
        #expect(!book.days.isEmpty)
        #expect(book.days == report.days)
        #expect(book.firstDay == report.firstDay)
    }

    @Test("各專案相加＝全部：逐日的四種 token、家族、subagent、24 小時")
    func projectsAddUpToTheWhole() throws {
        let ledger = F.ledger(Self.mixed())
        let book = UsageBook(ledger: ledger, calendar: F.taipei, home: F.home, projectID: Self.merged)
        #expect(Set(book.projects.keys) == [F.alpha, F.beta, nil])
        #expect(book.days.count == 3)
        for (day, whole) in book.days {
            var counts = TokenCounts(), subagent = TokenCounts()
            var families: [TokenModelFamily: TokenCounts] = [:]
            var hours = [Int](repeating: 0, count: 24)
            for (key, project) in book.projects {
                guard let mine = project.days[day] else { continue }
                counts += mine.counts
                subagent += mine.subagent
                for (family, c) in mine.families { families[family, default: TokenCounts()] += c }
                for h in 0..<24 { hours[h] += mine.hours[h] }
                #expect(mine.projects == [key: mine.counts])
                #expect(whole.projects[key] == mine.counts)
            }
            #expect(counts == whole.counts)
            #expect(subagent == whole.subagent)
            #expect(families == whole.families)
            #expect(hours == whole.hours)
        }
    }

    @Test("對照成同一個識別的併在一起，每個 cwd 只問一次")
    func mergesAndAsksOnce() throws {
        var asked: [String] = []
        let records = Self.mixed() + Self.mixed()
        let book = UsageBook(ledger: F.ledger(records), calendar: F.taipei, home: F.home) { cwd in
            asked.append(cwd)
            return Self.merged(cwd)
        }
        #expect(asked.sorted() == [F.alpha, F.alpha + "/sub", F.beta])
        let alpha = try #require(book.projects[F.alpha])
        let output: Int = alpha.days.values.map(\.counts.output).reduce(0, +)
        #expect(output == 74)
    }

    @Test("顯示名：固定的三類，同名的加上一層一層的資料夾名到分得出來")
    func names() {
        let ids = ["/demo/home/work/api", "/demo/home/play/api", "/demo/home/api", "/demo/a/x/web",
                   "/demo/b/x/web", F.home, "/demo/solo", "/demo/z/家目錄", ProjectResolver.temporaryID]
        let book = F.book(ids.map { F.record("2025-03-01", 1, cwd: $0) }
                          + [F.record("2025-03-01", 1, cwd: nil)])
        // `name` 永遠只有資料夾名；分辨用的上層路徑放在 `place`。
        func shown(_ key: String?) -> [String?] {
            [book.projects[key]?.name, book.projects[key]?.place]
        }
        #expect(shown("/demo/home/work/api") == ["api", "work"])
        #expect(shown("/demo/home/play/api") == ["api", "play"])
        #expect(shown("/demo/home/api") == ["api", "~"])
        #expect(shown("/demo/a/x/web") == ["web", "a/x"])
        #expect(shown("/demo/b/x/web") == ["web", "b/x"])
        #expect(shown(F.home) == ["家目錄", nil])
        #expect(shown("/demo/solo") == ["solo", nil])
        #expect(shown("/demo/z/家目錄") == ["家目錄", "z"])
        #expect(shown(ProjectResolver.temporaryID) == ["暫存資料夾", nil])
        #expect(shown(nil) == ["不知道哪個專案", nil])
    }

    @Test("完整的寫法：有上層路徑才接在後面")
    func fullName() {
        #expect(UsageBook.fullName("api", in: "work") == "api，在 work")
        #expect(UsageBook.fullName("solo", in: nil) == "solo")
    }

    @Test("空帳本")
    func empty() {
        let book = F.book([])
        #expect(book.days.isEmpty)
        #expect(book.projects.isEmpty)
        #expect(book.firstDay == nil)
    }
}
