import AppKit
import SwiftUI
import QuotaMonsterCore

/// 把一扇視窗帶到最前面。測試換掉它 —— 才不會在跑測試時搶走焦點。
typealias PresentWindow = @MainActor (NSWindow) -> Void

enum WindowPresentation {
    /// ⚠️ accessory app 的視窗預設拿不到鍵盤焦點 ——
    /// 一定要先把 app 帶到前景，再 `makeKeyAndOrderFront`。
    static let front: PresentWindow = { window in
        NSApp.activate(ignoringOtherApps: true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }
}

/// **暫時**裝 `SettingsPage` 的視窗。app 主視窗做好後把頁面放進它的分頁，這個檔就拿掉。
@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate {

    static let size = NSSize(width: 1200, height: 724)
    static let minSize = NSSize(width: 760, height: 480)

    private(set) var window: NSWindow?
    private let present: PresentWindow

    init(present: @escaping PresentWindow = WindowPresentation.front) {
        self.present = present
    }

    func show(store: DataStore) {
        if let window {
            present(window)
            return
        }
        let hosting = FirstMouseHostingView(
            rootView: SettingsPage(store: store, sounds: AlertSound.available())
                .frame(minWidth: Self.minSize.width, minHeight: Self.minSize.height))
        // 只讓內容決定**下限**：理想大小與上限由視窗決定。
        // ⚠️ 直接設 `contentMinSize` 沒有用 —— hosting view 排版時會把它蓋掉
        //（〔實測〕`sizingOptions = []` 時讀回來是 0×0）。
        hosting.sizingOptions = [.minSize]
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: Self.size),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable],
                         backing: .buffered, defer: false)
        w.contentView = hosting
        w.title = "QuotaMonster 設定"
        w.appearance = NSAppearance(named: .darkAqua)
        // ⚠️ 不設 level：設定視窗是一扇普通視窗。
        w.hidesOnDeactivate = false
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.setContentSize(Self.fitted(NSScreen.main?.visibleFrame.size))
        w.center()
        window = w
        present(w)
    }

    /// 螢幕比 1200×724 小時縮到放得下，但不小於下限。28＝標題列。
    static func fitted(_ visible: NSSize?) -> NSSize {
        guard let visible else { return size }
        return NSSize(width: max(minSize.width, min(size.width, visible.width)),
                      height: max(minSize.height, min(size.height, visible.height - 28)))
    }

    /// 關掉就整個丟掉：下次打開是新的（不留捲動位置，也不在背後繼續重畫）。
    func windowWillClose(_ notification: Notification) {
        window?.contentView = nil
        window = nil
    }
}
