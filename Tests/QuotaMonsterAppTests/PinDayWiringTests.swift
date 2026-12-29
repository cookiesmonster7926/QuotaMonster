import Foundation
import AppKit
import SwiftUI
import Testing
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// 釘選接上真資料：`DataStore.refresh()` → 存檔 → `SessionListModel`。
/// 假家目錄、合成內容。pid 借用本來就在跑的行程（只讀啟動時間，不啟動任何東西）。
@MainActor
private final class PinHome {
    let root: URL
    let other: String
    /// 四個活著的行程：甲、乙、丙、丙 `--resume` 回來的那個。
    let pids: [Int32]

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-pinday-\(UUID().uuidString)")
        other = root.appendingPathComponent(".claude-b").path
        let mine = [getpid(), getppid()]
        let others = (2..<100_000).lazy.map { Int32($0) }
            .filter { !mine.contains($0) && ProcessLiveness.processStartTime($0) != nil }
        pids = mine + Array(others.prefix(2))
        #expect(Set(pids).count == 4)
        for dir in [".claude/sessions", ".claude/projects/-tmp-fake"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(dir),
                                                    withIntermediateDirectories: true)
        }
        var p = Preferences.empty
        p.checksForUpdates = false          // `start()` 不可以在測試裡連網
        p.readsRexStatus = false
        p.readsUsageReport = false
        #expect(Preferences.save(p, to: Preferences.defaultURL(home: root)))
    }

    var sessionsDir: URL { root.appendingPathComponent(".claude/sessions") }
    var pinsFile: URL { PinStore.defaultURL(home: root) }
    var disk: PinBoard { PinStore.load(pinsFile).board }

    func cleanUp() {
        lock(false)
        try? FileManager.default.removeItem(at: root)
    }

    func lock(_ locked: Bool) {
        try? FileManager.default.setAttributes([.posixPermissions: locked ? 0 : 0o700],
                                               ofItemAtPath: sessionsDir.path)
    }

    func file(_ n: Int) -> URL { sessionsDir.appendingPathComponent("\(pids[n]).json") }

    func register(_ n: Int, _ id: String, name: String, status: String = "busy") throws {
        let started = try #require(ProcessLiveness.processStartTime(pids[n]))
        let entry = """
        {"pid":\(pids[n]),"sessionId":"\(id)","cwd":"/tmp/fake",\
        "startedAt":\(Int(started.timeIntervalSince1970 * 1000)),"status":"\(status)",\
        "entrypoint":"cli","name":"\(name)","nameSource":"user"}
        """
        try Data(entry.utf8).write(to: file(n))
    }

    func reply(_ id: String, _ text: String, message: String) throws {
        let url = root.appendingPathComponent(".claude/projects/-tmp-fake/\(id).jsonl")
        let line = """
        {"type":"assistant","message":{"id":"\(message)","stop_reason":"end_turn",\
        "content":[{"type":"text","text":"\(text)"}]}}

        """
        let old = (try? Data(contentsOf: url)) ?? Data()
        try (old + Data(line.utf8)).write(to: url)
    }

    func store() -> DataStore {
        let s = DataStore(home: root)
        s.discoverAccounts = { [other] _ in
            [ClaudeAccount(configDir: nil, accountUUID: "uuid-acct-a", planName: "Max"),
             ClaudeAccount(configDir: URL(fileURLWithPath: other),
                           accountUUID: "uuid-acct-b", planName: "Pro")]
        }
        let first = pids[0]
        s.accountResolver = SessionAccountResolver(configDirOf: { [other] in
            $0 == first ? .default : .directory(other)
        })
        return s
    }
}

@Suite("釘選接上真資料")
@MainActor
struct PinDayWiringTests {

    private func model(_ store: DataStore, _ state: PanelListState) -> SessionListModel {
        SessionListModel(store: store, state: state)
    }

    /// 從列上按圖釘：走出貨的 `RowPinning` 與 `PanelView.act`。
    private func pinFromRow(_ id: String, _ store: DataStore, _ state: PanelListState) throws {
        let item = try #require(model(store, state).items.first { $0.id == id })
        let panel = PanelView(store: store, listState: state, offscreen: true)
        panel.act(.pin(RowPinning(item: item, act: { _ in }).session))
    }

    /// 甲、乙、丙都在跑、都釘了。
    private func pinned(_ h: PinHome) throws -> (DataStore, PanelListState) {
        try h.register(0, "a1", name: "示範甲")
        try h.register(1, "b1", name: "示範乙")
        try h.register(2, "c1", name: "示範丙")
        let store = h.store()
        store.savesReconciledPins = true
        store.refresh()
        let state = PanelListState()
        for id in ["a1", "b1", "c1"] { try pinFromRow(id, store, state) }
        return (store, state)
    }

