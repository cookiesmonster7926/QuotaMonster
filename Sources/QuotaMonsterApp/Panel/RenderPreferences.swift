import SwiftUI
import AppKit
import QuotaMonsterCore

/// `--render-prefs <file.png> --dark`：把偏好設定視窗離屏渲染成 PNG。
///
/// ⚠️ **這支診斷有兩個會讓它「說謊而不是沉默」的洞，都已經在 UI 那邊擋掉：**
/// 1. `Picker` 預設樣式是 `.menu`，離屏渲染會畫成一個紅色禁止符號 ——
///    那不是空白，是一張**看起來很正常但那個角落是假的圖**。
/// 2. `ScrollView` 在 `ImageRenderer` 底下畫成空的。
/// `PreferencesView` 因此完全不用這三個元件（連 `Menu` 也不用）。
///
/// 設定頁（`SettingsPage`）有 `ScrollView` 與 `TextField`，走 `snapshot` 的視窗取圖。
@MainActor
enum RenderPreferences {

    /// 放進一扇**不顯示**的視窗再取 2x 的圖 —— AppKit 包的元件也畫得出來。
    @discardableResult
    static func snapshot(_ view: some View, size: NSSize? = nil, dark: Bool, path: String) -> NSSize? {
        let hosting = NSHostingView(rootView: view)
        if size != nil { hosting.sizingOptions = [] }
        let size = size ?? hosting.fittingSize
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        // 捲動區要跑一圈 runloop 才排得出內容。
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2,
            pixelsHigh: Int(size.height) * 2, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0) else { print("render failed"); return nil }
        rep.size = size
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else {
            print("render failed"); return nil
        }
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        do { try png.write(to: url) } catch { print("寫不進 \(url.path)：\(error)"); return nil }
        return size
    }

    /// `--render-settings`。沒給 `--demo-*` 時畫的是目前實際的偏好與帳號。
    static func settings(path: String) {
        let arguments = CommandLine.arguments
        func value(after flag: String) -> String? {
            guard let j = arguments.firstIndex(of: flag) else { return nil }
            return arguments.count > j + 1 ? arguments[j + 1] : ""
        }
        let accounts = value(after: "--demo-accounts")
        let machines = value(after: "--demo-machines")
        var size = SettingsWindow.size
        if let text = value(after: "--size") {
            let parts = text.split(separator: "x").compactMap { Double($0) }
            guard parts.count == 2 else { print("--size 要寫成 寬x高"); exit(2) }
            size = NSSize(width: parts[0], height: parts[1])
        }

        let store: DataStore
        var page: SettingsPage
        if accounts != nil || machines != nil {
            let n = accounts.map { Int($0) ?? 0 } ?? 3
            guard DemoAccounts.counts.contains(n) else {
                print("--demo-accounts 要接 1、2 或 3"); exit(2)
            }
            store = DemoAccounts.store(count: n, now: Date())
            if let machines, !DemoMachines.apply(machines, to: store, now: store.lastRefresh) {
                print("--demo-machines 認得的情境：two|offline|loading|off|long"); exit(2)
            }
            page = SettingsPage(store: store, sounds: AlertSound.available())
            // 這個執行檔不是 .app，登入時啟動那一列本來不會畫 —— 用合成狀態畫出 app 裡的樣子。
            page.loginState = { .off }
            page.applyLogin = { _ in }
            print("⚠️ 帳號（\(n) 個）、電腦與登入時啟動的狀態是**合成**的")
        } else {
            store = DataStore()
            store.refresh()
            page = SettingsPage(store: store, sounds: AlertSound.available())
            print("⚠️ 這張圖用的是**目前實際的偏好檔**，不是合成資料。")
        }
        guard snapshot(page, size: size, dark: true, path: path) != nil else { exit(1) }
        print("設定頁已渲染 → \(path)  (\(Int(size.width))×\(Int(size.height))pt)")
    }

    static func run(path: String) {
        let store = DataStore()
        store.refresh()

        // ⚠️ 一定要看深色版：使用者的面板是深色的，這個專案已經兩次因為
        // 用淺色渲染判斷配色而得到相反的結論。
        let dark = CommandLine.arguments.contains("--dark")
        let view = PreferencesView(store: store, sounds: AlertSound.available())
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, dark ? .dark : .light)

        let natural = NSHostingController(rootView: view).view.fittingSize
        FileHandle.standardError.write(Data(
            "偏好視窗自然尺寸 \(Int(natural.width))×\(Int(natural.height))pt\n".utf8))

        let renderer = ImageRenderer(content: view.frame(width: natural.width,
                                                         height: natural.height))
        // ⚠️ scale 2 —— 這台機器是 Retina，2x 才是使用者每天真正看到的尺寸。
        renderer.scale = 2
        guard let img = renderer.nsImage,
              let tiff = img.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            print("render failed"); return
        }
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        try? png.write(to: url)
        print("偏好視窗已渲染 → \(url.path)")
        print("⚠️ 這張圖用的是**目前實際的偏好檔**，不是合成資料。")
        print("   音效清單掃到 \(AlertSound.available().count) 個。")
    }
}
