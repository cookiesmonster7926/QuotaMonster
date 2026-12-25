import Darwin
import Foundation
import QuotaMonsterCore

/// `QuotaMonsterApp --probe-rex`：真的掃一次本機的 Rex，印出活的 session 有幾個對得上 pane。
///
/// 執行一次 `rex do`，腳本只有讀取（`RexCommand.scanScript`），`--autostart=false` 所以不會啟動
/// server。走 `RemoteMonitor.run`（逾時收掉、stdout 寫暫存檔不用 pipe）、`RexScan`、`RexPaneMatch`。
///
/// ⚠️ **只印計數與狀態**：不印 session 名稱、標題、路徑，rex 的 stderr 也只印長度
/// （錯誤訊息裡可能帶使用者取的 label）。
///
/// 結束碼：0 ＝ 讀到了；1 ＝ 跑不起來、逾時、rex 回錯、或讀不懂；2 ＝ 找不到 rex。
@MainActor
enum ProbeRex {

    static func run() async -> Int32 {
        // GUI app 沒有 REX_* 環境變數。從 Rex 的 pane 裡跑這支時要拿掉，才走跟 app 一樣的路
        // —— 而且 REX_SERVER 可能指到別台機器，這支只看本機。
        for key in ProcessInfo.processInfo.environment.keys where key.hasPrefix("REX_") {
            unsetenv(key)
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard let exe = RexCommand.candidatePaths(home: home)
            .first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
            print("找不到 rex（候選路徑 \(RexCommand.candidatePaths(home: home).count) 個都沒有可執行檔）")
            return 2
        }

        var load = [Double](repeating: 0, count: 3)
        let loaded = getloadavg(&load, 3)
        let started = Date()
        let run = await RemoteMonitor.run(exe, RexCommand.scanArguments, home: home,
                                          timeout: RexCommand.timeout)
        print(String(format: "rex do：exit %@，%.2f 秒%@；load average %@",
                     run.exitCode.map { "\($0)" } ?? "—", Date().timeIntervalSince(started),
                     run.timedOut ? "，逾時" : "",
                     loaded == 3 ? load.map { String(format: "%.0f", $0) }.joined(separator: " ") : "—"))
        guard !run.launchFailed, !run.timedOut, run.exitCode == 0 else {
            // exit 4 ＝ 連不上 server〔實測 Rex 1.0.1，用假位址〕
            let why = run.launchFailed ? "跑不起來" : run.timedOut ? "超過時限被收掉"
                : run.exitCode == 4 ? "連不上 Rex server（沒在跑？）" : "rex 回錯"
            print("\(why)；stderr \(run.stderr.count) bytes（不印內容）")
            return 1
        }
        guard let scan = RexScan.parse(run.stdout) else {
            print("讀不懂 rex 的輸出（stdout \(run.stdout.count) bytes）")
            return 1
        }

        let count = { (n: Int?) in n.map { "\($0)" } ?? "—" }
        let local = scan.blocks.filter(scan.isLocal)
        let records = scan.blocks.flatMap(\.records)
        print("session \(count(scan.sessions))、block \(scan.blocks.count)（本機 \(local.count)）、"
              + "失敗的呼叫 \(count(scan.failedCalls))、缺 id 丟掉 \(scan.skippedBlocks)")
        print("紀錄 root \(records.filter { $0.id == nil }.count)、child \(records.filter { $0.id != nil }.count)")
        print("本機 pane 狀態：\(tally(local.map(\.state)))"
              + "；其中沒有任何紀錄的 \(local.filter(\.records.isEmpty).count)")

        // 跟面板同一條：註冊表 → pid＋啟動時間確認活著。
        let registry = SessionRegistryReader().read(directory: home.appendingPathComponent(".claude/sessions"))
        let pids = SessionStateResolver().resolve(registry).map(\.session.pid)
        let match = RexPaneMatch.match(pids: pids, scan: scan)
        print("活的 session \(pids.count) 個，對得上 Rex pane 的 \(match.panes.count) 個"
              + "（外來主機的 block \(match.foreignBlocks) 個沒有拿來對）")
        if !match.panes.isEmpty {
            print("  對上的：\(tally(match.panes.values.map(\.state)))")
        }
        if !match.unmatched.isEmpty {
            let n = { (r: RexUnmatched) in match.unmatched.values.filter { $0 == r }.count }
            print("  對不上 \(match.unmatched.count)：一個 pid 對到多個 pane \(n(.ambiguous))、"
                  + "只有 child 紀錄 \(n(.childOnly))、掃描裡沒有這個 pid \(n(.noRecord))")
            let hosts = match.unmatched.filter { $0.value == .noRecord }
                .map { RexHosting.classify(ancestorPaths: ancestorPaths($0.key)) }
            let h = { (k: RexHosting) in hosts.filter { $0 == k }.count }
            if !hosts.isEmpty {
                print("  「沒有這個 pid」的父行程鏈：herdr \(h(.herdr))、桌面 App \(h(.desktopApp))、"
                      + "Rex \(h(.rex))、其他 \(h(.other))")
            }
        }
        return 0
    }

    /// 固定順序的「狀態 個數」；0 的也印，才分得出「沒有」與「沒印」。
    private static func tally(_ states: [RexState]) -> String {
        let order: [(String, RexState)] = [
            ("working", .working), ("done", .done), ("idle", .idle),
            ("blocked(permission)", .blocked(.permission)), ("blocked(question)", .blocked(.question)),
            ("blocked(不知道)", .blocked(.unknown)), ("error", .error), ("unknown", .unknown),
        ]
        return order.map { name, state in "\(name) \(states.filter { $0 == state }.count)" }
            .joined(separator: "、")
    }

    /// 父行程鏈上各行程的執行檔路徑，由近到遠。只拿來分類，不印。
    private static func ancestorPaths(_ pid: Int32) -> [String] {
        var paths: [String] = []
        var current = pid
        for _ in 0..<OwningApplicationResolver.defaultMaxHops {
            guard let parent = SessionActivator.parentPid(current), parent > 1 else { break }
            var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            if proc_pidpath(parent, &buffer, UInt32(buffer.count)) > 0 {
                paths.append(String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) },
                                    as: UTF8.self))
            }
            current = parent
        }
        return paths
    }
}
