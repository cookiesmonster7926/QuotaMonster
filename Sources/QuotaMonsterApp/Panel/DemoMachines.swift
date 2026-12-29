import Foundation
import QuotaMonsterCore

/// `--demo-machines <情境>` 的合成資料，也給面板的接線測試用。
///
/// ⚠️ 只有**資料**是編的：電腦清單與 session 走 `RexHostsTracker` 的公開 API，合併走 `MachineBoard`，
/// 畫面照走出貨的那幾個 view。電腦名、標題全部是編的；不執行任何 `rex`。
@MainActor
enum DemoMachines {

    /// two＝兩台都正常、offline＝一台連不上、loading＝一台還沒讀到、off＝這台沒勾、long＝名稱很長。
    static let states = ["two", "offline", "loading", "off", "long"]

    static func sessions() -> [RemoteSession] {
        [RemoteSession(title: "示範：模型訓練紀錄", project: nil, status: .blocked),
         RemoteSession(title: "⠐ 示範：資料集切分", project: nil, status: .working),
         RemoteSession(title: "✳ 示範：評估指標整理", project: nil, status: .done),
         RemoteSession(title: "✳ ", project: nil, status: .idle),
         RemoteSession(title: "示範：環境設定", project: nil, status: .unknown)]
    }

    /// 在 `store` 上勾選電腦並塞一份合成的 Rex 主機狀態（偏好只改記憶體）。
    /// - Parameters:
    ///   - mac: 這台 Mac 的名字；nil ＝ Rex 沒回報。
    ///   - remote: 第一台遠端的名字。
    /// - Returns: false ＝ 不認得的情境。
    @discardableResult
    static func apply(_ state: String, to store: DataStore, now: Date,
                      mac: String? = "MAC-HOME", remote: String = "WIN-DESKTOP",
                      sessions: [RemoteSession]? = nil) -> Bool {
        guard states.contains(state) else { return false }
        let long = state == "long"
        let first = long ? "WIN-DESKTOP-RENDER-FARM-NODE-07" : remote
        let second = long ? "LAB-BOX-SECOND-FLOOR-CORNER" : "LAB-BOX"
        let ticked = ["offline", "loading", "long"].contains(state) ? [first, second] : [first]

        var p = store.preferences
        // 合成清單裡這兩台的 id 固定是 demo-1、demo-2。
        let ids = [first: "demo-1", second: "demo-2"]
        for name in ticked {
            guard let id = ids[name] else { continue }
            p.setMachine(MachineCatalog.rexKey(id), shown: true, name: name)
        }
        if state == "off" { p.setMachine(MachineCatalog.thisMacKey, shown: false) }
        store.setPreferences(p, persist: false)

        func host(_ id: String, _ label: String, sshOnly: Bool = false) -> RexHost {
            RexHost(id: id, label: label,
                    httpsAddress: sshOnly ? nil : "https://\(id).example.invalid", sshOnly: sshOnly)
        }
        func ago(_ s: TimeInterval) -> Date { now.addingTimeInterval(-s) }
        var t = RexHostsTracker()
        t.select(p.tickedMachineKeys)
        t.listStarted(now: ago(600))
        t.listRead(.success(RexHosts(
            homeLabel: long ? "MAC-HOME-STUDIO-UPSTAIRS" : mac,
            hosts: [host("demo-1", first), host("demo-2", second), host("demo-3", "SPARE-BOX"),
                    host("demo-4", "SSH-ONLY-HOST", sshOnly: true)])), now: ago(600))
        func scan(_ id: String, at: Date, _ result: Result<RexRemoteScan, RexMiss>) {
            let key = MachineCatalog.rexKey(id)
            let token = t.scanStarted(key, now: at)
            t.scanned(key, token: token, result, now: at)
        }
        scan("demo-1", at: ago(3),.success(RexRemoteScan(hostId: "demo-host-1",
                                                       sessions: sessions ?? self.sessions())))
        if state == "offline" {
            scan("demo-2", at: ago(240), .success(RexRemoteScan(hostId: "demo-host-2",
                                                                sessions: self.sessions())))
            scan("demo-2", at: ago(5), .failure(.timedOut))
        }
        if long {
            scan("demo-2", at: ago(3),.success(RexRemoteScan(
                hostId: "demo-host-2",
                sessions: [RemoteSession(title: "示範：一個非常非常長的分頁標題，長到一定要被截掉才放得下",
                                         project: nil, status: .working)])))
        }
        store.seedSyntheticRexHosts(t)
        return true
    }
}
