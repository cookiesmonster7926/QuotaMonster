import Foundation
import Testing
@testable import QuotaMonsterApp
@testable import QuotaMonsterCore

/// 合成家目錄。pid 借用本來就在跑的行程（只讀啟動時間）。
@MainActor
private final class ReviewHome {
    let root: URL
    let pids: [Int32]

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-pinreview-\(UUID().uuidString)")
        pids = Array((2..<100_000).lazy.map { Int32($0) }
            .filter { ProcessLiveness.processStartTime($0) != nil }.prefix(3))
        for dir in [".claude/sessions", ".claude/projects/-tmp-fake"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(dir),
                                                    withIntermediateDirectories: true)
        }
        var p = Preferences.empty
        p.checksForUpdates = false
        p.readsRexStatus = false
        p.readsUsageReport = false
        #expect(Preferences.save(p, to: Preferences.defaultURL(home: root)))
    }

    var pinsFile: URL { PinStore.defaultURL(home: root) }

    /// 直接解檔案，不經過 `PinStore`。
    var disk: PinBoard? {
        (try? Data(contentsOf: pinsFile)).flatMap { try? JSONDecoder().decode(PinBoard.self, from: $0) }
    }
    var diskIds: [String] { disk?.pins.map(\.sessionId) ?? [] }
    var diskTitles: [String] { disk?.pins.map(\.title) ?? [] }

    func cleanUp() {
        lockFolder(false)
        lockPins(false)
        try? FileManager.default.removeItem(at: root)
    }

    func lockPins(_ locked: Bool) {
        try? FileManager.default.setAttributes([.posixPermissions: locked ? 0 : 0o600],
                                               ofItemAtPath: pinsFile.path)
    }

    /// 資料夾唯讀：檔案讀得到、寫不進去。
    func lockFolder(_ locked: Bool) {
        try? FileManager.default.setAttributes(
            [.posixPermissions: locked ? 0o500 : 0o700],
            ofItemAtPath: pinsFile.deletingLastPathComponent().path)
    }

    func writePins(_ text: String) throws {
        try FileManager.default.createDirectory(at: pinsFile.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data(text.utf8).write(to: pinsFile)
    }

    func register(_ n: Int, _ id: String, name: String?, source: String?) throws {
        let started = try #require(ProcessLiveness.processStartTime(pids[n]))
        var entry: [String: Any] = [
            "pid": Int(pids[n]), "sessionId": id, "cwd": "/tmp/fake",
            "startedAt": Int(started.timeIntervalSince1970 * 1000), "status": "idle",
            "entrypoint": "cli",
        ]
        entry["name"] = name
        entry["nameSource"] = source
        try JSONSerialization.data(withJSONObject: entry)
            .write(to: root.appendingPathComponent(".claude/sessions/\(pids[n]).json"))
    }

    private func append(_ id: String, _ object: [String: Any]) throws {
        let url = root.appendingPathComponent(".claude/projects/-tmp-fake/\(id).jsonl")
        var data = (try? Data(contentsOf: url)) ?? Data()
        data += try JSONSerialization.data(withJSONObject: object)
        data += Data("\n".utf8)
        try data.write(to: url)
    }

    func title(_ id: String, _ text: String) throws {
        try append(id, ["type": "ai-title", "aiTitle": text])
    }

    /// 把前面的標題擠出檔尾。
    func pad(_ id: String) throws {
        try append(id, ["type": "system", "content": String(repeating: "z", count: 80_000)])
    }

    func human(_ id: String) throws {
        try append(id, ["type": "user", "message": ["role": "user", "content": "好"]])
    }

    func block(_ id: String, message: String?, _ block: [String: Any]) throws {
        var m: [String: Any] = ["role": "assistant", "stop_reason": "end_turn", "content": [block]]
        m["id"] = message
        try append(id, ["type": "assistant", "message": m])
    }

    func reply(_ id: String, _ text: String, message: String?) throws {
        try block(id, message: message, ["type": "text", "text": text])
    }

    func store() -> DataStore {
        let s = DataStore(home: root)
        s.discoverAccounts = { _ in [] }
        s.accountResolver = SessionAccountResolver(configDirOf: { _ in .default })
        s.savesReconciledPins = true
        return s
    }

    /// 重開 app。
    func reopen() -> DataStore {
        let s = store()
        s.refresh()
        return s
    }
}

@MainActor
private func pin(_ store: DataStore, _ id: String) throws -> PinRefusal? {
    let item = try #require(store.sessionListItems.first { $0.id == id })
    return store.perform(.pin(RowPinning(item: item, act: { _ in }).session))
}

