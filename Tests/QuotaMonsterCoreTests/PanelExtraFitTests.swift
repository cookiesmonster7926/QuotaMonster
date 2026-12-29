import Foundation
import Testing
@testable import QuotaMonsterCore

@Suite("面板 —— 螢幕不夠高時才收的那一段")
struct PanelExtraFitTests {

    typealias L = PanelListLayout
    typealias Shape = PanelListLayout.RowShape

    /// 「需要你」的一般卡片：清單裡下緣 78（＝`minPeek`）。
    private static let card = Shape(hasNeedLine: true, hasContextLine: true)
    /// 只有 ctx 條的卡：下緣 59。
    private static let plain = Shape(hasContextLine: true)
    /// agent 很多的卡：下緣 258，一般高度放不下整張。
    private static let tall = Shape(hasNeedLine: true, hasContextLine: true, detailLines: 10)

    private static func lists(pinned: Int = 0, needsYou: [Shape] = [], running: [Shape] = [],
                              look: Int = 0, idle: Int = 0,
                              expanded: L.Expansion = .nothing) -> L.Lists {
        L.lists(pinned: pinned, needsYou: needsYou, running: running,
                lookCount: look, idleCount: idle, expanded: expanded)
    }

    /// 清單分得到 `room` 時畫不畫。上面固定的 300、用量段 80、清單以外的字行 40。
    private func draws(_ lists: L.Lists, room: CGFloat) -> Bool {
        PanelFit.drawsOptional(80, top: 300, block: lists.natural + 40, lists: lists,
                               into: 300 + 80 + 40 + room)
    }

    /// 清單分得到 `threshold` 剛好畫，少 1pt 就不畫。
    private func expectThreshold(_ lists: L.Lists, _ threshold: CGFloat,
                                 sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(draws(lists, room: threshold), "剛好該畫", sourceLocation: sourceLocation)
        #expect(!draws(lists, room: threshold - 1), "差一點就不該畫",
                sourceLocation: sourceLocation)
    }

    @Test("釘選一個都不收")
    func everyPinStays() {
        // 三個釘選整塊 127。
        expectThreshold(Self.lists(pinned: 3), 127)
    }

    @Test("「需要你」露得出第一張卡")
    func theFirstCardShows() {
        // 區標 14、卡 78、「還有 N 個」16。
        expectThreshold(Self.lists(needsYou: [Self.card, Self.card, Self.card]), 108)
        // 比 `minPeek` 矮的卡要整張。
        expectThreshold(Self.lists(needsYou: [Self.plain, Self.plain]), 89)
    }

    @Test("第一張高到放不下整張的，露得出 minPeek 那一截就算")
    func aTallFirstCardCountsAsAPeek() {
        expectThreshold(Self.lists(needsYou: [Self.tall, Self.card]), 108)
    }

    @Test("「執行中」沒有縮成一行")
    func runningIsNotReducedToALine() {
        // 區標 14、名稱那一截 33、「還有 N 個」16。
        expectThreshold(Self.lists(running: [Self.plain, Self.plain, Self.plain]), 63)
    }

    @Test("展開的執行中露得出兩列")
    func expandedRunningKeepsTwoRows() {
        expectThreshold(Self.lists(running: [Self.plain, Self.plain, Self.plain],
                                   expanded: .running), 148)
    }

    @Test("展開的精簡列露得出兩列", arguments: [L.Expansion.look, .idle])
    func expandedListKeepsTwoRows(area: L.Expansion) {
        // 摘要列 26、兩列 42、「還有 N 個」16。
        expectThreshold(Self.lists(look: 5, idle: 5, expanded: area), 84)
    }

    @Test("展開的那一區本來就不到兩列：露出它全部就好")
    func aOneRowExpansionIsEnough() {
        expectThreshold(Self.lists(idle: 1, expanded: .idle), 46)
    }

    @Test("清單收到最矮還是裝不下就不畫")
    func theListItselfMustFit() {
        // 只有摘要列。
        expectThreshold(Self.lists(idle: 3), 26)
        // 沒有任何 session：只剩清單以外的字行。
        expectThreshold(Self.lists(), 0)
    }

    @Test("沒有釘選、沒有等你、沒有執行中：少一區不影響其他區的判斷")
    func missingSectionsDoNotCount() {
        let cards = [Self.card, Self.card]
        for lists in [Self.lists(needsYou: cards, running: cards, idle: 2),
                      Self.lists(pinned: 2, running: cards, idle: 2),
                      Self.lists(pinned: 2, needsYou: cards, idle: 2)] {
            #expect(draws(lists, room: lists.natural))
            #expect(!draws(lists, room: 40))
        }
    }

    @Test("清單只要還守得住，比不受限時矮也照畫")
    func aScrollingListStillDraws() {
        let lists = Self.lists(pinned: 5, needsYou: Array(repeating: Self.card, count: 6),
                               running: Array(repeating: Self.plain, count: 6), idle: 4)
        #expect(lists.natural > 900)
        #expect(draws(lists, room: 500))
    }

    @Test("不知道上限就照畫")
    func unknownRoomDraws() {
        let lists = Self.lists(pinned: 5)
        #expect(PanelFit.drawsOptional(80, top: 5_000, block: lists.natural, lists: lists,
                                       into: nil))
    }

    @Test("可用高度由 400 掃到 1500：畫了之後，更高時不會又不畫",
          arguments: [0, 1, 5], L.Expansion.allCases)
    func onceDrawnStaysDrawn(pinned: Int, expanded: L.Expansion) {
        let mixes: [(needsYou: [Shape], running: [Shape], look: Int, idle: Int)] = [
            ([Self.card, Self.card], [Self.plain, Self.plain, Self.plain], 4, 8),
            (Array(repeating: Self.card, count: 9), Array(repeating: Self.plain, count: 12), 3, 30),
            ([Self.tall, Self.card], [Self.tall, Self.plain], 1, 1),
            ([], [Self.plain], 0, 0),
            ([Self.plain], [], 5, 0),
        ]
        for (index, mix) in mixes.enumerated() {
            let lists = Self.lists(pinned: pinned, needsYou: mix.needsYou, running: mix.running,
                                   look: mix.look, idle: mix.idle, expanded: expanded)
            var first: CGFloat?
            var lapses: [CGFloat] = []
            for available in stride(from: CGFloat(400), through: 1_500, by: 0.5) {
                let drawn = PanelFit.drawsOptional(80, top: 300, block: lists.natural + 40,
                                                   lists: lists, into: available)
                if drawn, first == nil { first = available }
                if !drawn, first != nil { lapses.append(available) }
            }
            #expect(first != nil, "組 \(index)：整段掃下來都沒畫")
            #expect(lapses.isEmpty, "組 \(index)：\(first ?? 0) 起畫，卻在這些高度又不畫 \(lapses)")
        }
    }
}
