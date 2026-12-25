import Foundation
import AppKit
import QuotaMonsterCore

/// `QuotaMonsterApp --bench-refresh [n]`：量一拍 `DataStore.refresh()` 要多久。
///
/// ### 它回答哪一個問題
/// 「面板每 3 秒刷新一次，那一拍在 main actor 上花掉多少時間？」
/// 〔實測 2026-09-22〕在增量讀取之前，這台機器上第二拍之後每拍仍然要把
/// 每一個活著的 session 的母 transcript **整份重新解析**一次。
///
/// ### ⚠️ 第一拍與其餘的必須分開報
/// 第一拍是**補課**：游標從 0 開始，整份讀完。把它混進平均數會同時
/// 高估穩態成本、低估補課成本 —— 兩個數字都變成沒有意義的第三個數字。
/// （同一個錯在這個 repo 的快取新鮮度上犯過：把「什麼時候寫的」
/// 與「內容什麼時候量的」混成一個數。）
///
/// 它**不能**證明的事：實際 app 的一拍還包含 SwiftUI 重繪與通知送出，
/// 這裡只量 `refresh()`。
///
/// ### `--with-completions`
/// 預設**不含完成偵測**（`detectsCompletions` 只在 `start()` 打開，而這裡不走
/// `start()`）。加上 `--with-completions` 才打開那一段，而且只打開那一段：
/// 不發通知、不出聲、不寫 `notify-state.json`（見 `enableCompletionDetectionForBench`）。
///
/// ⚠️ 打開之後仍然量不到讀尾端：一份 transcript 要安靜滿
/// `CompletionTracker.settleWindow`（90 秒）才會被讀，而這裡是背靠背連跑、
/// 第一次看到的那一拍只記 mtime —— 整趟沒跑超過 90 秒就一次都不會讀。
@MainActor
enum BenchRefresh {
    static func run(iterations: Int,
                    withCompletions: Bool = CommandLine.arguments.contains("--with-completions")) {
        let store = DataStore()
        if withCompletions { store.enableCompletionDetectionForBench() }
        var ms: [Double] = []
        var firstScan: DataStore.CompletionScan?
        for _ in 0..<max(iterations, 2) {
            // ⚠️ `autoreleasepool` 不可省，而且要**包在計時裡面**。
            // 這支是純 CLI 迴圈，沒有 runloop 幫忙排乾 pool ——〔code review 2026-09-22〕
            // 少了它每拍 RSS 長約 5MB 且不封頂，跑久了量到的就不只是 refresh 的成本。
            // 放在計時窗口內是因為排乾的成本本來就屬於那一拍
            // （與這個檔頭「第一拍與其餘分開報」同一條理由）。
            let t0 = DispatchTime.now().uptimeNanoseconds
            autoreleasepool { store.refresh() }
            let t1 = DispatchTime.now().uptimeNanoseconds
            ms.append(Double(t1 - t0) / 1_000_000)
            // 只有第一拍的名單有意思：補讀過一次之後，之後每拍只讀新增的部分。
            if ms.count == 1 { firstScan = store.completionScan }
        }
        let first = ms[0]
        let rest = Array(ms.dropFirst()).sorted()
        let median = rest[rest.count / 2]

        print("每拍 refresh() 的耗時（毫秒）")
        print("  session \(store.sessions.count) 個，agent 樹 \(store.trees.count) 棵")
        // ⚠️ 只印個數與大小，不印路徑 —— 那裡面是專案名稱。
        if let scan = firstScan {
            let bytes = scan.backfilled.reduce(0) { sum, url in
                let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
                return sum + ((attrs?[.size] as? Int) ?? 0)
            }
            print("  含完成偵測：看 \(scan.transcripts) 份 transcript，第一拍另外補讀 "
                + "\(scan.backfilled.count) 份、共 \(String(format: "%.1f", Double(bytes) / 1_000_000)) MB")
        }
        print("  第一拍（補課，游標從 0 開始）  \(String(format: "%.1f", first))")
        print("  其餘 \(rest.count) 拍  中位 \(String(format: "%.1f", median))"
            + "  最小 \(String(format: "%.1f", rest.first ?? 0))"
            + "  最大 \(String(format: "%.1f", rest.last ?? 0))")
        print("  逐拍：" + ms.map { String(format: "%.0f", $0) }.joined(separator: " "))
        // 面板的節奏是 3000 毫秒一拍 —— 穩態超過它的十分之一就值得說一句。
        let budget = DataStore.refreshInterval * 1000 / 10
        if median > budget {
            print("  ⚠️ 穩態中位 \(String(format: "%.1f", median)) 毫秒 > 一拍預算的十分之一"
                + "（\(String(format: "%.0f", budget)) 毫秒）")
        }
    }
}
