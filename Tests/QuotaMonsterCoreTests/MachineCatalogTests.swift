import Foundation
import Testing
@testable import QuotaMonsterCore

private let winAddress = "https://win-desktop.example.invalid"
private let rex = RexHosts(homeLabel: "MAC-HOME", hosts: [
    RexHost(id: "h-win", label: "WIN-DESKTOP", httpsAddress: winAddress),
    RexHost(id: "h-lab", label: "LAB-BOX", httpsAddress: "https://lab-box.example.invalid")])
private let herdr = [RemoteMachineInfo(id: "aaa", label: "win-desktop"),
                     RemoteMachineInfo(id: "bbb", label: "ALPHA")]

private func entry(_ key: String, in list: [MachineEntry]) -> MachineEntry {
    list.first { $0.key == key }!
}

@Suite("MachineCatalog —— 三個來源合成一份")
struct MachineCatalogTests {

    @Test("這台永遠第一，其他照名字排；同名的兩個來源各一筆、各用自己的 id 當 key")
    func merges() {
        let list = MachineCatalog.merge(rex: rex, herdr: herdr)
        #expect(list.map(\.key) == ["", "herdr:bbb", "rex:h-lab", "rex:h-win", "herdr:aaa"])
        #expect(list[0] == MachineEntry(key: "", name: "MAC-HOME", isThisMac: true,
                                        rexHostId: nil, rexLabel: "MAC-HOME", herdrId: nil))
        #expect(entry("rex:h-win", in: list)
                == MachineEntry(key: "rex:h-win", name: "WIN-DESKTOP", isThisMac: false,
                                rexHostId: "h-win", rexLabel: "WIN-DESKTOP", rexAddress: winAddress,
                                herdrId: nil))
        #expect(entry("herdr:aaa", in: list).rexAddress == nil)
        #expect(entry("herdr:bbb", in: list).rexLabel == nil)
        #expect(entry("herdr:bbb", in: list).herdrId == "bbb")
    }

    @Test("同一個 id 列兩次：固定取有 https 的那一筆，名字與位址出自同一筆，跟清單順序無關")
    func duplicateIdIsDeterministic() {
        let hosts = [RexHost(id: "d", label: "B-NAME", httpsAddress: "https://b.example.invalid"),
                     RexHost(id: "d", label: "A-SSH", httpsAddress: nil, sshOnly: true),
                     RexHost(id: "d", label: "C-NAME", httpsAddress: "https://c.example.invalid")]
        for order in [hosts, hosts.reversed()] {
            let list = MachineCatalog.merge(rex: RexHosts(homeLabel: "MAC-HOME", hosts: order), herdr: [])
            #expect(list.map(\.key) == ["", "rex:d"])
            #expect(list.last?.name == "B-NAME")
            #expect(list.last?.rexAddress == "https://b.example.invalid")
        }
    }

    @Test("沒有 id 的主機不列；同一個 id 有一筆跟這台同名，整個 id 都不列")
    func unidentifiable() {
        let list = MachineCatalog.merge(rex: RexHosts(homeLabel: "MAC-HOME", hosts: [
            RexHost(id: "", label: "NO-ID", httpsAddress: winAddress),
            RexHost(id: "me", label: "MAC-HOME", httpsAddress: nil),
            RexHost(id: "me", label: "OTHER", httpsAddress: winAddress)]), herdr: [])
        #expect(list.map(\.key) == [""])
        #expect(list[0].foldedKeys == ["rex:me"])
    }

    @Test("來源的順序換了，清單順序不變")
    func stableOrder() {
        let reversed = MachineCatalog.merge(
            rex: RexHosts(homeLabel: "MAC-HOME", hosts: rex.hosts.reversed()), herdr: herdr.reversed())
        #expect(reversed.map(\.key) == MachineCatalog.merge(rex: rex, herdr: herdr).map(\.key))
    }

    @Test("沒讀到 Rex：這台仍然在，名字是 nil")
    func noRex() {
        let list = MachineCatalog.merge(rex: nil, herdr: herdr)
        #expect(list.map(\.key) == ["", "herdr:bbb", "herdr:aaa"])
        #expect(list[0].name == nil)
    }

    @Test("跟這台同名的遠端併進這台，不會多出一列")
    func sameAsHome() {
        let hosts = RexHosts(homeLabel: "MAC-HOME",
                             hosts: [RexHost(id: "h0", label: "mac-home", httpsAddress: nil, sshOnly: true)])
        let list = MachineCatalog.merge(rex: hosts, herdr: [RemoteMachineInfo(id: "z", label: "Mac-Home")])
        #expect(list.count == 1)
        #expect(list[0].isThisMac)
        #expect(list[0].rexHostId == "h0")
        #expect(list[0].herdrId == "z")
        #expect(list[0].rexLabel == "MAC-HOME")
        #expect(list[0].rexUnsupportedReason == nil)       // 這台不用連，沒有支不支援的問題
    }

    @Test("沒有 https 位址的照列，帶著原因；原因分得出「只有 ssh」")
    func unsupported() {
        let hosts = RexHosts(homeLabel: "MAC-HOME", hosts: [
            RexHost(id: "s", label: "SSH-BOX", httpsAddress: nil, sshOnly: true),
            RexHost(id: "n", label: "NO-ADDRESS", httpsAddress: nil),
            RexHost(id: "w", label: "WIN-DESKTOP", httpsAddress: winAddress)])
        let list = MachineCatalog.merge(rex: hosts, herdr: [RemoteMachineInfo(id: "z", label: "ALPHA")])
        #expect(entry("rex:s", in: list).rexUnsupportedReason == "只能經 ssh 連線，這一版不支援")
        #expect(entry("rex:n", in: list).rexUnsupportedReason == "沒有可用的 https 位址，這一版不支援")
        #expect(entry("rex:w", in: list).rexUnsupportedReason == nil)
        #expect(entry("herdr:z", in: list).rexUnsupportedReason == nil)     // Rex 不認得它
        #expect(list[0].rexUnsupportedReason == nil)
    }
}