/// 過了標題快取的 60 秒。
@MainActor
private func expireTitles(_ store: DataStore) {
    store.clock = { Date().addingTimeInterval(SessionTitle.refreshInterval + 1) }
}

@Suite("整體審查：標題")
@MainActor
struct PinTitleReviewTests {

    @Test("重開 app 時標題讀不到：沿用存下來的")
    func reopenWithoutTitle() throws {
        let h = try ReviewHome()
        defer { h.cleanUp() }
        try h.register(0, "a1", name: "fake-1b", source: "derived")
        try h.title("a1", "示範標題")
        let store = h.reopen()
        #expect(try pin(store, "a1") == nil)
        #expect(h.diskTitles == ["示範標題"])

        try h.pad("a1")
        let again = h.reopen()
        #expect(again.pinBoard.pins.map(\.title) == ["示範標題"])
        #expect(h.diskTitles == ["示範標題"])
    }

    @Test("/clear 後還沒打字沿用舊標題，新標題出現才換", arguments: [
        ("fake-1b", "derived"), (nil, nil),
    ] as [(String?, String?)])
    func afterClear(name: String?, source: String?) throws {
        let h = try ReviewHome()
        defer { h.cleanUp() }
        try h.register(0, "a1", name: "fake-1b", source: "derived")
        try h.title("a1", "示範標題")
        let store = h.reopen()
        #expect(try pin(store, "a1") == nil)

        // 要像真的編號（十六進位），不然找不到它的紀錄檔。
        try h.register(0, "a2222222-2222", name: name, source: source)
        store.refresh()
        #expect(h.diskIds == ["a2222222-2222"])
        #expect(h.diskTitles == ["示範標題"])

        guard source == "derived" else { return }
        try h.title("a2222222-2222", "下一個標題")
        expireTitles(store)
        store.refresh()
        #expect(h.diskTitles == ["下一個標題"])
    }

    @Test("釘的當下只有佔位名就照存，有真標題之後換掉")
    func placeholderThenTitle() throws {
        let h = try ReviewHome()
        defer { h.cleanUp() }
        try h.register(0, "a1", name: "fake-1b", source: "derived")
        let store = h.reopen()
        #expect(try pin(store, "a1") == nil)
        #expect(h.diskTitles == ["fake-1b"])
        try h.title("a1", "示範標題")
        expireTitles(store)
        store.refresh()
        #expect(h.diskTitles == ["示範標題"])
    }

    @Test("使用者自己取的名字照樣更新")
    func userNamed() throws {
        let h = try ReviewHome()
        defer { h.cleanUp() }
        try h.register(0, "a1", name: "示範甲", source: "user")
        let store = h.reopen()
        #expect(try pin(store, "a1") == nil)
        try h.register(0, "a1", name: "示範甲改", source: "user")
        store.refresh()
        #expect(h.diskTitles == ["示範甲改"])
    }
}

@Suite("整體審查：先放著認訊息")
@MainActor
struct PinSetAsideReviewTests {

    private let text = "需要你決定：要不要合併"

