import Testing
import Foundation
@testable import QuotaMonsterCore

/// 釘選區、合成的「可以看 · 閒置」那一行、執行中縮成一行，與高度不夠時誰先讓。
@Suite("PanelListLayout —— 釘選與合成行")
struct PanelListLayoutPinsTests {

    typealias L = PanelListLayout

    static let plain = L.RowShape()                                             // 34
    static let ctx = L.RowShape(hasContextLine: true)                           // 51
    static let card = L.RowShape(hasNeedLine: true, hasContextLine: true)       // 70
    static let busy = L.RowShape(hasContextLine: true, detailLines: 2)          // 87
    static let huge = L.RowShape(detailLines: 20)                               // 394

    static func rows(_ n: Int, _ shape: L.RowShape) -> [L.RowShape] {
        Array(repeating: shape, count: n)
    }

    struct Case: Sendable, CustomStringConvertible {
        let description: String
        var pinned = 0
        var needs: [L.RowShape] = []
        var running: [L.RowShape] = []
        var look = 0
        var idle = 0

        func lists(_ expanded: L.Expansion = .nothing) -> L.Lists {
            L.lists(pinned: pinned, needsYou: needs, running: running,
                    lookCount: look, idleCount: idle, expanded: expanded)
        }
    }

    /// 掛 20 個 agent 的等你卡片（430）。
    static let tallCard = L.RowShape(hasNeedLine: true, hasContextLine: true, detailLines: 20)
    /// 只比一般卡片高一行的（88）。
    static let tallerCard = L.RowShape(hasNeedLine: true, hasContextLine: true, detailLines: 1)

    /// 工單的最擠案例。
    static let crowded = Case(description: "最擠", pinned: 5, needs: rows(4, card),
                              running: rows(6, ctx), look: 5, idle: 9)
    /// 同上，第一張等你的卡換成掛很多 agent 的。
    static let crowdedTall = Case(description: "最擠＋高卡片", pinned: 5,
                                  needs: [tallCard] + rows(3, card),
                                  running: rows(6, ctx), look: 5, idle: 9)

    static let cases: [Case] = [
        crowded,
        Case(description: "平常", pinned: 3, needs: rows(1, card), running: rows(3, ctx),
             look: 4, idle: 12),
        Case(description: "矮列", pinned: 2, needs: rows(3, plain), running: rows(5, plain),
             look: 8, idle: 8),
        Case(description: "高列", pinned: 4, needs: rows(3, card), running: [busy] + rows(3, plain),
             look: 3, idle: 30),
        Case(description: "極高的執行中", pinned: 1, needs: rows(2, card), running: rows(4, huge),
             look: 1, idle: 1),
        Case(description: "極高的等你", pinned: 5, needs: rows(2, huge), running: rows(2, plain),
             look: 2, idle: 2),
        Case(description: "沒有等你", pinned: 5, running: rows(6, ctx), look: 5, idle: 9),
        Case(description: "沒有執行中", pinned: 5, needs: rows(4, card), look: 5, idle: 9),
        Case(description: "只有釘選", pinned: 5),
        Case(description: "沒有釘選", needs: rows(2, card), running: rows(5, ctx), look: 6, idle: 6),
        crowdedTall,
        Case(description: "高一行的等你", pinned: 5, needs: [tallerCard] + rows(2, card),
             running: rows(4, ctx), look: 3, idle: 3),
        Case(description: "只有一張高卡片", pinned: 4, needs: [tallCard], look: 2, idle: 2),
    ]

    /// 某一區整列露出幾列。
    static func shown(_ block: L.Block, _ fit: L.Fit) -> Int {
        block.rowBottoms.filter { $0 <= fit.scroll + 0.5 }.count
    }