    @Test("走一天")
    func oneDay() throws {
        let h = try PinHome()
        defer { h.cleanUp() }
        var (store, state) = try pinned(h)
        var m: SessionListModel { model(store, state) }
        var states: [PinnedRow.State] { m.pins.map(\.row.state) }

        // 1. 釘三個：按下去就在畫面上、就在磁碟上，設定目錄對到各自的帳號。
        #expect(m.pins.map(\.id) == ["a1", "b1", "c1"])
        #expect(states == [.running, .running, .running])
        #expect(m.sections.pinned.map(\.id) == ["a1", "b1", "c1"])
        #expect(m.sections.running.isEmpty)
        let claude = h.root.appendingPathComponent(".claude").path
        #expect(h.disk.pins.map(\.configDir) == [claude, h.other, h.other])

        // 2. 甲 /clear：行程不變、編號換了。
        try h.register(0, "a2", name: "示範甲（新的一段）")
        store.refresh()
        #expect(m.pins.map(\.id) == ["a2", "b1", "c1"])
        #expect(m.pins.map(\.row.title) == ["示範甲（新的一段）", "示範乙", "示範丙"])
        #expect(m.sections.pinned.map(\.id) == ["a2", "b1", "c1"])
        #expect(m.sections.running.isEmpty)
        #expect(h.disk.pins.map(\.sessionId) == ["a2", "b1", "c1"])
        #expect(h.disk.pins.map(\.configDir) == [claude, h.other, h.other])

        // 3. 乙要你決定。
        try h.register(1, "b1", name: "示範乙", status: "idle")
        try h.reply("b1", "需要你決定：先重構還是先補測試", message: "m1")
        store.refresh()
        #expect(states == [.running, .waiting(.decision("先重構還是先補測試")), .running])

        // 4. 先放著。
        let aside = try #require(m.pins.dropFirst().first?.setAsideRow)
        PanelView(store: store, listState: state, offscreen: true).act(.setAside(aside))
        #expect(states == [.running, .idle, .running])
        #expect(h.disk.setAside.map(\.sessionId) == ["b1"])
        store.refresh()
        #expect(states == [.running, .idle, .running])

        // 5. 有新回覆：放著的自己回來。
        try h.reply("b1", "需要你決定：要不要併進主線", message: "m2")
        store.refresh()
        #expect(states == [.running, .waiting(.decision("要不要併進主線")), .running])
        #expect(h.disk.setAside.isEmpty)

        // 6. 註冊表整個讀不到一拍：不知道，不是關掉。
        let before = h.disk
        h.lock(true)
        store.refresh()
        #expect(states == [.unknown, .unknown, .unknown])
        #expect(m.pins.map(\.row.title) == ["示範甲（新的一段）", "示範乙", "示範丙"])
        #expect(h.disk == before)
        h.lock(false)
        store.refresh()
        #expect(states == [.running, .waiting(.decision("要不要併進主線")), .running])

        // 6b. 只有乙那一個檔讀到一半（0 bytes）：只有乙是不知道。
        try Data().write(to: h.file(1))
        store.refresh()
        #expect(states == [.running, .unknown, .running])
        try h.register(1, "b1", name: "示範乙", status: "idle")

        // 7. 丙關掉。
        try FileManager.default.removeItem(at: h.file(2))
        store.refresh()
        #expect(states == [.running, .waiting(.decision("要不要併進主線")), .closed])

        // 8. 重開 app。讀註冊表之前是不知道。
        store = h.store()
        store.savesReconciledPins = true
        state = PanelListState()
        #expect(states == [.unknown, .unknown, .unknown])
        store.refresh()
        #expect(m.pins.map(\.id) == ["a2", "b1", "c1"])
        #expect(states == [.running, .waiting(.decision("要不要併進主線")), .closed])
        #expect(m.pins.map(\.row.title) == ["示範甲（新的一段）", "示範乙", "示範丙"])

        // 9. --resume：編號一樣、行程換了。
        try h.register(3, "c1", name: "示範丙")
        store.refresh()
        #expect(states == [.running, .waiting(.decision("要不要併進主線")), .running])
        #expect(h.disk.pins.map(\.process?.pid) == [h.pids[0], h.pids[1], h.pids[3]])

        // 10. 取消：立刻不見、立刻存。
        PanelView(store: store, listState: state, offscreen: true).act(.unpin("b1"))
        #expect(m.pins.map(\.id) == ["a2", "c1"])
        #expect(h.disk.pins.map(\.sessionId) == ["a2", "c1"])
    }