    private func setAside(_ h: ReviewHome, message: String?) throws -> DataStore {
        try h.register(0, "a1", name: "示範甲", source: "user")
        try h.reply("a1", text, message: message)
        let store = h.reopen()
        _ = store.perform(.setAside(try #require(store.sessionListItems.first).summary))
        #expect(waiting(store) == 0)
        return store
    }

    private func waiting(_ store: DataStore) -> Int {
        PanelSections(store.countedRows).waitingCount
    }

    @Test("app 關著時回了話、新的一則是同一句：回到等你")
    func sameTextNewMessage() throws {
        let h = try ReviewHome()
        defer { h.cleanUp() }
        _ = try setAside(h, message: "m1")
        try h.human("a1")
        try h.reply("a1", text, message: "m2")
        let again = h.reopen()
        #expect(waiting(again) == 1)
        #expect(again.pinBoard.setAside.isEmpty)
    }

    @Test("同一則、重開 app：仍放著；分成幾行寫進來也不算新的一則")
    func sameMessage() throws {
        let h = try ReviewHome()
        defer { h.cleanUp() }
        let store = try setAside(h, message: "m1")
        #expect(waiting(h.reopen()) == 0)
        try h.block("a1", message: "m1", ["type": "text", "text": "後面的細節"])
        store.refresh()
        #expect(waiting(store) == 0)
        #expect(waiting(h.reopen()) == 0)
    }

    @Test("沒有訊息 id：退回種類加內文")
    func noMessageId() throws {
        let h = try ReviewHome()
        defer { h.cleanUp() }
        _ = try setAside(h, message: nil)
        try h.human("a1")
        try h.reply("a1", text, message: nil)
        #expect(waiting(h.reopen()) == 0)
        try h.human("a1")
        try h.reply("a1", "需要你決定：另一件事", message: nil)
        #expect(waiting(h.reopen()) == 1)
    }

    @Test("舊格式（沒有訊息 id）的先放著照樣認得")
    func oldRecord() throws {
        let h = try ReviewHome()
        defer { h.cleanUp() }
        // 「要不要合併」的 SHA-256。
        let digest = "7ea4a2f1f38445c916d3df43768b7537246778f3efccd32d20bf47a4eddf72fa"
        try h.writePins("""
        {"pins":[],"setAside":[{"sessionId":"a1","reply":"decide:\(digest)","rested":true}]}
        """)
        try h.register(0, "a1", name: "示範甲", source: "user")
        try h.reply("a1", text, message: "m1")
        let store = h.reopen()
        #expect(waiting(store) == 0)
        #expect(store.pinBoard.setAside.count == 1)
    }
}

@Suite("整體審查：pins.json")
@MainActor
struct PinFileReviewTests {

    private func files(_ h: ReviewHome) throws -> [String] {
        try FileManager.default
            .contentsOfDirectory(atPath: h.pinsFile.deletingLastPathComponent().path)
            .filter { $0.hasPrefix("pins.json") }
    }

    /// 釘好這幾個、存進檔案。
    private func stored(_ h: ReviewHome, _ ids: [String]) throws {
        var board = PinBoard()
        for (i, id) in ids.enumerated() {
            #expect(board.pin(PinnedSession(
                sessionId: id, process: ProcessIdentity(pid: Int32(900_000 + i),
                                                        startedAt: Date(timeIntervalSince1970: 1)),
                configDir: nil, title: "示範", project: "demo")) == nil)
        }
        #expect(PinStore.save(board, to: h.pinsFile))
    }

    @Test("只建 DataStore 不動壞掉的檔")
    func initNeverRenames() throws {
        let h = try ReviewHome()
        defer { h.cleanUp() }
        try h.writePins("壞掉")
        _ = DataStore(home: h.root)
        #expect(try files(h) == ["pins.json"])
    }

    @Test("--dump 分得出讀不到與讀不懂，兩種都不動檔案")
    func dumpNote() throws {
        let h = try ReviewHome()
        defer { h.cleanUp() }
        var note: String { Dump.sectionsLine([], headlines: [:], home: h.root) }
        #expect(!note.contains("pins.json"))
        try h.writePins("壞掉")
        #expect(note.hasSuffix("（pins.json 讀不懂，沒套用先放著）"))
        h.lockPins(true)
        #expect(note.hasSuffix("（pins.json 讀不到，沒套用先放著）"))
        #expect(try files(h) == ["pins.json"])
    }

    @Test("第二次壞掉不蓋掉前一份 .bad")
    func secondDamage() throws {
        let h = try ReviewHome()
        defer { h.cleanUp() }
        try h.register(0, "a1", name: "示範甲", source: "user")
        for content in ["壞掉一", "壞掉二"] {
            try h.writePins(content)
            let store = h.reopen()
            #expect(try pin(store, "a1") == nil)
            #expect(h.diskIds == ["a1"])
        }
        let dir = h.pinsFile.deletingLastPathComponent()
        let kept = try files(h).filter { $0 != "pins.json" }.map {
            try String(contentsOf: dir.appendingPathComponent($0), encoding: .utf8)
        }
        #expect(kept.sorted() == ["壞掉一", "壞掉二"].sorted())
    }

    @Test("啟動時讀不到：每拍重試，讀到之前不寫")
    func retries() throws {
        let h = try ReviewHome()
        defer { h.cleanUp() }
        try stored(h, ["x", "y"])
        let before = try Data(contentsOf: h.pinsFile)
        h.lockPins(true)
        let store = h.reopen()
        #expect(store.pinBoard.pins.isEmpty)
        h.lockPins(false)
        store.refresh()
        #expect(store.pinBoard.pins.map(\.sessionId) == ["x", "y"])
        #expect(try Data(contentsOf: h.pinsFile) == before)
    }

    @Test("讀不到期間按的釘選套在讀到的那份上", arguments: [true, false])
    func pressedWhileUnreadable(tickBeforePress: Bool) throws {
        let h = try ReviewHome()
        defer { h.cleanUp() }
        try stored(h, ["x", "y"])
        try h.register(0, "a1", name: "示範甲", source: "user")
        try h.register(1, "b1", name: "示範乙", source: "user")
        h.lockPins(true)
        let store = h.reopen()
        #expect(try pin(store, "a1") == nil)
        #expect(store.pinBoard.pins.map(\.sessionId) == ["a1"])
        h.lockPins(false)
        if tickBeforePress { store.refresh() }
        #expect(try pin(store, "b1") == nil)
        #expect(store.pinBoard.pins.map(\.sessionId) == ["x", "y", "a1", "b1"])
        #expect(h.diskIds == ["x", "y", "a1", "b1"])
    }

    @Test("讀到的那份已經滿 5 個：原有的不動，新的不加")
    func fullAfterRead() throws {
        let h = try ReviewHome()
        defer { h.cleanUp() }
        let five = ["v", "w", "x", "y", "z"]
        try stored(h, five)
        try h.register(0, "a1", name: "示範甲", source: "user")
        h.lockPins(true)
        let store = h.reopen()
        #expect(try pin(store, "a1") == nil)
        h.lockPins(false)
        store.refresh()
        #expect(store.pinBoard.pins.map(\.sessionId) == five)
        #expect(h.diskIds == five)
    }

    @Test("讀不到期間釘了、/clear、又取消：讀到之後不會冒回來")
    func unpinAfterClearWhileUnreadable() throws {
        let h = try ReviewHome()
        defer { h.cleanUp() }
        try stored(h, ["x"])
        try h.register(0, "a1", name: "示範甲", source: "user")
        h.lockPins(true)
        let store = h.reopen()
        #expect(try pin(store, "a1") == nil)
        try h.register(0, "a2", name: "示範甲", source: "user")
        store.refresh()
        #expect(store.pinBoard.pins.map(\.sessionId) == ["a2"])
        _ = store.perform(.unpin("a2"))
        h.lockPins(false)
        store.refresh()
        #expect(store.pinBoard.pins.map(\.sessionId) == ["x"])
    }
}