    /// 什麼都收到底時的總高：釘選的區標與那一行、等你的區標與那一行、執行中一行、合成行，
    /// 加上展開那一區的兩列。
    static func floor(_ c: Case, _ expanded: L.Expansion) -> CGFloat {
        let h = c.lists(expanded)
        var total = L.PinFit(rows: 0, hidden: c.pinned).height + h.needsYou.minimum + h.gap
            + h.summary
        let line: CGFloat = c.running.isEmpty ? 0 : L.runningLine
        switch h.expanded {
        case .running:
            total += h.running.shown > 1 && h.running.rowBottoms.count > 2
                ? h.running.header + h.running.rowBottoms[1] + L.moreLine : h.running.natural
        case .look, .idle:
            total += line + (h.list.rowBottoms.count > 2 ? h.list.rowBottoms[1] + L.moreLine
                             : h.list.natural)
        case .nothing:
            total += line
        }
        return total
    }

    // ── 單一塊的高度 ───────────────────────────────────────────

    @Test("釘選區：區標 14、間距 4、每列 34、分隔 0.5、下方 6；收掉的寫成一行 16")
    func pinHeights() {
        #expect(L.PinFit(rows: 5, hidden: 0).height == 196)
        #expect(L.PinFit(rows: 1, hidden: 0).height == 58)
        #expect(L.PinFit(rows: 3, hidden: 2).height == 143)
        #expect(L.PinFit(rows: 0, hidden: 5).height == 40)
        #expect(L.PinFit(rows: 0, hidden: 0).height == 0)
        #expect(L.PinFit(rows: 2, hidden: 0).height == 93)      // 92.5 往上取整
        #expect(!L.PinFit(rows: 5, hidden: 0).hasMoreLine && L.PinFit(rows: 4, hidden: 1).hasMoreLine)
    }

    @Test("工單進度那一行跟其他細節行一樣高")
    func ticketLine() {
        #expect(L.rowHeight(.init(hasTicketLine: true)) == 52)
        #expect(L.rowHeight(.init(detailLines: 2, hasTicketLine: true)) == 88)
    }

    @Test("常數：合成行 26、執行中一行 14")
    func constants() {
        #expect(L.combinedLine == 26)
        #expect(L.runningLine == 14)
    }

    @Test("合成行：兩種都是 0 就不畫；只有一種也畫")
    func summaryLine() {
        #expect(Case(description: "", running: [Self.plain]).lists().summary == 0)
        #expect(Case(description: "", look: 1).lists().summary == 26)
        #expect(Case(description: "", idle: 1).lists().summary == 26)
        #expect(Case(description: "", look: 2, idle: 3).lists().summary == 26)
    }

    @Test("展開指到空的那一區 → 當作沒有展開")
    func expandingNothing() {
        let c = Case(description: "", needs: [Self.card])
        for expanded in L.Expansion.allCases {
            #expect(c.lists(expanded).expanded == .nothing, "\(expanded)")
            #expect(c.lists(expanded).fitted(into: 500).expanded == .nothing, "\(expanded)")
        }
    }

    @Test("展開哪一區就給哪一區的精簡列")
    func expandedRows() {
        let h = Self.crowded
        #expect(h.lists(.look).list.rowBottoms.count == 5)
        #expect(h.lists(.idle).list.rowBottoms.count == 9)
        #expect(h.lists(.running).list == .none)
        #expect(h.lists(.nothing).list == .none)
        for expanded in L.Expansion.allCases {
            let plan = h.lists(expanded).fitted(into: 2000)
            #expect(plan.expanded == expanded)
        }
        #expect(h.lists(.look).fitted(into: 2000).list.scroll == 118)       // 5 列全露＋底
        #expect(h.lists(.idle).fitted(into: 2000).list.scroll == 130)       // 平常露 6 列
    }

    @Test("高度不受限：釘選全露、執行中三列，不是一行")
    func roomy() {
        for expanded in L.Expansion.allCases {
            let h = Self.crowded.lists(expanded)
            let plan = h.fitted(into: 2000)
            #expect(plan.total == h.natural, "\(expanded)")
            #expect(plan.pins == L.PinFit(rows: 5, hidden: 0))
            #expect(!plan.runningIsLine)
            #expect(Self.shown(h.needsYou, plan.needsYou) == 4)
            #expect(Self.shown(h.running, plan.running) == 3)
        }
    }

