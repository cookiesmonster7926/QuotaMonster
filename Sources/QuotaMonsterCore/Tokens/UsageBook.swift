import Foundation

/// 用量頁的原料：全部與每個專案各自的每日彙總。**不含帳本**，建完帳本就可以釋放。
public struct UsageBook: Sendable {

    public struct Project: Sendable {
        /// 資料夾名，永遠不帶上一層。
        public let name: String
        /// 撞名時分辨得出來的最短上層路徑；不撞名是 nil。
        public let place: String?
        public let days: [Date: TokenDaySummary]
    }

    /// 停留說明與朗讀用的完整寫法。
    public static func fullName(_ name: String, in place: String?) -> String {
        place.map { "\(name)，在 \($0)" } ?? name
    }

    /// 建的時候用的曆法；切日與小時照它的時區。算頁面用同一個，
    /// 不另外傳：傳錯時區的話每一天都查不到，畫出來會是「沒有用」。
    public let calendar: Calendar
    /// 整本帳最早有紀錄的那一天；空帳本是 nil。
    public let firstDay: Date?
    public let days: [Date: TokenDaySummary]
    /// 鍵是專案識別；nil ＝ 沒寫 `cwd`。
    public let projects: [String?: Project]

    /// 掃一次帳本。`projectID` 把原始 `cwd` 換成專案識別（`ProjectGrouping.id(of:)`），
    /// 每個不同的 `cwd` 只問一次；`home` 給 `ProjectResolver.describe` 認家目錄。
    public init(ledger: TokenLedger, calendar: Calendar, home: String,
                projectID: (String) -> String) {
        self.calendar = calendar
        firstDay = ledger.firstDay(calendar)

        var placer = TokenLedger.DayPlacer(calendar)
        let families = ledger.models.strings.map { TokenModelFamily(model: $0) }
        var keys: [String?] = []
        var slotOfKey: [String?: Int] = [:]
        var slotOfCwd: [Int32: Int] = [:]
        // `cells[專案][哪一天]`。「全部」之後從這裡相加，所以一定等於各專案的和。
        var cells: [[Date: TokenLedger.Accumulator]] = []

        for entry in ledger.entries {
            let slot: Int
            if let known = slotOfCwd[entry.cwd] {
                slot = known
            } else {
                let key = ledger.cwds[entry.cwd].map(projectID)
                if let known = slotOfKey[key] {
                    slot = known
                } else {
                    slot = keys.count
                    slotOfKey[key] = slot
                    keys.append(key)
                    cells.append([:])
                }
                slotOfCwd[entry.cwd] = slot
            }
            let place = placer.place(entry.millis)
            let family = entry.model < 0 ? TokenModelFamily.other : families[Int(entry.model)]
            cells[slot][place.day, default: TokenLedger.Accumulator()]
                .add(entry, family: family, hour: place.hour)
        }

        let names = Self.names(keys, home: home)
        var totals: [Date: TokenLedger.Accumulator] = [:]
        var shares: [Date: [String?: TokenCounts]] = [:]
        var projects: [String?: Project] = [:]
        for (slot, key) in keys.enumerated() {
            var days: [Date: TokenDaySummary] = [:]
            for (day, sum) in cells[slot] {
                days[day] = sum.summary(dayStart: day, projects: [key: sum.counts])
                totals[day, default: TokenLedger.Accumulator()].merge(sum)
                shares[day, default: [:]][key] = sum.counts
            }
            projects[key] = Project(name: names[slot].name, place: names[slot].place, days: days)
        }
        self.projects = projects
        days = Dictionary(uniqueKeysWithValues: totals.map { day, sum in
            (day, sum.summary(dayStart: day, projects: shares[day] ?? [:]))
        })
    }

    /// 顯示名，順序同 `keys`。`name` 是資料夾名；撞名的往上多帶一層、再一層，直到分得出來，
    /// 帶上的那幾層放在 `place`。家目錄那一層寫 `~`，不寫使用者的帳號名。
    private static func names(_ keys: [String?], home: String) -> [(name: String, place: String?)] {
        let resolver = ProjectResolver(home: home)
        var root = home
        while root.count > 1, root.hasSuffix("/") { root.removeLast() }

        /// nil ＝ 名字是固定的那三類。
        var parts: [[Substring]?] = []
        var names: [String] = []
        for key in keys {
            guard let key else {
                parts.append(nil)
                names.append("不知道哪個專案")
                continue
            }
            let project = resolver.describe(key)
            if project.isHome || project.isTemporary {
                parts.append(nil)
                names.append(project.isHome ? "家目錄" : "暫存資料夾")
                continue
            }
            let path = key.hasPrefix(root + "/") ? "~" + key.dropFirst(root.count) : key
            parts.append(path.split(separator: "/"))
            names.append(project.name)
        }

        var depth = [Int](repeating: 1, count: keys.count)
        while true {
            var seen: [String: Int] = [:]
            for name in names { seen[name, default: 0] += 1 }
            var changed = false
            for i in keys.indices {
                guard let mine = parts[i], seen[names[i], default: 0] > 1, depth[i] < mine.count
                else { continue }
                depth[i] += 1
                names[i] = mine.suffix(depth[i]).joined(separator: "/")
                changed = true
            }
            if !changed { break }
        }
        return keys.indices.map { i in
            guard let mine = parts[i], depth[i] > 1 else { return (names[i], nil) }
            return (String(mine[mine.count - 1]),
                    mine.suffix(depth[i]).dropLast().joined(separator: "/"))
        }
    }
}
