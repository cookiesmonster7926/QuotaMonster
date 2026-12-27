import Foundation
import QuotaMonsterCore

/// `--dump-tokens [--store <資料夾>] [--projects <資料夾>]`：跑一次用量帳本的更新，
/// 印每天四種 token 與統計。不印專案名與任何對話內容。
///
/// 沒給 `--store` 就寫在暫存資料夾、結束時刪掉，不碰真的存檔。
enum DumpTokens {

    static func run(arguments: [String]) -> Never {
        func value(after flag: String) -> String? {
            guard let i = arguments.firstIndex(of: flag) else { return nil }
            guard i + 1 < arguments.count, !arguments[i + 1].hasPrefix("--") else {
                print("\(flag) 後面要接資料夾")
                exit(2)
            }
            return arguments[i + 1]
        }
        let fm = FileManager.default
        let projects = value(after: "--projects").map { URL(fileURLWithPath: $0) }
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
        let given = value(after: "--store").map { URL(fileURLWithPath: $0) }
        let temporary = fm.temporaryDirectory.appendingPathComponent("qm-dump-tokens-\(UUID().uuidString)")
        let store = given ?? temporary
        if given == nil {
            print("沒給 --store：帳本寫在暫存資料夾，結束時刪掉（不碰真的存檔）")
        }

        Task.detached {
            do {
                let started = ContinuousClock.now
                let update = try await TokenUsageUpdater.update(projects: projects, store: store)
                let elapsed = ContinuousClock.now - started
                printDays(update.ledger)
                printStats(update, elapsed: elapsed, store: store)
                if given == nil { try? FileManager.default.removeItem(at: temporary) }
                exit(update.stats.projectsMissing ? 1 : 0)
            } catch {
                print("更新失敗：\(error)")
                if given == nil { try? FileManager.default.removeItem(at: temporary) }
                exit(1)
            }
        }
        dispatchMain()
    }

    private static func printDays(_ ledger: TokenLedger) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let report = ledger.report(from: Date(timeIntervalSince1970: 0), through: Date(),
                                   calendar: calendar)
        print("day\tinput\tcache_creation\tcache_read\toutput\ttotal")
        for (start, day) in report.days.sorted(by: { $0.key < $1.key }) {
            let d = calendar.dateComponents([.year, .month, .day], from: start)
            let name = String(format: "%04d-%02d-%02d", d.year ?? 0, d.month ?? 0, d.day ?? 0)
            let c = day.counts
            print("\(name)\t\(c.input)\t\(c.cacheCreation)\t\(c.cacheRead)\t\(c.output)\t\(c.total)")
        }
    }

    private static func printStats(_ update: TokenUpdate, elapsed: Duration, store: URL) {
        let s = update.stats
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        print("")
        print(String(format: "花了 %.3f 秒", seconds))
        print("檔：掃到 \(s.filesFound)、沒變沒開 \(s.filesUnchanged)、讀了 \(s.filesRead)"
              + "（從頭重讀 \(s.filesRewritten)）、讀不到 \(s.filesUnreadable)"
              + "、列不出的資料夾 \(s.foldersUnreadable)")
        print("讀了 \(s.bytesRead) bytes；用量行 \(s.records)；帳本 \(update.ledger.count) 筆，"
              + "這次新增或改變 \(s.changed)")
        let skipped = TokenSkip.allCases.map { "\($0) \(s.skipped[$0] ?? 0)" }
        print("不計的行：" + skipped.joined(separator: "、"))
        if s.projectsMissing { print("紀錄資料夾不在或列不出來") }
        if s.badLines > 0 { print("帳本壞行 \(s.badLines)") }
        if !s.setAside.isEmpty { print("改名留著：\(s.setAside.joined(separator: "、"))") }
        if s.compacted { print("這次整理了帳本") }
        for name in ["ledger.tsv", "progress.json"] {
            let size = (try? FileManager.default.attributesOfItem(
                atPath: store.appendingPathComponent(name).path))?[.size] as? NSNumber
            print("\(name)：\(size.map { "\($0.intValue) bytes" } ?? "—")")
        }
    }
}