    // ── 最擠的案例 ─────────────────────────────────────────────

    @Test("最擠 355pt：5 個釘選全在、等你一張完整卡片、執行中一行")
    func crowdedFits() {
        let h = Self.crowded.lists()
        let plan = h.fitted(into: 355)
        #expect(plan.pins == L.PinFit(rows: 5, hidden: 0))
        #expect(plan.needsYou == L.Fit(header: 14, scroll: 78, hasMoreLine: true))
        #expect(plan.runningIsLine)
        #expect(plan.running == L.Fit(header: 14, scroll: 0, hasMoreLine: false))
        #expect(plan.gap == 8 && plan.summary == 26 && plan.list == .zero)
        #expect(plan.total == 352)
    }

    @Test("最擠 355pt 再按展開：展開的那區至少 2 列")
    func crowdedExpanded() {
        for expanded in [L.Expansion.look, .idle] {
            let h = Self.crowded.lists(expanded)
            let plan = h.fitted(into: 355)
            #expect(Self.shown(h.list, plan.list) == 2, "\(expanded)")
            // 不夠的向「等你」拿：它退到區標加那一行，釘選不動。
            #expect(plan.needsYou == L.Fit(header: 14, scroll: 0, hasMoreLine: true))
            #expect(plan.pins == L.PinFit(rows: 5, hidden: 0))
            #expect(plan.runningIsLine)
            #expect(plan.total == 332)
        }
        let h = Self.crowded.lists(.running)
        let plan = h.fitted(into: 355)
        #expect(Self.shown(h.running, plan.running) == 2)
        #expect(!plan.runningIsLine)
        #expect(plan.needsYou == L.Fit(header: 14, scroll: 0, hasMoreLine: true))
        #expect(plan.pins == L.PinFit(rows: 3, hidden: 2))
        #expect(plan.total == 355)
    }

