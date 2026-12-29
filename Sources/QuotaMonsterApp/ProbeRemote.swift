import Foundation
import QuotaMonsterCore

/// `QuotaMonsterApp --probe-remote`：真的問一次 herdr，印出 herdr 那邊的機器狀態。
///
/// ⚠️ **會真的執行 herdr**（它再經 SSH 去問遠端機器）—— 這是使用者主動下的指令，與偏好開關無關，
/// 與 `--probe-update` 會真的連網是同一個理由。跟 app 走同一條路：同一個 `RemoteMonitor.run`、
/// 同一個 `HerdrOutput`、同一個 `RemoteTracker`。
///
/// 偏好裡明確取消勾選的機器不連，只印跳過幾台。
///
/// 結束碼：0 ＝ 要連的每台都讀到了；1 ＝ 有機器讀不到（或整區只有一行說明）；2 ＝ 沒裝 herdr。
@MainActor
enum ProbeRemote {

    /// - Parameters: 正式路徑一律用預設值；測試換成暫存的家目錄與假的執行檔。
    static func run(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        find: (URL) -> URL? = { home in
            HerdrCommand.candidatePaths(home: home)
                .first { FileManager.default.isExecutableFile(atPath: $0.path) }
        },
        emit: (String) -> Void = { print($0) }
    ) async -> Int32 {
        guard let exe = find(home) else {
            emit("找不到 herdr（找過：\(HerdrCommand.candidatePaths(home: home).map(\.path).joined(separator: "、"))）")
            return 2
        }
        emit("herdr：\(exe.path)")
        // 使用者明確取消勾選的那幾台不連。
        let hidden = (Preferences.load(Preferences.defaultURL(home: home)) ?? .empty).hiddenMachineKeys
        var t = RemoteTracker()
        t.hide(hidden)
        let started = Date()
        let list = await RemoteMonitor.run(exe, HerdrCommand.machineList, home: home)
        emit(String(format: "machine list：exit %@，%.2f 秒",
                    list.exitCode.map { "\($0)" } ?? "—", Date().timeIntervalSince(started)))
        t.machinesRead(HerdrOutput.machines(list), now: Date())
        let skipped = t.machineIds.filter { hidden.contains(MachineCatalog.herdrKey($0)) }
        if !skipped.isEmpty { emit("跳過 \(skipped.count) 台取消勾選的機器") }
        for id in t.machineIds where !skipped.contains(id) {
            guard let argv = HerdrCommand.agentList(machineId: id) else { continue }
            let s = Date()
            let run = await RemoteMonitor.run(exe, argv, home: home)
            emit(String(format: "agent list（%@）：exit %@，%.2f 秒%@", String(id.prefix(8)),
                        run.exitCode.map { "\($0)" } ?? "—", Date().timeIntervalSince(s),
                        run.timedOut ? "，逾時" : ""))
            t.agentsRead(machineId: id, HerdrOutput.agents(run), now: Date())
        }
        emit("")
        switch t.view(now: Date()) {
        case .hidden:
            // 每一台都取消勾選：不是「沒裝 herdr」，也沒有哪一台讀不到。
            if !skipped.isEmpty { return 0 }
            emit("整區不畫")
            return 2
        case .notice(let text):
            emit("電腦：\(text)")
            return 1
        case .machines(let cards, let listNote):
            var ok = listNote == nil
            if let listNote { emit("⚠ \(listNote)") }
            for c in cards {
                emit("\(c.warning ? "⚠ " : "")\(c.label)　\(c.caption)")
                if let counts = c.counts {
                    emit("  " + (c.note ?? counts.map(\.text).joined(separator: "　"))
                         + (c.countsDimmed ? "（調暗）" : ""))
                }
                for w in c.waiting {
                    let name = RemoteWords.waitingLabel(w)
                    emit("  ▌\(name.main)\(name.sub.map { "  \($0)" } ?? "")　等你回覆")
                }
                if c.warning { ok = false }
            }
            return ok ? 0 : 1
        }
    }
}
