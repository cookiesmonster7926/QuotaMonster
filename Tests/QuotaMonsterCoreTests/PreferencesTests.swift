import Testing
import Foundation
@testable import QuotaMonsterCore

@Suite("Preferences — 使用者直接調過的那幾格")
struct PreferencesTests {

    func tempURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-prefs-\(UUID().uuidString)")
            .appendingPathComponent("preferences.json")
    }

    @Test("⚠️ 沒調過的欄位在磁碟上不存在 —— 檔案是 `{}`")
    func untouchedPreferencesWriteAnEmptyObject() throws {
        // 這是整個設計最重要的一條：預設值**不可以**被寫進檔案。
        // 寫進去的話，新的量測把預設從 90 改成 120 時，一個從來沒動過設定的
        // 使用者會被永遠釘在舊值上 —— 而他不知道自己「設定過」。
        let u = tempURL()
        #expect(Preferences.save(.empty, to: u))
        #expect(try String(contentsOf: u, encoding: .utf8) == "{}")
    }

    @Test("只調了一格，就只有那一格上磁碟")
    func onlyTouchedFieldsArePersisted() throws {
        let u = tempURL()
        #expect(Preferences.save(Preferences(morningHour: 9), to: u))
        let text = try String(contentsOf: u, encoding: .utf8)
        #expect(text.contains("morningHour"))
        #expect(!text.contains("contextYellow"))
        #expect(!text.contains("alertSound"))
    }

    @Test("讀回來要一模一樣")
    func roundTrips() throws {
        let u = tempURL()
        let p = Preferences(alertSound: .named("Hero"), morningHour: 7,
                            contextYellow: 60, contextRed: 85)
        #expect(Preferences.save(p, to: u))
        #expect(Preferences.load(u) == p)
    }

    @Test("「不出聲」是一個真正的選擇，不是一個空字串")
    func silentIsItsOwnCase() throws {
        // 用 "" 當哨兵的話，「沒設定」「不出聲」「設了一個叫空字串的音效」
        // 三件事會塌縮成一格 —— 而這個 repo 為那種塌縮付過代價。
        let u = tempURL()
        #expect(Preferences.save(Preferences(alertSound: .silent), to: u))
        #expect(Preferences.load(u)?.alertSound == .silent)
    }

    @Test("壞檔、空檔、不存在一律回 nil，不丟錯")
    func badFilesAreNil() throws {
        #expect(Preferences.load(tempURL()) == nil)
        let u = tempURL()
        try FileManager.default.createDirectory(
            at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{ 這不是 JSON".utf8).write(to: u)
        #expect(Preferences.load(u) == nil)
    }

    @Test("未知的鍵無害 —— 舊檔與新版都要讀得回來")
    func unknownKeysAreHarmless() throws {
        let u = tempURL()
        try FileManager.default.createDirectory(
            at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"morningHour":9,"somethingFromTheFuture":42}"#.utf8).write(to: u)
        #expect(Preferences.load(u)?.morningHour == 9)
    }

    // ── 夾限：擋的是手改 JSON，不是 UI ──────────────────────────

    @Test("手改成荒謬的小時會被夾回來")
    func morningHourIsClamped() {
        #expect(Preferences(morningHour: 99).sanitised().morningHour == 23)
        #expect(Preferences(morningHour: -5).sanitised().morningHour == 0)
        #expect(Preferences(morningHour: 9).sanitised().morningHour == 9)
    }

    @Test("⚠️ 黃 ≥ 紅是夾不回來的錯 —— 整組丟掉，不要猜他想要什麼")
    func contradictoryThresholdsAreDroppedNotGuessed() {
        // 夾成「黃 = 紅 − 1」是在替使用者發明一個他沒有選過的設定，
        // 而一組互相矛盾的門檻比沒有設定更糟：顏色會在一個他預期不到的
        // 百分比上變，而他以為那是他設的。
        let bad = Preferences(contextYellow: 90, contextRed: 70).sanitised()
        #expect(bad.contextYellow == nil)
        #expect(bad.contextRed == nil)
        // 合理的那一組原樣留著。
        let good = Preferences(contextYellow: 60, contextRed: 85).sanitised()
        #expect(good.contextYellow == 60)
        #expect(good.contextRed == 85)
    }

    @Test("只設了一邊的門檻仍然收 —— 另一邊用預設")
    func oneSidedThresholdIsKept() {
        #expect(Preferences(contextYellow: 55).sanitised().contextYellow == 55)
        #expect(Preferences(contextRed: 95).sanitised().contextRed == 95)
    }

    // ── 額度門檻 ───────────────────────────────────────────────

    @Test("⚠️ 額度門檻要嘛兩個都有、要嘛整組丟掉")
    func quotaThresholdsAreAllOrNothing() {
        // 只設一邊會讓另一邊用預設，而那兩個數的意義是**相對的** ——
        // 「critical 5% + 預設 tight 50%」不是使用者要的任何一種設定。
        #expect(Preferences(quotaCritical: 0.05).sanitised().quotaCritical == nil)
        #expect(Preferences(quotaTight: 0.35).sanitised().quotaTight == nil)
        let both = Preferences(quotaCritical: 0.05, quotaTight: 0.35).sanitised()
        #expect(both.quotaCritical == 0.05)
        #expect(both.quotaTight == 0.35)
    }

    @Test("critical ≥ tight 在型別上就不存在 —— 不是回一個表示不出來的狀態")
    func quotaThresholdsCannotCross() {
        // 交叉的話 tight 那一格**永遠不可達**，畫面上只看得到「藍直接跳紅」，
        // 而沒有人會把那個現象歸因到設定。
        let crossed = QuotaThresholds(critical: 0.60, tight: 0.30)
        #expect(crossed.critical < crossed.tight)
    }

    @Test("讀檔的時候就夾 —— 手改的 JSON 進不到 UI")
    func loadSanitises() throws {
        let u = tempURL()
        try FileManager.default.createDirectory(
            at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"morningHour":99,"contextYellow":90,"contextRed":70}"#.utf8).write(to: u)
        let p = try #require(Preferences.load(u))
        #expect(p.morningHour == 23)
        #expect(p.contextYellow == nil)
    }
}

/// 圖表樣式 —— 使用者 2026-09-22 選的「兩種都做、可切換」。
@Suite("偏好 — 圖表樣式")
struct ChartStylePreferenceTests {
    @Test("預設是長條圖 —— 使用者原本要的就是「每天多少」")
    func defaultIsDaily() {
        #expect(ChartStyle.standard == .daily)
        #expect(Preferences().chartStyle == nil, "沒調過就不該出現在磁碟上（規矩 2）")
    }

    @Test("兩種都在，而且各自有名字")
    func bothStylesExist() {
        #expect(ChartStyle.allCases.count == 2)
        #expect(ChartStyle.allCases.allSatisfy { !$0.label.isEmpty })
    }

    @Test("存得進去也讀得回來")
    func roundTrips() throws {
        var p = Preferences()
        p.chartStyle = .cumulative
        let data = try JSONEncoder().encode(p.sanitised())
        #expect(try JSONDecoder().decode(Preferences.self, from: data).chartStyle == .cumulative)
    }

    @Test("⚠️ 沒調過的欄位不可以出現在 JSON 裡（規矩 2 的第二個條件）")
    func untouchedFieldIsAbsentFromDisk() throws {
        let json = String(decoding: try JSONEncoder().encode(Preferences().sanitised()), as: UTF8.self)
        #expect(json.contains("chartStyle") == false,
                "磁碟上出現預設值，新的量測改了預設他就不會跟著走")
    }
}