@Suite("整體審查：ctx 0%")
@MainActor
struct ContextZeroReviewTests {

    @Test("--dump 把 0%、0 token 說成沒有讀數")
    func dumpLine() {
        func line(_ percent: Int, _ tokens: Int?) -> String {
            Dump.describeContext(StatusLinePayload(
                sessionId: "s1", capturedAt: Date(timeIntervalSince1970: 0),
                numbersAnchoredAt: nil, fiveHourDropped: false,
                contextUsedPercent: percent, contextWindowSize: 200_000,
                totalInputTokens: tokens))
        }
        #expect(line(0, 0) == "context —（尚無讀數）")
        #expect(line(0, nil) == "context —（尚無讀數）")
        #expect(line(0, 3_000).hasPrefix("context 0% of "))
    }
}

@Suite("存不進去的釘選要補存")
@MainActor
struct PinSaveRetryTests {

    private func inode(_ h: ReviewHome) throws -> Int {
        try #require(try FileManager.default
            .attributesOfItem(atPath: h.pinsFile.path)[.systemFileNumber] as? Int)
    }

    /// 甲已經釘好存好。
    private func pinned(_ h: ReviewHome) throws -> DataStore {
        try h.register(0, "a1", name: "示範甲", source: "user")
        try h.register(1, "b1", name: "示範乙", source: "user")
        let store = h.reopen()
        #expect(try pin(store, "a1") == nil)
        #expect(h.diskIds == ["a1"])
        return store
    }

    /// 恢復後跑一拍：檔案與重開都跟畫面一樣，之後不再重寫。
    private func expectCaughtUp(_ h: ReviewHome, _ store: DataStore, _ ids: [String]) throws {
        store.refresh()
        #expect(store.pinBoard.pins.map(\.sessionId) == ids)
        #expect(h.diskIds == ids)
        #expect(h.disk == store.pinBoard)
        #expect(h.reopen().pinBoard == store.pinBoard)
        let written = try inode(h)
        store.refresh()
        #expect(try inode(h) == written)
    }

    @Test("途中寫不進去時釘的：恢復後補存")
    func pinWhileUnwritable() throws {
        let h = try ReviewHome()
        defer { h.cleanUp() }
        let store = try pinned(h)
        h.lockPins(true)
        #expect(try pin(store, "b1") == nil)
        store.refresh()
        h.lockPins(false)
        #expect(h.diskIds == ["a1"])
        try expectCaughtUp(h, store, ["a1", "b1"])
    }

    @Test("途中寫不進去時取消最後一個：恢復後不冒回來")
    func unpinLastWhileUnwritable() throws {
        let h = try ReviewHome()
        defer { h.cleanUp() }
        let store = try pinned(h)
        h.lockPins(true)
        _ = store.perform(.unpin("a1"))
        store.refresh()
        h.lockPins(false)
        try expectCaughtUp(h, store, [])
    }

    @Test("每拍對應的那次沒存進去：恢復後補存")
    func reconcileSaveFails() throws {
        let h = try ReviewHome()
        defer { h.cleanUp() }
        let store = try pinned(h)
        h.lockFolder(true)
        try h.register(0, "a2", name: "示範甲", source: "user")
        store.refresh()
        h.lockFolder(false)
        #expect(h.diskIds == ["a1"])
        try expectCaughtUp(h, store, ["a2"])
    }

    @Test("啟動時讀不到、讀到了卻寫不進去：恢復後補存")
    func replaySaveFails() throws {
        let h = try ReviewHome()
        defer { h.cleanUp() }
        _ = try pinned(h)
        h.lockPins(true)
        let store = h.reopen()
        #expect(try pin(store, "b1") == nil)
        h.lockFolder(true)
        h.lockPins(false)
        store.refresh()
        h.lockFolder(false)
        #expect(h.diskIds == ["a1"])
        try expectCaughtUp(h, store, ["a1", "b1"])
    }

    @Test("沒有未存的東西時，一拍不寫檔")
    func idleTickWritesNothing() throws {
        let h = try ReviewHome()
        defer { h.cleanUp() }
        let store = try pinned(h)
        let written = try inode(h)
        store.refresh()
        store.refresh()
        #expect(try inode(h) == written)
    }
}