@Suite("偏好 —— 顯示哪幾台")
struct MachineSelectionTests {
    private let list = MachineCatalog.merge(rex: rex, herdr: herdr)

    private func shown(_ p: Preferences) -> [String] { list.filter(p.showsMachine).map(\.key) }
    private func scanned(_ p: Preferences) -> [String] { list.filter(p.scansRex).map(\.key) }

    private func temp() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("qm-machines-\(UUID().uuidString).json")
    }

    @Test("沒調過＝只有這台，一台都不用 Rex 連；磁碟上沒有這個 key")
    func defaultOnlyThisMac() throws {
        #expect(shown(.empty) == [""])
        #expect(scanned(.empty) == [])
        let url = temp()
        #expect(Preferences.save(.empty, to: url))
        #expect(try String(contentsOf: url, encoding: .utf8) == "{}")
    }

    @Test("舊偏好檔照樣讀得進來；開過遠端的人原本看得到的 herdr 機器還在，但不會因此用 Rex 去連")
    func legacyHerdrMachinesSurvive() throws {
        let url = temp()
        try Data(#"{"morningHour":9,"showsRemoteSessions":true}"#.utf8).write(to: url)
        let p = try #require(Preferences.load(url))
        #expect(p.morningHour == 9)
        #expect(shown(p) == ["", "herdr:bbb", "herdr:aaa"])
        #expect(scanned(p) == [])
    }

    @Test("勾一台新的，原本看得到的 herdr 機器不會跟著消失")
    func tickingKeepsLegacy() {
        var p = Preferences.empty
        p.showsRemoteSessions = true
        p.setMachine("rex:h-lab", shown: true)
        #expect(shown(p) == ["", "herdr:bbb", "rex:h-lab", "herdr:aaa"])
        #expect(scanned(p) == ["rex:h-lab"])
    }

    @Test("取消勾選蓋過舊行為；這台也可以不顯示")
    func untick() {
        var p = Preferences.empty
        p.showsRemoteSessions = true
        p.setMachine("herdr:bbb", shown: false)
        p.setMachine(MachineCatalog.thisMacKey, shown: false)
        #expect(shown(p) == ["herdr:aaa"])
        p.setMachine(MachineCatalog.thisMacKey, shown: true)
        #expect(shown(p) == ["", "herdr:aaa"])
        #expect(p.shownMachines == ["herdr:bbb": false])     // 預設值不落地
    }

    @Test("清單這次沒看到的機器，勾選與記下的名字存得住")
    func keepsUnseenSelection() throws {
        var p = Preferences.empty
        p.setMachine("rex:gone", shown: true, name: "GONE-BOX")
        p.setMachine("rex:h-lab", shown: true, name: "LAB-BOX")
        let url = temp()
        #expect(Preferences.save(p, to: url))
        var loaded = try #require(Preferences.load(url))
        _ = list.filter(loaded.showsMachine)
        loaded.setMachine("rex:h-lab", shown: false)
        #expect(loaded.shownMachines == ["rex:gone": true, "rex:h-lab": false])
        #expect(loaded.machineNames == ["rex:gone": "GONE-BOX", "rex:h-lab": "LAB-BOX"])
        #expect(loaded.tickedMachineKeys == ["rex:gone"])
    }

    @Test("記下的名字進檔前清掉控制字元；清完是空的不寫；這台不記")
    func recordedNamesAreCleaned() throws {
        var p = Preferences.empty
        p.setMachine("rex:a", shown: true, name: "PC\u{1B}[31m\n")
        p.setMachine("rex:b", shown: true, name: "\u{7}")
        p.setMachine(MachineCatalog.thisMacKey, shown: false, name: "MAC-HOME")
        let url = temp()
        #expect(Preferences.save(p, to: url))
        #expect(try #require(Preferences.load(url)).machineNames == ["rex:a": "PC[31m"])
    }

    @Test("只有 ssh 的主機：勾了照列，但不掃")
    func unsupportedIsNotScanned() {
        let hosts = RexHosts(homeLabel: "MAC-HOME", hosts: [
            RexHost(id: "s", label: "SSH-BOX", httpsAddress: nil, sshOnly: true)])
        let list = MachineCatalog.merge(rex: hosts, herdr: [])
        var p = Preferences.empty
        p.setMachine("rex:s", shown: true)
        #expect(list.filter(p.showsMachine).map(\.key) == ["", "rex:s"])
        #expect(list.filter(p.scansRex).map(\.key) == [])
    }

    @Test("只在 herdr 的機器勾了也沒有 Rex 可連；這台永遠不用 -S")
    func herdrOnlyAndThisMac() {
        var p = Preferences.empty
        p.setMachine("herdr:bbb", shown: true)
        p.setMachine(MachineCatalog.thisMacKey, shown: true)
        #expect(scanned(p) == [])
    }
}
