import Foundation
import QuotaMonsterCore

/// `--dump-tokens [--store <資料夾>] [--projects <資料夾>] [--projects-summary]`：跑一次用量帳本的
/// 更新，印每天四種 token 與統計。不印專案名與任何對話內容。
///
/// `--projects-summary` 改印專案歸類的數字（併零碎資料夾之前與之後），同樣不印名字與路徑。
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
        let summaryOnly = arguments.contains("--projects-summary")
        let home = fm.homeDirectoryForCurrentUser.path

        Task.detached {
            do {
                let started = ContinuousClock.now
                let update = try await TokenUsageUpdater.update(projects: projects, store: store)
                let elapsed = ContinuousClock.now - started
                if summaryOnly {
                    printProjects(update, home: home)
                } else {
                    printDays(update.ledger)
                    printStats(update, elapsed: elapsed, store: store)
                }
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

    /// 整本帳的專案集中度。總量是四種 token 合計，沒寫 `cwd` 的也算在分母裡。
    /// 「退路」＝ git 確認不了、也不是家目錄與暫存類的專案。
    private static func printProjects(_ update: TokenUpdate, home: String) {
        let s = update.stats
        if s.projectsMissing { print("紀錄資料夾不在或列不出來") }
        if s.filesUnreadable > 0 || s.foldersUnreadable > 0 {
            print("讀不到的檔 \(s.filesUnreadable)、列不出的資料夾 \(s.foldersUnreadable)：數字不完整")
        }

        let calendar = Calendar(identifier: .gregorian)
        func totals(_ projectID: (String) -> String) -> [String?: Int] {
            let report = update.ledger.report(from: Date(timeIntervalSince1970: 0), through: Date(),
                                              calendar: calendar, projectID: projectID)
            var totals: [String?: Int] = [:]
            for day in report.days.values {
                for (id, counts) in day.projects { totals[id, default: 0] += counts.total }
            }
            return totals
        }

        let cwds = update.ledger.workingDirectories
        var resolver = ProjectResolver(home: home)
        let grouping = resolver.grouping(of: cwds)
        let before = totals { resolver.project(for: $0).id }
        let after = totals(grouping.id(of:))
        let all = after.values.reduce(0, +)
        func share(_ part: Int) -> String {
            all > 0 ? String(format: "%.1f%%", Double(part) / Double(all) * 100) : "—"
        }
        print("幾個 cwd：\(cwds.count)；沒寫 cwd 的訊息佔總量 \(share(after[nil] ?? 0))")

        let columns: [(String, [String?: Int], (String) -> String)] = [
            ("併之前", before, { resolver.project(for: $0).id }),
            ("併之後", after, grouping.id(of:)),
        ]
        for (label, totals, projectID) in columns {
            let projects = totals.compactMap { id, total in id.map { (id: $0, total: total) } }
            let sorted = projects.map(\.total).sorted(by: >)
            let top = [1, 5, 10, 20].map { share(sorted.prefix($0).reduce(0, +)) }
            var fallback: Set<String> = []
            for cwd in cwds where !resolver.isInGit(cwd) {
                let project = resolver.describe(projectID(cwd))
                if !project.isHome && !project.isTemporary { fallback.insert(project.id) }
            }
            let fallbackTotal = fallback.reduce(0) { $0 + (totals[$1] ?? 0) }
            print("\(label)：專案 \(projects.count) 個；前 1／5／10／20 個佔 \(top.joined(separator: "／"))"
                  + "；退路專案 \(fallback.count) 個佔 \(share(fallbackTotal))")
        }
        print("併之後的暫存類佔 \(share(after[ProjectResolver.temporaryID] ?? 0))")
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
