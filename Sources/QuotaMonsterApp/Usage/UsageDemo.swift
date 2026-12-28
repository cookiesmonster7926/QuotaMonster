import Foundation
import QuotaMonsterCore

/// 離屏渲染用的**合成**資料：專案名、數量、日期全部是編的。
@MainActor
enum UsageDemo {

    static let scenarios = ["all", "project", "older", "loading", "failed", "stale", "empty",
                            "norecords", "crowded", "crowded-project", "samenames",
                            "samenames-project", "partial", "behind", "behind-project",
                            "long-behind"]

    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar
    }()

    /// 2026-03-19 12:00 UTC。
    static let now = Date(timeIntervalSince1970: 1_773_921_600)

    /// 這個情境的頁面狀態。走的是跟 app 一樣的 `show`／`pick`；認不得的情境回 nil。
    static func model(_ scenario: String) -> UsagePageModel? {
        let model = UsagePageModel()
        func show(_ book: UsageBook?, _ status: UsagePageStatus, updatedAt: Date = now) {
            model.show(book: book, status: status, now: now, updatedAt: updatedAt, unit: .standard)
        }
        /// 整理停在幾天前：帳本與資料時刻都停在那裡。
        func showBehind(_ days: Int) {
            show(book(endingDaysAgo: days), .stale(reason: "讀取紀錄檔時發生錯誤"),
                 updatedAt: now.addingTimeInterval(Double(-days) * 86_400))
        }
        switch scenario {
        case "behind": showBehind(2)
        case "behind-project":
            // 用得少的專案：「沒有用」與「沒看過」的格子擺在一起。
            showBehind(2)
            pickProject(at: 3, in: model)
        case "long-behind": showBehind(40)
        case "all": show(book(), .ready)
        case "project":
            show(book(), .ready)
            pickProject(at: 1, in: model)
        case "older":
            // 翻到最舊那一段：看得到「沒有紀錄」的格子與可以按的往後鍵。
            show(book(), .ready)
            model.turnOlder()
        case "loading": show(nil, .preparing)
        case "failed": show(nil, .unavailable(reason: "讀取紀錄檔時發生錯誤"))
        case "stale": show(book(), .stale(reason: "讀取紀錄檔時發生錯誤"))
        case "partial":
            // 走正式的對照：畫面上的字跟 app 寫的是同一份。
            show(book(), UsagePageStatus(.stale(book(), updatedAt: now,
                                                .incomplete(files: 3, folders: 0, ledgerSetAside: true))))
        case "empty": show(nil, .logsMissing)
        case "norecords": show(empty, .ready)
        case "crowded": show(book(crowded: true), .stale(reason: "讀取紀錄檔時發生錯誤"))
        case "crowded-project":
            show(book(crowded: true), .ready)
            pickProject(at: 0, in: model)
        case "samenames": show(book(sameNames: true), .ready)
        case "samenames-project":
            show(book(sameNames: true), .ready)
            // 長名字又撞名、上層路徑也長的那一個：頁首最擠。
            if case .page(let page, _) = model.screen,
               let row = page.projects.first(where: { $0.name == longName && $0.place != "code" }) {
                model.pick(row.scope)
            }
        default: return nil
        }
        return model
    }

    private static func pickProject(at index: Int, in model: UsagePageModel) {
        guard case .page(let page, _) = model.screen, page.projects.indices.contains(index) else { return }
        model.pick(page.projects[index].scope)
    }

    private static let home = "/Users/demo"

    private static var empty: UsageBook {
        UsageBook(ledger: TokenLedger(), calendar: calendar, home: home, projectID: { $0 })
    }

    /// 剛好 30 個字的資料夾名。
    private static let longName = "a-demo-folder-name-thirty-char"

    /// `crowded`：98 個長名字的專案、五個家族天天都有、數字很大。
    /// `sameNames`：一堆同名資料夾（依資料夾歸類時的樣子）與一個撞名的長名。
    /// `endingDaysAgo`：整本帳停在幾天前。
    static func book(crowded: Bool = false, sameNames: Bool = false,
                     endingDaysAgo: Int = 0) -> UsageBook {
        var random = Random(seed: crowded ? 7 : 3)
        var ledger = TokenLedger()
        var count = 0
        let today = calendar.startOfDay(for: now)

        // (資料夾, 一天裡有用的機率, 量的大小, 最後一次用是幾天前)
        var projects: [(String, Double, Double, Int)] = [
            ("orchard", 0.75, 9, 0), ("lantern-web", 0.5, 7, 2), ("paper-trail", 0.35, 6, 0),
            ("tide-tables", 0.3, 4, 1), ("harbor", 0.25, 4, 4), ("maple_cli", 0.2, 3, 0),
            ("an-unusually-long-demo-project-name-to-truncate", 0.2, 2, 3),
            ("field-notes", 0.3, 1.5, 0), ("quartz", 0.15, 1.5, 6), ("pebble", 0.15, 1, 8),
            ("old-prototype", 0.3, 3, 45), ("archive-2025", 0.2, 2, 90), ("sandbox", 0.2, 1, 120),
        ].map { ("\(home)/code/\($0.0)", $0.1, $0.2, $0.3) }
        projects.append((home, 0.3, 0.6, 0))
        if crowded {
            projects = (0..<98).map { index in
                let name = "a-demo-project-with-a-really-long-name-number-\(index)-final"
                return ("\(home)/code/\(name)", index < 8 ? 0.9 : 0.12,
                        index < 8 ? 400 - Double(index) * 30 : 6, index < 40 ? 0 : 40 + index)
            }
        }
        if sameNames {
            projects = [
                ("code/\(longName)", 9.0), ("old-clones-kept-before-the-move/\(longName)", 8),
                ("code/atlas/api", 7), ("sandbox-copies-kept-after-the-move/api", 6),
                ("code/atlas/packages/web", 5), ("code/beacon/packages/web", 4),
                ("code/atlas/src", 3), ("code/beacon/src", 2.5), ("code/comet/src", 2),
                ("code/orchard", 4.5), ("code/harbor", 1),
            ].map { ("\(home)/\($0.0)", 0.8, $0.1, 0) }
        }
        let families = ["claude-opus-demo", "claude-sonnet-demo", "claude-fable-demo",
                        "claude-haiku-demo", "claude-unknown-demo"]
        // 一天裡各時段的忙碌程度。
        let busy = [5, 4, 3, 2, 1, 0, 0, 1, 1, 2, 4, 6, 7, 6, 5, 5, 6, 4, 2, 2, 3, 4, 5, 6]
        let hourPool = busy.enumerated().flatMap { hour, weight in Array(repeating: hour, count: weight) }

        for offset in -230...0 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today) else { continue }
            for (cwd, chance, size, idle) in projects {
                // `first`：最早那一天一定有東西，翻頁才到得了底。
                let last = max(idle, endingDaysAgo)
                guard offset <= -last, random.unit() < chance || offset == -last else { continue }
                let scale = pow(random.unit(), 2.5) * size
                for _ in 0..<(crowded ? 6 : 4) {
                    count += 1
                    let hour = offset == 0 ? Int(random.unit() * 12) : hourPool[Int(random.unit() * Double(hourPool.count))]
                    let pick = random.unit()
                    let family = crowded ? count % 5 : pick < 0.45 ? 0 : pick < 0.82 ? 1 : pick < 0.97 ? 2 : 3
                    let amount = scale * (0.3 + random.unit()) * 9_000_000
                    ledger.add(TokenRecord(
                        messageID: "msg_\(count)", requestID: "req_\(count)",
                        timestampMillis: Int64((day.timeIntervalSince1970 + Double(hour) * 3600) * 1000),
                        cwd: cwd, model: families[family], isSubagent: random.unit() < 0.6,
                        counts: TokenCounts(input: Int(amount * 0.002), cacheCreation: Int(amount * 0.03),
                                            cacheRead: Int(amount * 0.96), output: Int(amount * 0.008))))
                }
            }
        }
        return UsageBook(ledger: ledger, calendar: calendar, home: home, projectID: { $0 })
    }

    /// 固定種子：同一個指令每次畫出同一張圖。
    private struct Random {
        var state: UInt64
        init(seed: UInt64) { state = seed }

        mutating func unit() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 11) / Double(1 << 53)
        }
    }
}
