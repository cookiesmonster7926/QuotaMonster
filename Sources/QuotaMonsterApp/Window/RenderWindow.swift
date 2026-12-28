import AppKit
import QuotaMonsterCore

/// `--render-window <png> --tab usage|tickets|settings [--home <夾>] [--store <夾>] [--memory]`
///
/// 走出貨的同一條接線（監看器 → 模型 → view），等第一輪跑完，把整扇視窗畫成 2x 的圖。
///
/// - **視窗從頭到尾不放上螢幕。** 紅綠燈與分頁列是離屏畫的。
/// - 不寫 `--home` 底下任何東西：看板的檔與派工紀錄複製到暫存資料夾再讀；
///   帳本寫在 `--store`，沒給就寫在暫存資料夾。
/// - `--memory`：另外印各階段的 `phys_footprint`（沒放上螢幕，不含視窗的繪圖緩衝）。
@MainActor
enum RenderWindow {

    static func run(arguments: [String]) async -> Int32 {
        func value(after flag: String) -> String? {
            guard let j = arguments.firstIndex(of: flag), arguments.count > j + 1 else { return nil }
            return arguments[j + 1]
        }
        func folder(_ flag: String) -> URL? {
            value(after: flag).map {
                URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true)
            }
        }
        guard let path = value(after: "--render-window"), !path.hasPrefix("--"),
              let tab = MainTab(rawValue: value(after: "--tab") ?? "usage") else {
            print("用法：--render-window <png> --tab usage|tickets|settings [--home <夾>] [--store <夾>] [--memory]")
            return 2
        }
        let home = folder("--home") ?? FileManager.default.homeDirectoryForCurrentUser
        let memory = arguments.contains("--memory")

        let files = FileManager.default
        let scratch = files.temporaryDirectory.appendingPathComponent("qm-render-\(UUID().uuidString)")
        defer { try? files.removeItem(at: scratch) }
        let boardHome = scratch.appendingPathComponent("home", isDirectory: true)
        do {
            for relative in [BoardShareReader.relativeDirectory, BoardHistory.relativeDirectory] {
                let source = home.appendingPathComponent(relative)
                let target = boardHome.appendingPathComponent(relative)
                guard files.fileExists(atPath: source.path) else { continue }
                try files.createDirectory(at: target.deletingLastPathComponent(),
                                          withIntermediateDirectories: true)
                try files.copyItem(at: source, to: target)
            }
        } catch {
            print("複製看板檔失敗：\(error.localizedDescription)")
            return 1
        }

        let feeds = MainFeeds.live(home: home,
                                   ledgerStore: folder("--store")
                                       ?? scratch.appendingPathComponent("ledger"),
                                   boardHome: boardHome)
        // 只讀偏好；不 `refresh()`（那會清舊的快取檔）。
        let store = DataStore(home: home)
        let window = MainWindow(store: store, feeds: feeds, present: { _ in },
                                isSeen: { _ in true })
        defer {
            window.window?.close()
            feeds.stop()
        }

        if memory { report("啟動後、監看器還沒開始") }
        var peak = footprint()
        let began = Date()
        feeds.start()
        while feeds.usage.isRunning || feeds.board.isRunning {
            guard Date().timeIntervalSince(began) < 900 else {
                print("等了 15 分鐘第一輪還沒跑完")
                return 1
            }
            peak = max(peak, footprint())
            await pause(0.05)
        }
        if memory {
            print(String(format: "第一輪 %.0f 秒，峰值 %.1f MB", Date().timeIntervalSince(began),
                         Double(peak) / 1_048_576))
            await pause(30)
            report("第一輪跑完 30 秒後（視窗沒開）")
        }

        window.show(tab: tab)
        window.window?.setContentSize(MainWindow.size)
        await pause(1.5)
        guard let size = snapshot(window.window, path: path) else { return 1 }
        print("主視窗（\(tab.rawValue)）已渲染 → \(path)  (\(Int(size.width))×\(Int(size.height))pt)")

        guard memory else { return 0 }
        // 開關三輪：停在同一個高度是一次性的成本，一輪比一輪高才是有東西沒放。
        for round in 1...3 {
            if round > 1 {
                window.show(tab: .usage)
                window.window?.setContentSize(MainWindow.size)
            }
            for tab in MainTab.allCases + [.usage] {
                window.select(tab)
                await pause(1.5)
                _ = snapshot(window.window, path: nil)
                if round == 1 { report("開窗、\(tab.title)分頁") }
            }
            if round > 1 { report("第 \(round) 輪開窗（三個分頁看過一遍）") }
            window.window?.close()
            await pause(30)
            report("第 \(round) 輪關窗 30 秒後")
        }
        return 0
    }

    /// 連標題列（紅綠燈）一起畫。`path` nil ＝ 只畫不存（量記憶體用）。
    private static func snapshot(_ window: NSWindow?, path: String?) -> NSSize? {
        guard let content = window?.contentView, let frame = content.superview else { return nil }
        frame.layoutSubtreeIfNeeded()
        let size = frame.bounds.size
        let width = Int(size.width) * 2, height = Int(size.height) * 2
        // 緩衝自己 `mmap`：`malloc` 的大塊 free 掉之後會留著當快取，量到的就是診斷自己的圖。
        let bytes = width * height * 4
        guard let buffer = mmap(nil, bytes, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0),
              buffer != MAP_FAILED else { return nil }
        defer { munmap(buffer, bytes) }
        return autoreleasepool { () -> NSSize? in
            var planes: [UnsafeMutablePointer<UInt8>?] = [
                buffer.assumingMemoryBound(to: UInt8.self), nil, nil, nil, nil,
            ]
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: &planes, pixelsWide: width, pixelsHigh: height,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: width * 4, bitsPerPixel: 32)
            else { return nil }
            rep.size = size
            frame.cacheDisplay(in: frame.bounds, to: rep)
            guard let path else { return size }
            guard let png = rep.representation(using: .png, properties: [:]) else { return nil }
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            do { try png.write(to: url) } catch {
                print("寫不進 \(url.path)：\(error)")
                return nil
            }
            return size
        }
    }

    private static func pause(_ seconds: TimeInterval) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    private static func report(_ label: String) {
        print(String(format: "%@：%.1f MB", label, Double(footprint()) / 1_048_576))
    }

    private static func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size
                                           / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }
}