    @Test("面板開著（凍結）時 /clear：新編號直接在釘選區，不會落到執行中")
    func clearWhileOpen() throws {
        let h = try PinHome()
        defer { h.cleanUp() }
        let (store, state) = try pinned(h)
        state.open(with: store.sessionListItems, in: store)
        #expect(model(store, state).sections.pinned.map(\.id) == ["a1", "b1", "c1"])

        try h.register(0, "a2", name: "示範甲")
        store.refresh()
        let m = model(store, state)
        #expect(m.sections.pinned.map(\.id) == ["a2", "b1", "c1"])
        #expect(m.sections.running.isEmpty)
        #expect(m.pins.map(\.row.state) == [.running, .running, .running])
    }

    /// 打開面板那一下就要套上「先放著」：沒套的話那一列先凍在「需要你」，
    /// 第一次繪製才搬過去、排到閒置的最後。
    @Test("打開面板：放著的那一列在閒置裡的位置跟沒凍結時一樣")
    func openingKeepsSetAsideOrder() throws {
        let h = try PinHome()
        defer { h.cleanUp() }
        // 清單照啟動時間排：`pids[2]` 是開機就在的行程，排在 `pids[1]` 前面。
        try h.register(2, "d1", name: "示範丁", status: "idle")
        try h.reply("d1", "需要你決定：示範問題", message: "m1")
        try h.register(1, "i1", name: "示範閒", status: "idle")
        let store = h.store()
        store.refresh()
        let state = PanelListState()
        let decide = try #require(model(store, state).items.first { $0.id == "d1" })
        state.perform(.setAside(decide.summary), in: store)
        #expect(model(store, state).sections.idle.map(\.id) == ["d1", "i1"])

        let panel = NSHostingController(rootView: PanelView(store: store, listState: state))
        _ = StatusItemController.prepareToShow(store: store, listState: state, panel: panel,
                                               visibleHeight: nil)
        #expect(model(store, state).sections.idle.map(\.id) == ["d1", "i1"])
    }

    @Test("診斷指令（沒有 start）走 refresh：畫面照對，不改使用者的檔")
    func diagnosticsDoNotWrite() throws {
        let h = try PinHome()
        defer { h.cleanUp() }
        _ = try pinned(h)
        try h.register(0, "a2", name: "示範甲")
        let store = h.store()
        store.refresh()
        #expect(store.pinBoard.pins.map(\.sessionId) == ["a2", "b1", "c1"])
        #expect(h.disk.pins.map(\.sessionId) == ["a1", "b1", "c1"])
    }

    @Test("start() 之後每一拍的對應會寫檔")
    func startedAppWrites() throws {
        let h = try PinHome()
        defer { h.cleanUp() }
        _ = try pinned(h)
        try h.register(0, "a2", name: "示範甲")
        let store = h.store()
        store.start()
        defer { store.stop() }
        #expect(h.disk.pins.map(\.sessionId) == ["a2", "b1", "c1"])
    }

    @Test("這台沒勾：本機的釘選整區不畫、存的照留，/clear 照樣跟著")
    func hiddenMac() throws {
        let h = try PinHome()
        defer { h.cleanUp() }
        let (store, state) = try pinned(h)
        var p = store.preferences
        p.setMachine(MachineCatalog.thisMacKey, shown: false)
        store.setPreferences(p, persist: false)
        try h.register(0, "a2", name: "示範甲")
        store.refresh()
        #expect(model(store, state).pins.isEmpty)
        #expect(store.pinBoard.pins.map(\.sessionId) == ["a2", "b1", "c1"])
        #expect(store.pinBoard.pins.map(\.title) == ["示範甲", "示範乙", "示範丙"])
    }

    @Test("存檔失敗：畫面照樣是按了的樣子")
    func saveFailureKeepsTheButton() throws {
        let h = try PinHome()
        defer { h.cleanUp() }
        try h.register(0, "a1", name: "示範甲")
        let store = h.store()
        store.savesReconciledPins = true
        // 存檔路徑是一個資料夾：寫不進去。
        try FileManager.default.createDirectory(at: h.pinsFile, withIntermediateDirectories: true)
        store.refresh()
        let state = PanelListState()
        try pinFromRow("a1", store, state)
        #expect(model(store, state).pins.map(\.id) == ["a1"])
        store.refresh()
        #expect(model(store, state).pins.map(\.id) == ["a1"])
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: h.pinsFile.path, isDirectory: &isDirectory)
                && isDirectory.boolValue)          // 前提：真的沒寫成
    }
}
