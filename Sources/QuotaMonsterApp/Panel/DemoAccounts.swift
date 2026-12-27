import AppKit
import SwiftUI
import QuotaMonsterCore

/// `--demo-accounts <1|2|3>` 的合成資料，也給面板的接線測試用。
///
/// ⚠️ 帳號、方案名稱、百分比全部是編的；歸戶、挑列、算誰最緊走真的 `AccountBoard`。
@MainActor
enum DemoAccounts {

    static let counts = 1...3

    /// 一個合成帳號：它的資料夾、方案名、多久前問到的、有哪幾列。
    struct Spec {
        var folder: String?
        var plan: String?
        var age: TimeInterval = 10
        var rows: [UsageReportRow]
        var failure: UsageReportFailure? = nil
    }

    static func row(_ kind: UsageReportRow.Kind, _ percent: Int?, resetsIn: TimeInterval,
                    now: Date) -> UsageReportRow {
        UsageReportRow(kind: kind, percent: percent,
                       resetsAt: now.addingTimeInterval(resetsIn), isActive: false)
    }

    /// 預設帳號沒有 5 小時窗口；第二個三列都有、用得最兇；第三個沒有分模型、讀數舊 12 分鐘。
    static func specs(_ count: Int, now: Date) -> [Spec] {
        let week: TimeInterval = 3 * 86400, five: TimeInterval = 2 * 3600 + 14 * 60 + 30
        let all = [
            Spec(folder: nil, plan: "Ultra", rows: [
                row(.sevenDay, 20, resetsIn: week, now: now),
                row(.scoped(name: "Fable"), 8, resetsIn: week, now: now),
            ]),
            Spec(folder: ".claude-acct-b", plan: "Max", rows: [
                row(.fiveHour, 62, resetsIn: five, now: now),
                row(.sevenDay, 41, resetsIn: week + 86400, now: now),
                row(.scoped(name: "Fable"), 77, resetsIn: week + 86400, now: now),
            ]),
            Spec(folder: ".claude-acct-c", plan: "Pro", age: 12 * 60, rows: [
                row(.fiveHour, 4, resetsIn: 4 * 3600 + 41 * 60 + 30, now: now),
                row(.sevenDay, 11, resetsIn: week - 86400, now: now),
            ]),
        ]
        return Array(all.prefix(count))
    }

    static func board(_ specs: [Spec], nicknames: [String: String] = [:], now: Date) -> AccountBoard {
        let accounts = specs.enumerated().map { index, spec in
            ClaudeAccount(configDir: spec.folder.map { URL(fileURLWithPath: "/demo/\($0)") },
                          accountUUID: "demo-uuid-\(index)", planName: spec.plan)
        }
        var reports = UsageReportTracker()
        // 清單一個一個加長：沒問過的永遠排在問過的前面，所以這一輪問到的就是新加的那個。
        // `failure` 是那次成功到期後又問了一次而失敗；只支援一個帳號帶它，所以排最前面問。
        var listed: [String] = []
        let pairs = zip(accounts, specs).filter { $0.1.failure != nil }
            + zip(accounts, specs).filter { $0.1.failure == nil }
        for (account, spec) in pairs {
            listed.append(account.id)
            let asked = now.addingTimeInterval(-spec.age)
            _ = reports.next(accounts: listed, now: asked)
            reports.finished(account.id, .success(UsageReport(rows: spec.rows)), now: asked)
            guard let failure = spec.failure else { continue }
            let again = asked.addingTimeInterval(UsageReportTracker.interval)
            _ = reports.next(accounts: listed, now: again)
            reports.finished(account.id, .failure(failure), now: again)
        }
        return AccountBoard(accounts: accounts, sessionDirs: [:], statusLine: [], witnessed: [:],
                            claudeJSON: nil, reports: reports, nicknames: nicknames, now: now)
    }

    /// `DemoSections` 的前三列依序算在三個帳號上，再加兩個閒置列（其中一個標題特別長）；
    /// 其餘判不出來。
    static func sessionAccounts(_ board: AccountBoard) -> [String: String] {
        let ids = board.accounts.map(\.id)
        var out = Dictionary(uniqueKeysWithValues: ids.enumerated().map {
            ("demo-\($0.offset + 1)", $0.element)
        })
        out["demo-6"] = ids.first
        out["demo-12"] = ids.last
        return out
    }

    /// 一個只讀合成資料的 `DataStore`：家目錄是暫存資料夾，裡面放編的狀態列快取與歷史，
    /// 這樣預設帳號的每日圖畫得出來，又不會把這台機器的東西畫進 PNG。
    static func store(count: Int, now: Date) -> DataStore {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-demo-accounts-\(UUID().uuidString)")
        let cache = StatusLineCacheReader.defaultDirectory(home: home)
        try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        let t = Int(now.timeIntervalSince1970)
        let payload = """
        {"session_id":"demo-cache","prompt_cache":{"expires_at":\(t + 3600),"ttl":"1h"},
         "rate_limits":{"seven_day":{"used_percentage":20,"resets_at":\(t + 3 * 86400)}}}
        """
        try? Data(payload.utf8).write(to: cache.appendingPathComponent("demo-cache.json"))
        for (daysAgo, percent) in [(3.6, 3), (2.6, 9), (1.6, 14), (0.6, 18), (0.01, 20)] {
            let at = now.addingTimeInterval(-daysAgo * 86400)
            UsageHistory().append(UsageSample(at: at, fiveHour: nil, sevenDay: percent),
                                  to: UsageHistory.defaultURL(home: home))
            WatchLog().append(WatchLog.Mark(at: at, kind: .heartbeat, sawLiveReading: true),
                              to: WatchLog.defaultURL(home: home))
        }
        let store = DataStore(home: home)
        store.refresh()
        let board = board(specs(count, now: now), now: now)
        store.seedSyntheticAccounts(board, sessionAccounts: sessionAccounts(board))
        return store
    }

    /// 偏好視窗。⚠️ 不用 `ImageRenderer`：暱稱欄是 AppKit 包的 `TextField`，它畫不出來，
    /// 所以放進一扇**不顯示**的視窗再取圖。
    static func renderPreferences(path: String, count: Int, dark: Bool,
                                  machines: String? = nil, visibleHeight: CGFloat = 923) {
        let store = store(count: count, now: Date())
        if let machines { DemoMachines.apply(machines, to: store, now: store.lastRefresh) }
        // 跟 `PreferencesWindow` 同一個建構：扣掉標題列的上限，超過就捲。
        let view = PreferencesView(store: store, sounds: AlertSound.available(),
                                   maxHeight: visibleHeight - 32)
            .background(Color(nsColor: .windowBackgroundColor))
        let hosting = NSHostingView(rootView: view)
        let size = hosting.fittingSize
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2,
            pixelsHigh: Int(size.height) * 2, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0) else { print("render failed"); return }
        rep.size = size
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else {
            print("render failed"); return
        }
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        try? png.write(to: url)
        print("⚠️ 帳號是**合成**的（\(count) 個）")
        print("偏好視窗已渲染 → \(url.path)  (\(Int(size.width))×\(Int(size.height))pt)")
    }
}
