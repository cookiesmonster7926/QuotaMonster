import Testing
import Foundation
@testable import QuotaMonsterCore

@Suite("釘選區的字")
struct PinCaptionTests {

    typealias State = PinnedRow.State
    let now = Date(timeIntervalSince1970: 2_000_000)

    @Test("狀態字：六種各有自己的", arguments: [
        (State.running, "執行中"), (.waiting(.permission), "等你"), (.done(note: nil), "做完了"),
        (.idle, "閒置"), (.closed, "已關閉"), (.unknown, "不知道"),
    ])
    func stateWord(state: State, word: String) {
        #expect(PanelCaption.pinState(state) == word)
    }

    @Test("第二行那句話", arguments: [
        (State.running, nil), (.idle, nil), (.done(note: nil), nil),
        (.done(note: "版面草稿"), "版面草稿"),
        (.waiting(.permission), "等你批准工具呼叫"), (.waiting(.input), "在問你問題"),
        (.waiting(.decision("先測還是先改？")), "決定：先測還是先改？"),
        (.waiting(.decision("")), "需要你決定"),
        (.closed, "位置保留中，按圖釘取消"), (.unknown, "讀不到 session 清單"),
    ] as [(State, String?)])
    func sentence(state: State, text: String?) {
        #expect(PanelCaption.pinSentence(state) == text)
    }

    @Test("多久：停下來的數停了多久，其餘數開了多久；不知道就不寫")
    func age() {
        let start = now.addingTimeInterval(-7_300)
        func age(_ state: State, idle: TimeInterval?, started: Date? = nil) -> String? {
            PanelCaption.pinAge(state, startedAt: started ?? start, idleSeconds: idle, now: now)
        }
        #expect(age(.running, idle: nil) == "2h")
        #expect(age(.waiting(.input), idle: 60) == "2h")
        #expect(age(.done(note: nil), idle: 240) == "4 分前")
        #expect(age(.done(note: nil), idle: 30) == "剛剛")
        #expect(age(.idle, idle: 9 * 3600) == "9 小時")
        #expect(age(.idle, idle: nil) == nil)
        #expect(age(.done(note: nil), idle: nil) == nil)
        #expect(age(.closed, idle: 240) == nil)
        #expect(age(.unknown, idle: 240) == nil)
        #expect(PanelCaption.pinAge(.running, startedAt: nil, idleSeconds: nil, now: now) == nil)
    }