/// 下拉面板的版面（使用者 2026-09-22 選了「A 放大鏡」那一版）。
///
/// 形狀與 `ChartStyle` 逐字相同，理由也一樣：**它不是門檻，是視圖**。
/// 選錯的後果是你看到另一個版面 —— 響亮得不能再響亮，所以它過得了
/// `Preferences` 檔頭那道「調壞的方向是不是無聲的」的關。
@Suite("PanelStyle")
struct PanelStyleTests {

    @Test("沒調過時是完整版 —— 簡易頁是加出來的選項，不是取代")
    func defaultsToFull() {
        #expect(PanelStyle.standard == .full)
        #expect((Preferences.empty.panelStyle ?? .standard) == .full)
    }

    @Test("存得下、讀得回來")
    func roundTrips() throws {
        var p = Preferences.empty
        p.panelStyle = .simple
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-panelstyle-\(UUID().uuidString).json")
        #expect(Preferences.save(p, to: url))
        #expect(Preferences.load(url)?.panelStyle == .simple)
    }

    @Test("⚠️ 沒調過的人磁碟上仍然沒有這個 key")
    func anUntouchedPreferenceIsAbsentOnDisk() throws {
        // 規矩：**磁碟上永遠不出現預設值** —— 這樣之後改了預設，沒調過的人會跟著走。
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-panelstyle-\(UUID().uuidString).json")
        #expect(Preferences.save(Preferences.empty, to: url))
        let raw = try String(contentsOf: url, encoding: .utf8)
        #expect(!raw.contains("panelStyle"))
    }

