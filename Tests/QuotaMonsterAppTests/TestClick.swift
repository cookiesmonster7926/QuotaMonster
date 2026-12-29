import AppKit
import Testing

/// 在測試自己的視窗裡按一下滑鼠左鍵。只送進這個行程，不動使用者的滑鼠。
///
/// ⚠️ 點到文字欄（可以選取的字）就跳過，不送：它按下之後會自己跑迴圈等「放開」，
/// macOS 15 上永遠等不到，整套卡住〔實測，GitHub 的機器〕。先把「放開」排進佇列也不行：
/// 只要有人叫 `NSApplication.nextEvent`，測試行程的主迴圈就會停，以 0 結束、
/// 後面的測試都沒跑〔實測〕。
@MainActor
@discardableResult
func testClick(_ window: NSWindow, at point: NSPoint) -> Bool {
    if let content = window.contentView {
        let inside = content.superview?.convert(point, from: nil) ?? point
        var view = content.hitTest(inside)
        while let v = view {
            if v is NSTextField || v is NSText { return false }
            view = v.superview
        }
    }
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        guard let event = NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0,
            clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) else {
            Issue.record("做不出滑鼠事件")
            return false
        }
        window.sendEvent(event)
    }
    return true
}

@MainActor
@Suite("測試用的滑鼠")
struct TestClickTests {
    final class Target: NSView {
        var seen: [NSEvent.EventType] = []
        override func mouseDown(with event: NSEvent) { seen.append(event.type) }
        override func mouseUp(with event: NSEvent) { seen.append(event.type) }
    }

    /// 上半是可以選取的字，下半是一般的 view。
    @Test("一般的 view 按下與放開各收到一次；可以選取的字跳過，不會卡住")
    func skipsOnlyText() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 80))
        let target = Target(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
        let field = NSTextField(wrappingLabelWithString: "示範：可以選取的文字")
        field.isSelectable = true
        field.frame = NSRect(x: 0, y: 40, width: 200, height: 40)
        root.addSubview(target)
        root.addSubview(field)
        let window = NSWindow(contentRect: root.frame, styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = root
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.animationBehavior = .none
        window.orderFrontRegardless()
        defer { window.close() }
        #expect(!testClick(window, at: NSPoint(x: 20, y: 60)))
        #expect(target.seen.isEmpty)
        #expect(testClick(window, at: NSPoint(x: 20, y: 20)))
        #expect(target.seen == [.leftMouseDown, .leftMouseUp])
        ScreenGuard.check()
    }
}
