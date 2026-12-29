import Foundation
import SwiftUI
import Testing
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// 勾選框：勾著的一定取消得掉，就算那台已經連不了。機器名是編的，不執行任何外部程式。
@Suite("勾選框 — 勾著而不支援")
@MainActor
struct MachineConsentViewTests {

    private static func sshOnly() -> RexHosts {
        RexHosts(homeLabel: "MAC-HOME", hosts: [
            RexHost(id: "h-mine", label: "PC", httpsAddress: nil, sshOnly: true)])
    }

    /// 勾的時候有 https，之後清單變成只剩 ssh。
    private func store() throws -> DataStore {
        let s = DataStore(home: FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-consent-\(UUID().uuidString)"))
        var t = RexHostsTracker()
        t.listStarted(now: Date())
        t.listRead(.success(RexHosts(homeLabel: "MAC-HOME", hosts: [
            RexHost(id: "h-mine", label: "PC", httpsAddress: "https://mine.example.invalid")])),
                   now: Date())
        s.seedSyntheticRexHosts(t)
        var p = s.preferences
        for key in try #require(s.machineBoard.choices.last).keys { p.setMachine(key, shown: true) }
        s.setPreferences(p, persist: false)
        t.select(p.tickedMachineKeys)
        t.listRead(.success(Self.sshOnly()), now: Date())
        s.seedSyntheticRexHosts(t)
        return s
    }

    @Test("按勾選框取消得掉；取消之後那一格停用", arguments: [false, true])
    func theTickedBoxCanStillBeCleared(detailed: Bool) throws {
        let s = try store()
        let list = MachineChecklist(store: s, detailed: detailed).frame(width: 344)
        let panel = PanelMachinesTests()
        #expect(s.machineBoard.choices.last?.isShown == true)
        // 第一列是這台 Mac；從它下面開始往下點。
        panel.clickColumn(list, x: 6, from: 18) {
            s.machineBoard.choices.last?.isShown == false
        }
        #expect(s.machineBoard.choices.last?.isShown == false)
        #expect(s.preferences.shownMachines?[""] == nil, "不可以點到這台 Mac")
        // 現在沒勾而且不支援：再怎麼點都不寫。
        panel.clickColumn(list, x: 6, from: 18) { false }
        #expect(s.machineBoard.choices.last?.isShown == false)
    }
}
