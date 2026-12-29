import AppKit
import Testing
@testable import QuotaMonsterApp

/// 主視窗的 ⌘Q、⌘M 與出貨的「看不看得到」。視窗只建不 order。
@Suite("主視窗 —— ⌘Q、⌘M、預設的看得到判斷", .serialized)
@MainActor
struct MainWindowKeysTests {

    typealias Rig = MainWindowTests.Rig

    private final class SpyWindow: MainNSWindow {
        var minimized = 0
        override func miniaturize(_ sender: Any?) { minimized += 1 }
    }

    private final class Count { var value = 0 }

    @Test("⌘Q 走結束流程；多按別的修飾鍵不算")
    func commandQ() async throws {
        let rig = try Rig()
        defer { rig.close() }
        try await rig.start()
        let quits = Count()
        let window = MainWindow(store: rig.store, feeds: rig.feeds, present: { _ in },
                                isSeen: { _ in false }, sounds: { [] },
                                quit: { quits.value += 1 })
        window.show(tab: .usage)
        let w = try #require(window.window)
        w.animationBehavior = .none
        defer { w.close() }
        _ = try MainWindowTests.key(w, "q", [.command, .shift])
        #expect(quits.value == 0)
        #expect(try MainWindowTests.key(w, "q"))
        #expect(quits.value == 1)
        ScreenGuard.check()
    }

    @Test("⌘M 縮小")
    func commandM() throws {
        let window = SpyWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                               styleMask: [.titled, .miniaturizable], backing: .buffered,
                               defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        defer { window.close() }
        #expect(try MainWindowTests.key(window, "m"))
        #expect(window.minimized == 1)
        ScreenGuard.check()
    }

    @Test("沒放上螢幕的視窗，出貨的判斷不算有人在看")
    func defaultSeenRule() async throws {
        let rig = try Rig()
        defer { rig.close() }
        try await rig.start()
        let window = MainWindow(store: rig.store, feeds: rig.feeds, present: { _ in },
                                sounds: { [] })
        window.show(tab: .usage)
        window.window?.animationBehavior = .none
        defer { window.window?.close() }
        #expect(try await !rig.usageRunsAfter100Seconds())
        window.show(tab: .tickets)
        #expect(try await !rig.boardRunsAfter10Seconds())
        ScreenGuard.check()
    }
}