    @Test("解不出來的值當成沒調過，不是當成簡易版")
    func anUnknownValueFallsBackToTheDefault() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-panelstyle-\(UUID().uuidString).json")
        try Data(#"{"panelStyle":"holographic"}"#.utf8).write(to: url)
        #expect((Preferences.load(url)?.panelStyle ?? .standard) == .full)
    }

    @Test("切換鍵寫的是**另一邊**的名字")
    func theToggleShowsTheOtherSide() {
        // 簡易頁上那顆鍵寫「完整」，完整頁上那顆寫「簡易」——
        // 按鈕標的是「按下去會到哪裡」，不是「你現在在哪裡」。
        #expect(PanelStyle.simple.otherLabel == "完整")
        #expect(PanelStyle.full.otherLabel == "簡易")
        #expect(PanelStyle.full.other == .simple)
        #expect(PanelStyle.simple.other == .full)
    }
}

/// 遠端機器那一區的開關。它決定 app 會不會啟動 herdr（再由 herdr 連到使用者的另一台機器），
/// 所以**預設關** —— 這是對使用者的承諾，不是口味。
@Suite("遠端機器的開關")
struct RemoteSessionsPreferenceTests {

    @Test("沒調過＝關：一個沒動過設定的人，app 一次 herdr 都不會執行")
    func offByDefault() {
        #expect(Preferences.empty.remoteSessionsOn == false)
    }

    @Test("打開存得下、讀得回來；關掉也是")
    func roundTrips() {
        for on in [true, false] {
            var p = Preferences.empty
            p.showsRemoteSessions = on
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("qm-remote-\(UUID().uuidString).json")
            #expect(Preferences.save(p, to: url))
            #expect(Preferences.load(url)?.remoteSessionsOn == on)
        }
    }

    @Test("⚠️ 沒調過的人磁碟上沒有這個 key（之後改預設，沒調過的人會跟著走）")
    func absentOnDisk() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-remote-\(UUID().uuidString).json")
        #expect(Preferences.save(Preferences.empty, to: url))
        #expect(!(try String(contentsOf: url, encoding: .utf8)).contains("showsRemoteSessions"))
    }
}

/// 「讀取 Rex 的 session 狀態」。它決定 app 會不會定時執行 `rex`；**預設開**，可以關。
@Suite("Rex 狀態的開關")
struct RexStatusPreferenceTests {

    private func temp() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-rexpref-\(UUID().uuidString).json")
    }

    @Test("沒調過＝開")
    func onByDefault() {
        #expect(Preferences.empty.rexStatusOn == true)
    }

    @Test("關掉存得下、讀得回來；再打開也是")
    func roundTrips() {
        for on in [false, true] {
            var p = Preferences.empty
            p.readsRexStatus = on
            let url = temp()
            #expect(Preferences.save(p, to: url))
            #expect(Preferences.load(url)?.rexStatusOn == on)
        }
    }

    @Test("⚠️ 沒調過的人磁碟上沒有這個 key —— 改了別格也不會帶出它")
    func absentOnDisk() throws {
        for p in [Preferences.empty, Preferences(morningHour: 9)] {
            let url = temp()
            #expect(Preferences.save(p, to: url))
            #expect(!(try String(contentsOf: url, encoding: .utf8)).contains("readsRexStatus"))
        }
    }
}