@Suite("剛恢復時的取消要算數")
@MainActor
struct PinCancelAfterClearTests {

    /// 檔案裡先有一個不相干的丙。
    private func storedOther(_ h: ReviewHome) throws {
        try h.register(2, "x1", name: "示範丙", source: "user")
        #expect(try pin(h.reopen(), "x1") == nil)
    }

    @Test("讀不到期間釘了、/clear、恢復後下一拍之前取消")
    func cancelRightAfterRecovery() throws {
        let h = try ReviewHome()
        defer { h.cleanUp() }
        try storedOther(h)
        try h.register(0, "a1", name: "示範甲", source: "user")
        h.lockPins(true)
        let store = h.reopen()
        #expect(try pin(store, "a1") == nil)
        try h.register(0, "a2", name: "示範甲", source: "user")
        store.refresh()
        h.lockPins(false)
        _ = store.perform(.unpin("a2"))
        #expect(store.pinBoard.pins.map(\.sessionId) == ["x1"])
        #expect(h.diskIds == ["x1"])
        store.refresh()
        #expect(store.pinBoard.pins.map(\.sessionId) == ["x1"])
        #expect(h.reopen().pinBoard.pins.map(\.sessionId) == ["x1"])
    }

    @Test("檔案裡已有舊編號、讀不到時釘了又取消：讀到之後也取消")
    func cancelOldIdInFile() throws {
        let h = try ReviewHome()
        defer { h.cleanUp() }
        try storedOther(h)
        try h.register(0, "a1", name: "示範甲", source: "user")
        #expect(try pin(h.reopen(), "a1") == nil)
        h.lockPins(true)
        try h.register(0, "a2", name: "示範甲", source: "user")
        let store = h.reopen()
        #expect(try pin(store, "a2") == nil)
        _ = store.perform(.unpin("a2"))
        h.lockPins(false)
        store.refresh()
        #expect(store.pinBoard.pins.map(\.sessionId) == ["x1"])
        #expect(h.diskIds == ["x1"])
    }

    @Test("同一行程的舊釘選在別處開著：那是別的釘選，不取消")
    func otherPinStays() throws {
        let h = try ReviewHome()
        defer { h.cleanUp() }
        try h.register(0, "c1", name: "示範丙", source: "user")
        #expect(try pin(h.reopen(), "c1") == nil)
        h.lockPins(true)
        try h.register(0, "a1", name: "示範甲", source: "user")
        try h.register(1, "c1", name: "示範丙", source: "user")
        let store = h.reopen()
        #expect(try pin(store, "a1") == nil)
        h.lockPins(false)
        _ = store.perform(.unpin("a1"))
        store.refresh()
        #expect(store.pinBoard.pins.map(\.sessionId) == ["c1"])
        #expect(h.diskIds == ["c1"])
    }
}