    @Test("工單、agent：0 與不知道都不寫")
    func ticketsAndAgents() {
        #expect(PanelCaption.pinTickets(RowTicketProgress(done: 9, total: 10, running: 2))
                == "工單 9／10")
        func agents(_ running: Int, _ done: Int) -> String? {
            PanelCaption.pinAgents(PinnedRow.Agents(running: running, done: done))
        }
        #expect(agents(3, 12) == "agent 3 跑 12 完")
        #expect(agents(2, 0) == "agent 2 跑")
        #expect(agents(0, 6) == "agent 6 完")
        #expect(agents(0, 0) == nil)
        #expect(PanelCaption.pinAgents(nil) == nil)
    }

    @Test("釘選數與收掉的")
    func counts() {
        #expect(PanelCaption.pinCount(3) == "3 / 5")
        #expect(PanelCaption.morePins(2, waiting: 0) == "還有 2 個釘選")
        #expect(PanelCaption.morePins(2, waiting: 1) == "還有 2 個釘選（其中 1 個等你）")
        #expect(PanelCaption.morePins(0, waiting: 0) == nil)
    }

    @Test("橘點與「等你」只給回覆要你決定、又分在等你區的列")
    func awaitsDecision() {
        func row(_ kind: TurnHeadline.Kind?, needsHuman: Bool = false, setAside: Bool = false,
                 status: SessionRowStatus = .idle) -> PanelRowSummary {
            PanelRowSummary(id: "a", status: status, needsHuman: needsHuman,
                            headline: kind.map { TurnHeadline(kind: $0, text: "示範") },
                            idleSeconds: 60, isSetAside: setAside)
        }
        let done = SessionFinish(sessionId: "a", finishedAt: Date(timeIntervalSince1970: 0),
                                 ranFor: nil)
        #expect(PanelCaption.awaitsDecision(row(.decide)))
        #expect(PanelCaption.awaitsDecision(row(.decide, status: .finished(done))))
        // 等權限、問問題的另有自己的字。
        #expect(!PanelCaption.awaitsDecision(row(.decide, needsHuman: true)))
        #expect(!PanelCaption.awaitsDecision(row(nil, needsHuman: true)))
        #expect(!PanelCaption.awaitsDecision(row(.decide, setAside: true)))
        #expect(!PanelCaption.awaitsDecision(row(.look)))
        #expect(!PanelCaption.awaitsDecision(row(nil)))
    }

    @Test("「另有 N 個在釘選區」照區分開數；0 就不寫")
    func alsoPinned() {
        func row(_ id: String, needsHuman: Bool = false, busy: Bool = false,
                 pin: Int?) -> PanelRowSummary {
            PanelRowSummary(id: id, status: busy ? .busy : .idle, needsHuman: needsHuman,
                            headline: nil, idleSeconds: nil, pinOrder: pin)
        }
        let s = PanelSections([row("a", needsHuman: true, pin: 0),
                               row("b", needsHuman: true, pin: 1),
                               row("c", needsHuman: true, pin: nil),
                               row("d", busy: true, pin: 2),
                               row("e", busy: true, pin: nil)])
        #expect(PanelCaption.alsoPinned(.needsYou, in: s) == "另有 2 個在釘選區")
        #expect(PanelCaption.alsoPinned(.running, in: s) == "另有 1 個在釘選區")
        #expect(PanelCaption.alsoPinned(.idle, in: s) == nil)
        #expect(PanelCaption.alsoPinned(.look, in: s) == nil)
    }

    @Test("第二行放得下幾樣：照順序留，第一樣一定在", arguments: [
        (CGFloat(400), 4), (218, 4), (217, 3), (162, 3), (161, 2), (108, 2), (107, 1), (20, 1),
    ])
    func kept(available: CGFloat, count: Int) {
        // 累計（含間距 8）：100、108、162、218。
        #expect(PanelListLayout.pinDetailKept([100, 0, 46, 48], gap: 8, into: available) == count)
    }

    @Test("沒有東西就是 0；後面放得下、前面放不下的不插隊")
    func keptIsAPrefix() {
        #expect(PanelListLayout.pinDetailKept([], gap: 8, into: 300) == 0)
        #expect(PanelListLayout.pinDetailKept([100, 300, 10], gap: 8, into: 200) == 1)
    }

    @Test("可以看的精簡列：有話又有電腦標才拿掉來源標", arguments: [
        ("草稿", "WIN-DESKTOP", false), ("草稿", nil, true),
        (nil, "WIN-DESKTOP", true), (nil, nil, true),
    ] as [(String?, String?, Bool)])
    func origin(note: String?, machine: String?, shown: Bool) {
        #expect(PanelCaption.compactShowsOrigin(note: note, machine: machine) == shown)
    }
}

@Suite("釘選列第二行的固定位與空清單的字")
struct PinFinishCaptionTests {

    @Test("ctx 固定留在右邊：其他幾樣只能用扣掉它之後的寬度", arguments: [
        (CGFloat(40), CGFloat(286)), (0, 334), (400, 0),
    ])
    func room(reserved: CGFloat, left: CGFloat) {
        #expect(PanelListLayout.pinDetailRoom(reserved: reserved, gap: 8, into: 334) == left)
    }

    @Test("扣掉 ctx 之後，長條最先丟、再來 agent、再來工單", arguments: [
        // 那句話 100、工單 46、agent 48、長條 36；ctx 40 固定。累計 100、154、210、254。
        (CGFloat(302), 4), (301, 3), (258, 3), (257, 2), (202, 2), (201, 1), (60, 1),
    ])
    func order(available: CGFloat, count: Int) {
        let room = PanelListLayout.pinDetailRoom(reserved: 40, gap: 8, into: available)
        #expect(PanelListLayout.pinDetailKept([100, 46, 48, 36], gap: 8, into: room) == count)
    }

    @Test("「目前沒有執行中」：有 session 或有釘選就不寫", arguments: [
        (0, 0, true), (0, 1, false), (2, 0, false), (2, 1, false),
    ])
    func noSessions(rows: Int, pins: Int, written: Bool) {
        let expected = written ? "目前沒有執行中的 Claude Code session" : nil
        #expect(PanelCaption.noSessions(rows: rows, pins: pins) == expected)
    }
}