    @Test("等你的第一張很高也不擠掉釘選：露一截、可以捲")
    func tallWaitingCardKeepsPins() {
        let h = Self.crowdedTall.lists()
        let plan = h.fitted(into: 355)
        #expect(plan.pins == L.PinFit(rows: 5, hidden: 0))
        #expect(plan.needsYou.scroll >= L.minPeek && plan.needsYou.scroll < h.needsYou.rowBottoms[0])
        #expect(plan.needsYou == L.Fit(header: 14, scroll: 81, hasMoreLine: true))
        #expect(plan.runningIsLine)
        #expect(plan.total == 355)
        // 釘選拿到的跟第一張是一般卡片時一模一樣。
        for available in stride(from: CGFloat(120), through: 900, by: 1) {
            #expect(h.fitted(into: available).pins
                    == Self.crowded.lists().fitted(into: available).pins, "\(available)")
        }
    }

    // ── 掃高度 ─────────────────────────────────────────────────

    @Test("收到底的總高就是門檻：最擠的案例是 118／176／176／252")
    func thresholds() {
        let expected: [L.Expansion: CGFloat] = [.nothing: 118, .look: 176, .idle: 176,
                                                .running: 252]
        for (expanded, total) in expected {
            #expect(Self.floor(Self.crowded, expanded) == total, "\(expanded)")
            #expect(Self.crowded.lists(expanded).fitted(into: total).total == total,
                    "\(expanded)")
        }
        #expect(Self.crowded.lists().fitted(into: 0).total == 118)
    }

    @Test("900 到 120：總高不超過可用高度，每一個有東西的區都看得到字或列",
          arguments: cases)
    func scan(c: Case) {
        for expanded in L.Expansion.allCases {
            let h = c.lists(expanded)
            // 低於「收到底」的高度才容許超過（所有案例的收到底都不高於 176 再加展開的兩列）。
            let minimum = h.fitted(into: 0).total
            #expect(minimum <= 120 || h.expanded != .nothing, "\(c) \(minimum)")
            for available in stride(from: CGFloat(900), through: 120, by: -1) {
                let plan = h.fitted(into: available)
                let note: Comment = "\(c) \(expanded) \(available)"
                #expect(plan.total <= max(available, minimum), note)
                #expect(plan.total == plan.pins.height + plan.needsYou.total + plan.gap
                        + plan.running.total + plan.summary + plan.list.total, note)
                #expect(plan.pins.rows + plan.pins.hidden == c.pinned, note)
                if !c.needs.isEmpty {
                    #expect(plan.needsYou.header == L.sectionHeader, note)
                    #expect(plan.needsYou.total >= h.needsYou.minimum
                            || plan.needsYou.total == h.needsYou.natural, note)
                }
                if !c.running.isEmpty {
                    // 不是一行就一定看得到列，沒有「有列但捲不到」。
                    #expect(plan.runningIsLine
                            ? plan.running == L.Fit(header: 14, scroll: 0, hasMoreLine: false)
                            : plan.running.scroll > 0, note)
                } else {
                    #expect(!plan.runningIsLine && plan.running == .zero, note)
                }
                if h.expanded == .look || h.expanded == .idle, available >= Self.floor(c, expanded) {
                    #expect(Self.shown(h.list, plan.list) >= min(2, h.list.rowBottoms.count), note)
                }
                if h.expanded == .running, available >= Self.floor(c, expanded) {
                    #expect(Self.shown(h.running, plan.running)
                            >= min(2, h.running.rowBottoms.count), note)
                    #expect(!plan.runningIsLine, note)
                }
            }
        }
    }

    @Test("沒有展開時讓的順序：等你的多張卡片 → 執行中一行 → 釘選 → 第一張卡片",
          arguments: cases)
    func order(c: Case) {
        let h = c.lists()
        let first = h.needsYou.rowBottoms.first ?? 0
        for available in stride(from: CGFloat(900), through: 120, by: -1) {
            let plan = h.fitted(into: available)
            let note: Comment = "\(c) \(available)"
            let lineOrNone = plan.runningIsLine || c.running.isEmpty
            if plan.runningIsLine {
                #expect(plan.needsYou.scroll <= first, note)
            }
            if plan.pins.hidden > 0 {
                #expect(lineOrNone, note)
                #expect(plan.needsYou.scroll <= first || c.running.isEmpty, note)
            }
            // 比一般卡片高的第一張只保 `minPeek` 那一截。
            if plan.needsYou.scroll < min(first, L.minPeek) {
                #expect(plan.pins.rows == 0 && lineOrNone, note)
            }
            // 等你的下一張卡片被收掉時，就算執行中只露一列也放不下它。
            let shown = Self.shown(h.needsYou, plan.needsYou)
            if shown >= 1, shown < h.needsYou.rowBottoms.count, !plan.runningIsLine {
                let oneRow = c.running.isEmpty ? 0
                    : min(plan.running.total,
                          h.running.header + h.running.rowBottoms[0] + L.moreLine)
                let room = available - plan.pins.height - plan.gap - oneRow - plan.summary
                let next = h.needsYou.header + h.needsYou.rowBottoms[shown]
                    + (shown + 1 < h.needsYou.rowBottoms.count ? L.moreLine : h.needsYou.padding)
                #expect(next > room + 0.5, note)
            }
        }
    }

    @Test("高度越矮，釘選露的列數只會越少（從後面收）", arguments: cases)
    func pinsOnlyShrink(c: Case) {
        for expanded in L.Expansion.allCases {
            let h = c.lists(expanded)
            var previous = c.pinned
            for available in stride(from: CGFloat(900), through: 0, by: -1) {
                let rows = h.fitted(into: available).pins.rows
                #expect(rows <= previous, "\(c) \(expanded) \(available)")
                previous = rows
            }
        }
    }

    @Test("展開時：釘選收掉之前，等你已經退到第一張卡片以下", arguments: cases)
    func expandedTakesFromWaitingFirst(c: Case) {
        for expanded in [L.Expansion.running, .look, .idle] {
            let h = c.lists(expanded)
            guard h.expanded != .nothing, let first = h.needsYou.rowBottoms.first else { continue }
            // 門檻以下展開那一區本來就拿不到兩列，不在這條裡。
            for available in stride(from: CGFloat(900), through: Self.floor(c, expanded), by: -1) {
                let plan = h.fitted(into: available)
                if plan.pins.hidden > 0 {
                    #expect(plan.needsYou.scroll < first, "\(c) \(expanded) \(available)")
                }
            }
        }
    }

    @Test("展開的精簡列第一個讓：超過兩列時，上面沒有哪一區因此少一列", arguments: cases)
    func compactRowsYieldFirst(c: Case) {
        for expanded in [L.Expansion.look, .idle] {
            let h = c.lists(expanded)
            guard h.expanded != .nothing else { continue }
            for available in stride(from: CGFloat(900), through: 120, by: -1) {
                let plan = h.fitted(into: available)
                guard Self.shown(h.list, plan.list) > 2 else { continue }
                // 精簡列只收到兩列就會多出這麼多；上面任何一區的下一列都塞不進去才對。
                let spare = plan.list.total - (h.list.rowBottoms[1] + L.moreLine)
                for (block, fit) in [(h.needsYou, plan.needsYou), (h.running, plan.running)] {
                    let n = Self.shown(block, fit)
                    guard n < block.shown else { continue }
                    let next = block.header + block.rowBottoms[n]
                        + (n + 1 < block.rowBottoms.count ? L.moreLine : block.padding)
                    #expect(next - fit.total > available - plan.total + spare + 0.5,
                            "\(c) \(expanded) \(available)")
                }
                #expect(!plan.runningIsLine && plan.pins.hidden == 0,
                        "\(c) \(expanded) \(available)")
            }
        }
    }

    @Test("收過一次的高度再收一次不變", arguments: cases)
    func stable(c: Case) {
        for expanded in L.Expansion.allCases {
            let h = c.lists(expanded)
            for available in stride(from: CGFloat(0), through: 1400, by: 0.5) {
                let once = h.fitted(into: available)
                #expect(h.fitted(into: once.total) == once, "\(c) \(expanded) \(available)")
            }
        }
    }

    // ── 沒有釘選、沒有「可以看」：跟改之前一樣 ─────────────────

    struct Old {
        let needs: L.Fit
        let run: L.Fit
        let idle: L.Fit
    }

    /// `f585605` 的 `Lists.fitted`，照抄；只有摘要列高度改成參數。
    static func old(_ h: L.Lists, summary: CGFloat, into available: CGFloat) -> Old {
        func showing(_ b: L.Block, _ rows: Int) -> CGFloat {
            L.Block(header: b.header, rowBottoms: b.rowBottoms, padding: b.padding,
                    shown: min(rows, b.shown)).natural
        }
        func nothing(_ b: L.Block, _ fit: L.Fit) -> Bool { !b.rowBottoms.isEmpty && fit.scroll <= 0 }
        let lists = available - summary - h.gap
        let runRoom = lists - showing(h.needsYou, 1) - h.idle.minimum
        let firstRow = showing(h.running, 1)
        let runFloor = firstRow <= runRoom + 0.5 ? firstRow
            : h.running.header + L.minPeek + L.moreLine
        let kept = h.running.fitted(into: min(runFloor, runRoom))
        let floor = min(showing(h.idle, 2), lists - showing(h.needsYou, 1) - kept.total)
        let reserved = nothing(h.running, kept) ? h.idle.minimum : max(h.idle.minimum, floor)
        let upper = lists - reserved
        let needs = h.needsYou.fitted(into: upper - kept.total)
        let run = h.running.fitted(into: upper - needs.total)
        let starved = nothing(h.needsYou, needs) || nothing(h.running, run)
        let idle = h.idle.fitted(into: starved ? h.idle.minimum : lists - needs.total - run.total)
        return Old(needs: needs, run: run, idle: idle)
    }

    static let oldCases: [Case] = [
        Case(description: "2＋5", needs: rows(2, plain), running: rows(5, plain)),
        Case(description: "6＋3", needs: rows(6, plain), running: rows(3, plain), idle: 4),
        Case(description: "卡片", needs: rows(6, card), running: [busy] + rows(11, ctx), idle: 30),
        Case(description: "高列在後", needs: [card, L.RowShape(hasNeedLine: true, hasContextLine: true,
                                                          detailLines: 2)],
             running: [busy, ctx, ctx], idle: 8),
        Case(description: "極高執行中", needs: rows(6, card), running: rows(4, huge), idle: 30),
        Case(description: "極高等你", needs: rows(3, huge), running: rows(5, busy), idle: 30),
        Case(description: "只有等你", needs: rows(20, plain), idle: 1),
        Case(description: "只有執行中", running: rows(3, card), idle: 8),
        Case(description: "只有閒置", idle: 8),
        Case(description: "沒有閒置", needs: rows(2, card), running: [plain] + rows(3, huge)),
        Case(description: "掛很多 agent 的等你", needs: [tallCard] + rows(3, card),
             running: rows(6, ctx), idle: 9),
        Case(description: "高一行的等你", needs: [tallerCard] + rows(2, card), running: rows(4, ctx),
             idle: 3),
    ]

    @Test("沒有釘選、沒有可以看：除了合成行 26 與執行中縮成一行的那段，逐值相同",
          arguments: oldCases)
    func sameAsBefore(c: Case) {
        for expanded in [L.Expansion.nothing, .idle] {
            let h = c.lists(expanded)
            for available in stride(from: CGFloat(0), through: 1400, by: 1) {
                let before = Self.old(h, summary: c.idle > 0 ? 26 : 0, into: available)
                let plan = h.fitted(into: available)
                let note: Comment = "\(c) \(expanded) \(available)"
                #expect(plan.pins.height == 0, note)
                // 唯一另一個不同：使用者展開的那一區至少兩列。舊的給不到兩列高的那段另外看。
                if h.expanded == .idle {
                    let two = h.list.rowBottoms.count > 2
                        ? h.list.rowBottoms[1] + L.moreLine : h.list.natural
                    if before.idle.total < two {
                        if available >= Self.floor(c, expanded) {
                            #expect(plan.list.total >= two, note)
                        }
                        continue
                    }
                }
                if !c.running.isEmpty, before.run.scroll <= 0 {
                    #expect(plan.runningIsLine, note)
                }
                if plan.runningIsLine {
                    // 一行只取代「執行中連第一列都露不完整」的那段。
                    #expect(before.run.scroll < h.running.rowBottoms[0], note)
                    continue
                }
                #expect(plan.needsYou == before.needs, note)
                #expect(plan.running == before.run, note)
                #expect(plan.list == before.idle, note)
            }
        }
    }

    @Test("過渡的舊入口（現在的畫面）跟改之前逐值相同", arguments: oldCases)
    func legacyEntryIsUnchanged(c: Case) {
        for expanded in [false, true] {
            let h = L.lists(needsYou: c.needs, running: c.running,
                            idleCount: c.idle, idleExpanded: expanded)
            for available in stride(from: CGFloat(0), through: 1400, by: 1) {
                let before = Self.old(h, summary: c.idle > 0 ? 30 : 0, into: available)
                let plan = h.fitted(into: available)
                #expect(plan.needsYou == before.needs && plan.running == before.run
                        && plan.list == before.idle && !plan.runningIsLine
                        && plan.pins.height == 0,
                        "\(c) \(expanded) \(available)")
            }
        }
    }
}