/// 一格解不開不可以把整份帶走；整份解不開的，蓋掉之前先留一份。
@Suite("偏好 — 壞掉的檔")
struct DamagedPreferencesTests {

    private func temp() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("qm-damaged-\(UUID().uuidString)")
            .appendingPathComponent("preferences.json")
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func backup(of url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent("preferences.json.bad")
    }

    /// 每一格都有值、而且每一格都合法的一份舊檔。
    static let full = """
    {"accountNicknames":{".claude-acct-b":"Desk"},"alertSound":{"named":{"_0":"Demo-Chime"}},\
    "chartStyle":"cumulative","checksForUpdates":false,"contextRed":85,"contextYellow":60,\
    "machineNames":{"rex:h1":"WIN-DESKTOP"},"morningHour":9,"panelStyle":"simple","quotaCritical":0.1,"quotaTight":0.4,\
    "readsRexStatus":false,"readsUsageReport":false,"shownMachines":{"rex:h1":true},\
    "showsRemoteSessions":true,"projectGrouping":"folder","tokenUnit":"kmb","showsPanelUsage":false}
    """

    /// 欄位清單從型別反推：加了一格而 `full` 沒跟上，前提那一行會紅。
    static let fields = Mirror(reflecting: Preferences()).children.compactMap(\.label)

