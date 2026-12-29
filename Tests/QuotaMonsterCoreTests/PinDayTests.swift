import Testing
import Foundation
@testable import QuotaMonsterCore

private typealias F = PinFixtures

/// 一天：釘三個 → 一個 /clear → 等你 → 先放著 → 新回覆 → 關掉 → 重開 app → --resume 回來。
/// 每一步問「畫面上會看到什麼」。
@Suite("釘選與先放著的一天")
struct PinDayTests {

    @Test("時間軸")
    func oneDay() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-day-\(UUID().uuidString)/pins.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        var board = PinStore.load(url).board
        var sessions = [F.session("a", pid: 1, title: "主線"),
                        F.session("b", pid: 2, title: "報表"),
                        F.session("c", pid: 3, title: "登入")]
        var rows = ["a": F.row("a", .busy), "b": F.row("b", .busy),
                    "c": F.row("c", F.finished(at: 10))]

        /// app 的一拍：先對應，有變才存，再組畫面。
        func tick() -> (saved: Bool, pinned: [PinnedRow], sections: PanelSections) {
            let present = sessions.compactMap { rows[$0.sessionId] }
            let changed = board.reconcile(sessions: sessions, rows: present)
            if changed { #expect(PinStore.save(board, to: url)) }
            return (changed,
                    board.pinnedRows(live: present.map { PinLiveDetail(row: $0) }),
                    PanelSections(board.apply(to: present)))
        }
        func press(_ change: (inout PinBoard) -> Void) {
            change(&board)
            #expect(PinStore.save(board, to: url))
        }
        func states(_ pinned: [PinnedRow]) -> [PinnedRow.State] { pinned.map(\.state) }

        // 1. 早上：釘三個。
        press { b in for s in sessions { #expect(b.pin(s) == nil) } }
        var t = tick()
        #expect(states(t.pinned) == [.running, .running, .done(note: nil)])
        #expect(PanelCaption.totals(t.sections) == "0 等你 · 2 執行 · 1 可以看 · 0 閒置")

        // 2. 主線 /clear：同一格、編號換了。
        sessions[0] = F.session("a2", pid: 1, title: "主線（新的一段）")
        rows["a"] = nil
        rows["a2"] = F.row("a2", .busy)
        t = tick()
        #expect(t.saved)
        #expect(t.pinned.map(\.id) == ["a2", "b", "c"])
        #expect(t.pinned.map(\.title) == ["主線（新的一段）", "報表", "登入"])
        #expect(t.sections.pinned.map(\.id) == ["a2", "b", "c"])
        #expect(t.sections.running.isEmpty)

        // 3. 報表要你決定。
        rows["b"] = F.row("b", headline: F.decide("先重構還是先補測試"))
        t = tick()
        #expect(states(t.pinned).dropFirst().first == .waiting(.decision("先重構還是先補測試")))
        #expect(t.sections.waitingCount == 1)

        // 4. 先放著：橘色的數字歸零。
        press { b in #expect(b.setAside(rows["b"]!) == true) }
        t = tick()
        #expect(states(t.pinned).dropFirst().first == .idle)
        #expect(t.sections.waitingCount == 0)
        #expect(GlyphTooltip.replies(board.apply(to: Array(rows.values))).decide == 0)
        #expect(!tick().saved)

        // 5. 新回覆：又回到等你，紀錄清掉。
        rows["b"] = F.row("b", headline: F.decide("要不要換字型"))
        t = tick()
        #expect(t.saved && board.setAside.isEmpty)
        #expect(states(t.pinned).dropFirst().first == .waiting(.decision("要不要換字型")))

        // 6. 這一則也先放著，然後關掉那個 session。
        press { b in #expect(b.setAside(rows["b"]!) == true) }
        let reply = rows["b"]
        sessions.remove(at: 1)
        rows["b"] = nil
        t = tick()
        #expect(states(t.pinned) == [.running, .closed, .done(note: nil)])
        #expect(t.pinned.dropFirst().first?.title == "報表")   // 不用下標：紅的時候不可以 trap

        // 7. 重開 app：釘選與順序都在，完成標記沒了。
        board = PinStore.load(url).board
        rows["c"] = F.row("c")
        t = tick()
        #expect(t.pinned.map(\.id) == ["a2", "b", "c"])
        #expect(states(t.pinned) == [.running, .closed, .idle])

        // 8. --resume 回來：同一格、新行程；同一則回覆仍算放著。
        sessions.append(F.session("b", pid: 9, start: 3600, title: "報表"))
        rows["b"] = reply
        t = tick()
        #expect(t.saved)
        #expect(board.pins.dropFirst().first?.process?.pid == 9)
        #expect(states(t.pinned).dropFirst().first == .idle)
        #expect(t.sections.waitingCount == 0)

        // 9. 使用者回了它，開始跑。
        rows["b"] = F.row("b", .busy)
        t = tick()
        #expect(states(t.pinned).dropFirst().first == .running)
        #expect(board.setAside.isEmpty)
    }
}
