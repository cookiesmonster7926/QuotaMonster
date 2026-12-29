import AppKit
import SwiftUI
import QuotaMonsterCore

/// `--render-panel-usage <png> [情境] [--unit wanYi|kmb]`：面板的用量段離屏渲染（合成資料，深色、2x）。
///
/// 不給情境就是一張總表：每一種情境 × 兩種單位，每一格都是面板寬度。
/// 畫的是出貨的 `PanelUsageSection`，不開視窗上螢幕、不讀任何使用者的檔。
@MainActor
enum RenderPanelUsage {
    static let width: CGFloat = 380
    static let scenarios = ["preparing", "ready", "stale", "unavailable",
                            "missing", "missing-old", "norecords", "young", "large",
                            "behind", "long-behind", "midnight"]

    static func run(arguments: [String]) {
        guard let i = arguments.firstIndex(of: "--render-panel-usage") else { return }
        var positional: [String] = []
        var unit = TokenUnit.standard
        var rest = arguments[(i + 1)...].makeIterator()
        while let argument = rest.next() {
            if argument == "--unit" {
                guard let value = rest.next().flatMap(TokenUnit.init(rawValue:)) else {
                    print("--unit 認得的值：\(TokenUnit.allCases.map(\.rawValue).joined(separator: "|"))")
                    exit(2)
                }
                unit = value
            } else {
                positional.append(argument)
            }
        }
        let path = positional.first ?? "./panel-usage.png"
        let image: NSSize?
        if positional.count > 1 {
            guard let section = section(positional[1], unit: unit) else {
                print("認得的情境：\(scenarios.joined(separator: "|"))"); exit(2)
            }
            image = snapshot(section.frame(width: width), path: path)
        } else {
            image = snapshot(sheet, path: path)
        }
        guard let image else { exit(1) }
        print("面板用量段（合成資料）已渲染 → \(path)  (\(Int(image.width))×\(Int(image.height))pt；"
              + "段高固定 \(Int(PanelUsageSection.height))pt)")
    }

    /// 墊一層面板的底色：透明底存成 PNG，白字看不見。
    private static func snapshot(_ view: some View, path: String) -> NSSize? {
        RenderPreferences.snapshot(view.background(Color(nsColor: .windowBackgroundColor)),
                                   dark: true, path: path)
    }

    static func section(_ scenario: String, unit: TokenUnit) -> PanelUsageSection? {
        func summary(crowded: Bool = false) -> UsagePanelSummary {
            UsageDemo.book(crowded: crowded)
                .panelSummary(now: UsageDemo.now, updatedAt: UsageDemo.now, unit: unit)
        }
        func make(_ summary: UsagePanelSummary?, _ status: UsagePageStatus) -> PanelUsageSection {
            PanelUsageSection(summary: summary, status: status, open: {})
        }
        let failure = "讀寫失敗"
        /// 整理停在幾天前：帳本與資料時刻都停在那裡。
        func behind(_ days: Int) -> PanelUsageSection {
            make(UsageDemo.book(endingDaysAgo: days).panelSummary(
                now: UsageDemo.now,
                updatedAt: UsageDemo.now.addingTimeInterval(Double(-days) * 86_400),
                unit: unit), .stale(reason: failure))
        }
        switch scenario {
        case "behind": return behind(2)
        case "long-behind": return behind(40)
        case "midnight":
            // 剛過午夜、下一輪還沒回來：資料是一分鐘前的，但那是昨天。
            let today = UsageDemo.calendar.startOfDay(for: UsageDemo.now)
            return make(UsageDemo.book(endingDaysAgo: 1).panelSummary(
                now: today.addingTimeInterval(30), updatedAt: today.addingTimeInterval(-30),
                unit: unit), .ready)
        case "preparing": return make(nil, .preparing)
        case "ready": return make(summary(), .ready)
        case "stale": return make(summary(), .stale(reason: failure))
        case "unavailable": return make(nil, .unavailable(reason: failure))
        case "missing": return make(nil, .logsMissing)
        case "missing-old": return make(summary(), .logsMissing)
        case "norecords":
            let empty = UsageBook(ledger: TokenLedger(), calendar: UsageDemo.calendar,
                                  home: "/Users/demo", projectID: { $0 })
            return make(empty.panelSummary(now: UsageDemo.now, updatedAt: UsageDemo.now, unit: unit),
                        .ready)
        case "young":
            return make(young.panelSummary(now: UsageDemo.now, updatedAt: UsageDemo.now, unit: unit),
                        .ready)
        case "large": return make(summary(crowded: true), .stale(reason: "帳本位置不對"))
        default: return nil
        }
    }

    /// 七天前才開始記、中間有幾天沒用：看得出「沒有紀錄」的空格與「用了 0」的細線。
    private static var young: UsageBook {
        var ledger = TokenLedger()
        for (daysAgo, total) in [(6, 20_000_000), (4, 90_000_000), (3, 2_000_000), (1, 45_000_000)] {
            let time = UsageDemo.now.addingTimeInterval(Double(-daysAgo) * 86_400)
            ledger.add(TokenRecord(
                messageID: "msg_\(daysAgo)", requestID: "req_\(daysAgo)",
                timestampMillis: Int64(time.timeIntervalSince1970 * 1000),
                cwd: "/Users/demo/code/alpha", model: "claude-opus-demo", isSubagent: false,
                counts: TokenCounts(input: total, cacheCreation: 0, cacheRead: 0, output: 0)))
        }
        return UsageBook(ledger: ledger, calendar: UsageDemo.calendar, home: "/Users/demo",
                         projectID: { $0 })
    }

    private static var sheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(scenarios, id: \.self) { scenario in
                HStack(alignment: .top, spacing: 16) {
                    ForEach(TokenUnit.allCases, id: \.self) { unit in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: "\(scenario)・\(unit.label)")
                                .font(.system(size: 9)).foregroundStyle(.tertiary)
                            section(scenario, unit: unit)
                                .frame(width: width)
                                // 框就是固定高度的邊界：內容超出去看得到。
                                .border(Color.white.opacity(0.18), width: 0.5)
                        }
                    }
                }
            }
        }
        .padding(16)
    }
}