    private func object() throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(Self.full.utf8)) as? [String: Any])
    }

    private func load(_ object: [String: Any]) throws -> Preferences? {
        let url = temp()
        let data = try JSONSerialization.data(withJSONObject: object)
        try write(String(decoding: data, as: UTF8.self), to: url)
        return Preferences.load(url)
    }

    private func kept(_ p: Preferences) -> Set<String> {
        Set(Mirror(reflecting: p).children.compactMap { child in
            Mirror(reflecting: child.value).children.isEmpty ? nil : child.label
        })
    }

    @Test("舊檔（全部欄位合法）逐欄讀回原樣")
    func oldFilesReadTheSame() throws {
        var expected = Preferences(alertSound: .named("Demo-Chime"), morningHour: 9,
                                   contextYellow: 60, contextRed: 85,
                                   quotaCritical: 0.1, quotaTight: 0.4)
        expected.chartStyle = .cumulative
        expected.panelStyle = .simple
        expected.readsUsageReport = false
        expected.accountNicknames = [".claude-acct-b": "Desk"]
        expected.checksForUpdates = false
        expected.showsRemoteSessions = true
        expected.readsRexStatus = false
        expected.shownMachines = ["rex:h1": true]
        expected.machineNames = ["rex:h1": "WIN-DESKTOP"]
        expected.projectGrouping = .folder
        expected.tokenUnit = .kmb
        expected.showsPanelUsage = false
        // 前提：上面每一格都填了。
        #expect(kept(expected) == Set(Self.fields))
        #expect(try load(object()) == expected)
    }

    @Test("用量的兩格：沒寫、或寫了認不得的值，都是預設值，檔案裡其他的照留")
    func usageFieldsFallBackToTheDefaults() throws {
        var none = try object()
        none["tokenUnit"] = nil
        none["projectGrouping"] = nil
        var odd = try object()
        odd["tokenUnit"] = "bytes"
        odd["projectGrouping"] = "by-moon"
        for object in [none, odd] {
            let loaded = try #require(try load(object))
            #expect(loaded.tokenUnit == nil && loaded.projectGrouping == nil)
            #expect(loaded.tokenUnitChoice == .wanYi)
            #expect(loaded.projectGroupingChoice == .repository)
            #expect(loaded.readsUsageReport == false && loaded.morningHour == 9)
        }
        let set = try #require(try load(object()))
        #expect(set.tokenUnitChoice == .kmb)
        #expect(set.projectGroupingChoice == .folder)
        #expect(Preferences().tokenUnit == nil && Preferences().projectGrouping == nil)
    }

    @Test("一格型別不對：只丟那一格，其他全部保住", arguments: fields)
    func oneBadFieldKeepsTheRest(field: String) throws {
        var bad = try object()
        try #require(bad[field] != nil, "`full` 少了 \(field)")
        bad[field] = [1, 2]
        var without = try object()
        without[field] = nil
        // 勾選整格壞掉就不知道他取消過哪幾台：遠端一起當關，不連。
        if field == "shownMachines" { without["showsRemoteSessions"] = false }

        let loaded = try #require(try load(bad), "整份被丟掉了")
        // 「解不開」＝「沒寫那一格」。
        #expect(loaded == (try load(without)))
        // 額度兩格是一組，少一格另一格本來就不收。
        let gone = field.hasPrefix("quota") ? ["quotaCritical", "quotaTight"] : [field]
        #expect(kept(loaded) == Set(Self.fields).subtracting(gone))
    }

    @Test("面板的用量段沒調過＝開；關掉讀得回來")
    func panelUsageDefaultsToOn() throws {
        var none = try object()
        none["showsPanelUsage"] = nil
        #expect(try #require(try load(none)).panelUsageOn)
        #expect(try #require(try load(object())).panelUsageOn == false)
        #expect(Preferences().showsPanelUsage == nil)
    }

    @Test("勾選壞一筆：那一筆當沒勾，取消過的照樣是取消")
    func oneBadMachineKeepsTheOthersHidden() throws {
        var bad = try object()
        bad["shownMachines"] = ["herdr:m1": false, "rex:h1": true, "herdr:m2": "x"] as [String: Any]
        let loaded = try #require(try load(bad))
        #expect(loaded.shownMachines == ["herdr:m1": false, "rex:h1": true, "herdr:m2": false])
        #expect(loaded.showsRemoteSessions == true)
    }

    @Test("認不得的列舉值（未來版本寫的）不會把關掉的連網開關打開")
    func unknownEnumValueKeepsTheSwitches() throws {
        var future = try object()
        future["panelStyle"] = "hologram"
        let loaded = try #require(try load(future))
        #expect(loaded.panelStyle == nil)
        #expect(loaded.readsUsageReport == false)
        #expect(loaded.checksForUpdates == false)
    }

    @Test("整份不是 JSON 物件：讀是 nil；寫之前原檔改名留一份",
          arguments: ["{ 不是 json", "[1,2]", "\"hello\"", "{\"morningHour\":9"])
    func brokenFilesAreKeptAside(text: String) throws {
        let url = temp()
        try write(text, to: url)
        #expect(Preferences.load(url) == nil)
        #expect(Preferences.save(Preferences(morningHour: 7), to: url))
        #expect(try String(contentsOf: backup(of: url), encoding: .utf8) == text)
        #expect(Preferences.load(url)?.morningHour == 7)
    }

    @Test("已經有一份 .bad：蓋掉")
    func theBackupIsOverwritten() throws {
        let url = temp()
        try write("新的壞檔", to: url)
        try write("舊的備份", to: backup(of: url))
        #expect(Preferences.save(Preferences(), to: url))
        #expect(try String(contentsOf: backup(of: url), encoding: .utf8) == "新的壞檔")
    }

    @Test("好的檔、空檔、不存在：不留 .bad，也不動既有的那一份",
          arguments: [Optional(DamagedPreferencesTests.full), "{}", "{\"panelStyle\":3}", "", nil])
    func nothingToKeep(text: String?) throws {
        let url = temp()
        try write("舊的備份", to: backup(of: url))
        if let text { try write(text, to: url) }
        #expect(Preferences.save(Preferences(morningHour: 7), to: url))
        #expect(try String(contentsOf: backup(of: url), encoding: .utf8) == "舊的備份")
    }
}
