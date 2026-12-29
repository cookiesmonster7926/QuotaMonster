import AppKit
import Testing

/// 測試不可以把視窗開到使用者的螢幕上。用到視窗的測試收尾時叫 `check()`。
///
/// ⚠️ 有標題列的視窗一 order 就會被系統拉回螢幕內，移到 (-20000, -20000) 沒有用。
enum ScreenGuard {
    /// 判斷本身是純的：它抓不抓得到，用假資料驗，不需要真的開一扇。
    static func intrudes(visible: Bool, frame: NSRect, screens: [NSRect]) -> Bool {
        visible && screens.contains { $0.intersects(frame) }
    }

    @MainActor
    static func check(_ location: SourceLocation = #_sourceLocation) {
        let screens = NSScreen.screens.map(\.frame)
        let offenders = NSApplication.shared.windows
            .filter { intrudes(visible: $0.isVisible, frame: $0.frame, screens: screens) }
            .map { "\(type(of: $0)) \($0.title) \($0.frame)" }
        #expect(offenders.isEmpty, "螢幕上有測試開的視窗：\(offenders)", sourceLocation: location)
    }
}

@Suite("測試不開視窗到螢幕上 —— 判斷本身")
struct ScreenGuardTests {
    private let screens = [NSRect(x: 0, y: 0, width: 1470, height: 956)]

    @Test("看得見而且壓在螢幕上才算")
    func rule() {
        let center = NSRect(x: 500, y: 300, width: 400, height: 300)
        let away = NSRect(x: -20_000, y: -20_000, width: 400, height: 300)
        let edge = NSRect(x: -390, y: 0, width: 400, height: 300)
        #expect(ScreenGuard.intrudes(visible: true, frame: center, screens: screens))
        #expect(ScreenGuard.intrudes(visible: true, frame: edge, screens: screens))
        #expect(!ScreenGuard.intrudes(visible: true, frame: away, screens: screens))
        #expect(!ScreenGuard.intrudes(visible: false, frame: center, screens: screens))
    }
}
