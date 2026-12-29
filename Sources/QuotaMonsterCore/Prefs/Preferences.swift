import Foundation

/// 警示音效要放什麼。
/// 額度區塊底下那張圖的兩種看法。
/// 下拉面板畫哪一種版面。
///
/// ### 為什麼這可以是一個偏好
/// `Preferences` 的判準是「**調壞的方向是不是無聲的**」——
/// 被擋在外面的是 `SoundBudget.capacity` 那種調錯會安靜吞掉通知的東西。
/// 這一格與 `ChartStyle` 同一類：**它不是門檻，是視圖**，
/// 選錯的後果是你看到另一個版面，響亮得不能再響亮。
public enum PanelStyle: String, Equatable, Sendable, Codable, CaseIterable {
    /// 今天的面板：額度三欄 + 圖表 + session 逐列 + footer。
    case full
    /// 簡易頁：放大的選單列標記 + 兩個讀數 + 一行活動摘要。
    ///
    /// ⚠️ 它**沒有** session 清單，所以也沒有 `ScrollView` ——
    /// 高度是純加法。這件事有兩個下游影響，兩個都要記得：
    /// (1) `RenderPanel` 不可以對它做 `splice()`（那會寫出一張使用者看不到的合成圖）；
    /// (2) `blockedBanner` 那個沒有上限的 `ForEach` 在這裡沒有 ScrollView 吸收。
    case simple

    /// ⚠️ 預設是完整版 —— 簡易頁是**加**出來的選項，不是取代。
    public static let standard: PanelStyle = .full

    public var label: String {
        switch self {
        case .full:   return "完整"
        case .simple: return "簡易"
        }
    }

    /// 切換鍵上要寫的字：顯示**另一邊**的名字。
    public var otherLabel: String { other.label }

    public var other: PanelStyle {
        switch self {
        case .full:   return .simple
        case .simple: return .full
        }
    }
}

public enum ChartStyle: String, Equatable, Sendable, Codable, CaseIterable {
    /// 七根長條，一天一根。回答「哪一天燒了多少」。
    case daily
    /// 從窗口起點爬到現在的累計曲線。回答「到現在為止燒了多少」。
    case cumulative

    /// ⚠️ 預設是長條圖 —— 使用者原本要的就是「每天多少」。
    public static let standard: ChartStyle = .daily

    public var label: String {
        switch self {
        case .daily:      return "每日長條"
        case .cumulative: return "累計曲線"
        }
    }
}

public enum AlertSoundChoice: Equatable, Sendable, Codable {
    /// `NSSound(named:)` 找得到的名字。`~/Library/Sounds` 裡使用者自己的 .wav 也算。
    case named(String)
    /// 不出聲。
    case silent
}

/// 門檻的 ± 鍵一次走到哪：那個方向的下一個 5 的倍數。
///
/// ⚠️ 用整數百分比算。拿比例值一路 ±0.05 會累出浮點誤差，按到後來連另一格都被夾動。
/// 不在格線上的舊值（手改的、舊版存的）按一下就回到格線。
public enum PercentStep {
    public static let size = 5

    public static func up(_ percent: Int) -> Int { (percent / size + 1) * size }

    /// `percent` 要大於 0。
    public static func down(_ percent: Int) -> Int { (percent - 1) / size * size }
}

/// 使用者直接調過的東西。**沒調過的欄位在磁碟上不存在。**
///
/// ### 為什麼這個檔案存在（套 `NotifyState` 檔頭的三問）
/// 1. **是不是使用者直接下的指令？** 是 —— 這整個型別的定義就是那個。
/// 2. **是不是抑制方向？** 不是。裡面每一項調壞了都**看得出來**
///    （聽不到聲音、靜音在錯的時間解除、顏色在錯的百分比變）。
///    看不出來的那些**不在這裡**，那是刻意的（見下）。
/// 3. **跨度有沒有長過 app 的一次執行？** 有，它是永久的。
/// 三問都指向「要存」，所以它存。
///
/// ### ⚠️ 為什麼欄位這麼少
/// 這個 app 有將近三十個門檻，這裡只有三個。被擋在外面的分成兩種：
///
/// - **有量測撐著的界線。** 例：`CompletionTracker.settleWindow = 90`
///   （〔實測 n=153〕兩行式 end_turn 的間隔最大 51.8 秒，砍到 45 秒就會在
///   使用者眼前還沒有任何文字時宣告完成）、`SoundBudget.capacity = 3`
///   （往下調會**安靜地**吞掉真的完成通知 —— 沒有聲音與沒有事件在使用者端
///   一模一樣）。**使用者親自選過不等於它是口味**：`capacity` 與
///   `Presence.idleThreshold` 都是使用者拍板的，但它們調壞的方向是無聲的。
/// - **兩個方向都無聲的。** 這種常數加上下限也不會變安全，只會**感覺**安全：
///   一個「從來不發生」的功能與一個「被關掉」的功能長得一模一樣。
///
/// ### ⚠️ 也刻意沒有通用的旋鈕登記表
/// 沒有 `Tunable<V>`、沒有 `TuningKey`、沒有解析型別。有登記表就等於
/// 「加一格旋鈕＝改一行」，而**一份加起來很便宜的白名單不是白名單**。
/// 具名欄位讓第四格旋鈕的成本是一個欄位 + 一列 UI + 一則測試 ——
/// 那個摩擦力是功能，不是阻力。
///
/// ### ⚠️ 不用 `UserDefaults`
/// 純 CLI binary（`--dump` 這些）沒有 bundle identifier，`UserDefaults.standard`
/// 會落在以行程名推出的網域，而 `.app` 落在 `com.…QuotaMonster` ——
/// 於是 `--dump` 會印出一個 app 根本沒在讀的數字，**兩邊都不報錯**。
/// 那是規矩 28（說謊的診斷比沒有診斷更糟）。
/// 而且 `registerDefaults` 在設計上就是「把每個預設值再寫一次」，是規矩 2 的反面。
public struct Preferences: Equatable, Sendable, Codable {

    /// nil ＝ 沒調過，用預設。
    ///
    /// ⚠️ **每一格都是 Optional，而且磁碟上不可以出現預設值。**
    /// 這樣新的量測把預設從 90 改成 120 時，沒調過的使用者會跟著走 ——
    /// 而把預設值寫進檔案的設計做不到這件事。一個沒動過設定的使用者，
    /// 他的 `preferences.json` 是 `{}`。
    public var alertSound: AlertSoundChoice?
    /// 「靜音到明早」的那個「明早」是幾點。
    public var morningHour: Int?
    /// context 壓力的黃／紅門檻。權威是使用者自己的狀態列腳本。
    public var contextYellow: Int?
    public var contextRed: Int?
    /// 額度分級的兩個邊界（剩餘比例）。**兩個要嘛都有、要嘛都沒有** ——
    /// 只設一邊會讓另一邊用預設，而那兩個數的意義是相對的。
    public var quotaCritical: Double?
    public var quotaTight: Double?

    /// 額度區塊底下那張圖要畫哪一種。
    ///
    /// ### ⚠️ 這一格通得過「什麼該做成旋鈕」那條判準，而且理由與其他四格不同
    /// 其他四格是**門檻**（曲線上的一個點），這一格**根本不是門檻，是視圖** ——
    /// 兩種畫的是同一份資料，只是問不同的問題：
    /// - `daily`：**哪一天**燒了多少 → 日界附近看不到就會出錯（見 `WatchLog`）
    /// - `cumulative`：**到現在為止**燒了多少 → 不需要分天，所以沒有歸屬問題
    ///
    /// 而這個 repo 的判準是「**調壞的方向是不是無聲的**」。
    /// 選錯這一格的後果是**看得見的**（你看到另一張圖），所以它該做成旋鈕。
    public var chartStyle: ChartStyle?

    /// 下拉面板畫哪一種版面。nil ＝ 沒調過，用 `PanelStyle.standard`。
    public var panelStyle: PanelStyle?

    /// 要不要定時向 `claude` 要每個帳號的額度報表。nil ＝ 沒調過。
    ///
    /// ⚠️ **同一類：它決定 app 會不會連網**（`claude` 會去問 Anthropic）。
    public var readsUsageReport: Bool?

    /// 實際要不要問。**預設只定義在這裡**（規矩 2）：沒調過 ＝ 開。
    public var usageReportOn: Bool { readsUsageReport ?? true }

    /// 帳號的暱稱。鍵是 `AccountUsageName.key(configDir:)`，不用 uuid 或 email。
    public var accountNicknames: [String: String]?

    /// 要不要每隔幾小時去 GitHub 問一次「有沒有新版」。
    ///
    /// ⚠️ **這一格不是口味：它決定 app 自己的程式碼會不會連網。**
    /// 這個 app 在 0.3.0 之前完全沒有任何網路呼叫，而 README 與 SECURITY.md
    /// 都寫著這件事、還附了讓讀者自己驗證的 `grep`。所以它不是口味，是**性質**。
    ///
    /// 預設**開**，理由是「使用者永遠不知道有新版」本身就是一個問題，
    /// 而這個檢查送出去的東西只有一個 HTTP GET（沒有任何識別碼、沒有遙測）。
    /// 但它必須關得掉，而且關掉之後 app 自己的程式碼一個網路呼叫都不會發出 ——
    /// 那是 SECURITY.md 那個承諾在 0.3.0 之後唯一還能成立的形式。
    public var checksForUpdates: Bool?

    /// 要不要問 herdr 遠端機器上的 session（併進面板的清單）。
    ///
    /// ⚠️ **與 `checksForUpdates` 同一類：它決定 app 會不會多啟動一個外部程式。**
    /// 打開之後 app 每台機器每 10 秒左右執行一次 herdr，herdr 再用使用者自己設好的 SSH 連到他自己的機器。
    /// app 本身沒有新增任何網路程式碼，但「我的 session 清單離開了這台機器」是使用者該決定的事，
    /// 所以**預設關**（nil ＝ 關），而且關掉之後一次 herdr 都不會執行。
    public var showsRemoteSessions: Bool?

    /// 實際要不要問 herdr。**預設只定義在這裡**（規矩 2）：沒調過 ＝ 關。
    public var remoteSessionsOn: Bool { showsRemoteSessions ?? false }

    /// 要不要定時問本機的 Rex「每個 pane 裡的 Claude 在做什麼」。
    ///
    /// ⚠️ **同一類：它決定 app 會不會多啟動一個外部程式**（`rex`，只讀；本機掃描不連網）。
    /// 與遠端那一格相反，**預設開**（nil ＝ 開）：只開這一格的話，只問本機的 Rex；別台電腦要另外勾。
    /// 沒裝 Rex 的人一次都不會執行到。關掉之後 app 不再執行任何 `rex`（勾過的電腦也一起停）。
    public var readsRexStatus: Bool?

    /// 實際要不要問 Rex。**預設只定義在這裡**（規矩 2）：沒調過 ＝ 開。
    public var rexStatusOn: Bool { readsRexStatus ?? true }

    /// 「顯示哪幾台」：使用者明確勾過或取消過的那幾台（key 見 `MachineCatalog`，讀法見同一個檔的 extension）。
    ///
    /// nil／沒有那個 key ＝ 沒調過：這台顯示；其他機器只有「開過遠端、而且 herdr 看得到」的顯示
    /// —— 那是加這一格之前就看得到的，不可以因為升級而默默消失。
    public var shownMachines: [String: Bool]?

    /// 勾或取消時那台叫什麼（key 同 `shownMachines`）。
    /// ⚠️ **只拿來顯示**（清單裡沒有那台時），不參與任何判斷。
    public var machineNames: [String: String]?

    public init(alertSound: AlertSoundChoice? = nil, morningHour: Int? = nil,
                contextYellow: Int? = nil, contextRed: Int? = nil,
                quotaCritical: Double? = nil, quotaTight: Double? = nil) {
        self.alertSound = alertSound
        self.morningHour = morningHour
        self.contextYellow = contextYellow
        self.contextRed = contextRed
        self.quotaCritical = quotaCritical
        self.quotaTight = quotaTight
    }

    /// 一格一格解：解不開的那一格當沒調過，其他照留。
    ///
    /// ⚠️ 整份一起解的話，一個認不得的值（例如未來版本的 `panelStyle`）就讓使用者
    /// 關掉的連網開關全部變回開。⚠️ 加欄位要在這裡加一行（`DamagedPreferencesTests` 守著）。
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func field<T: Decodable>(_ key: CodingKeys) -> T? {
            (try? c.decodeIfPresent(T.self, forKey: key)) ?? nil
        }
        alertSound = field(.alertSound)
        morningHour = field(.morningHour)
        contextYellow = field(.contextYellow)
        contextRed = field(.contextRed)
        quotaCritical = field(.quotaCritical)
        quotaTight = field(.quotaTight)
        chartStyle = field(.chartStyle)
        panelStyle = field(.panelStyle)
        readsUsageReport = field(.readsUsageReport)
        accountNicknames = field(.accountNicknames)
        checksForUpdates = field(.checksForUpdates)
        showsRemoteSessions = field(.showsRemoteSessions)
        readsRexStatus = field(.readsRexStatus)
        // ⚠️ 這一格不可以整格當沒調過：herdr 的機器沒調過就是顯示，取消過的會重新被讀。
        // 壞的那一筆當沒勾；整格壞掉就不知道他取消過誰，遠端一起當關。
        let machines: [String: Lenient]? = field(.shownMachines)
        shownMachines = machines?.mapValues { $0.value ?? false }
        if machines == nil, c.contains(.shownMachines),
           (try? c.decodeNil(forKey: .shownMachines)) != true { showsRemoteSessions = false }
        machineNames = field(.machineNames)
        tokenUnit = field(.tokenUnit)
        projectGrouping = field(.projectGrouping)
        showsPanelUsage = field(.showsPanelUsage)
    }

    /// 解不開就是 nil 的一個 Bool，不讓整張表跟著丟掉。
    private struct Lenient: Decodable {
        let value: Bool?
        init(from decoder: Decoder) throws {
            value = try? decoder.singleValueContainer().decode(Bool.self)
        }
    }

    public static let empty = Preferences()

    // ── 夾限 ───────────────────────────────────────────────────

    /// 把手改壞的值夾回合理範圍。
    ///
    /// ⚠️ **在 `load` 的時候做，不是在 UI 做。** UI 的 `Picker` 本來就生不出
    /// 荒謬的值；這一層擋的是有人直接編輯 JSON。
    /// 夾不回來的（黃 ≥ 紅）整組丟掉 —— 那不是一個可以夾的錯，
    /// 而一組互相矛盾的門檻比沒有設定更糟。
    public func sanitised() -> Preferences {
        var p = self
        // chartStyle / panelStyle 不需要夾限：它們是列舉，解不出來的那一格在 `init(from:)` 就是 nil。
        p.morningHour = morningHour.map { min(max($0, 0), 23) }
        // 空白的暱稱等於沒設；全部清掉就整格不寫。
        let nicknames = accountNicknames?.compactMapValues { AccountUsageName.nickname($0) }
        p.accountNicknames = nicknames?.isEmpty == false ? nicknames : nil
        // 名字是別台機器給的字串，進檔前過一次。
        let names = machineNames?.compactMapValues { HerdrOutput.clean($0, max: HerdrOutput.maxText) }
        p.machineNames = names?.isEmpty == false ? names : nil
        let y = contextYellow.map { min(max($0, 1), 99) }
        let r = contextRed.map { min(max($0, 2), 100) }
        if let y, let r, y >= r {
            p.contextYellow = nil
            p.contextRed = nil
        } else {
            p.contextYellow = y
            p.contextRed = r
        }
        // 額度門檻：只設一邊就整組丟掉（兩個數的意義是相對的），
        // 其餘交給 `QuotaThresholds.init` 夾限。
        if let c = quotaCritical, let t = quotaTight {
            let fixed = QuotaThresholds(critical: c, tight: t)
            p.quotaCritical = fixed.critical
            p.quotaTight = fixed.tight
        } else {
            p.quotaCritical = nil
            p.quotaTight = nil
        }
        return p
    }

    // ── 讀寫 ───────────────────────────────────────────────────

    public static let relativePath =
        "Library/Application Support/QuotaMonster/preferences.json"

    public static func defaultURL(home: URL) -> URL {
        home.appendingPathComponent(relativePath)
    }

    /// 整份不是 JSON 物件、空檔、不存在一律回 nil。**不丟錯。**
    public static func load(_ url: URL) -> Preferences? {
        guard let data = try? Data(contentsOf: url), !data.isEmpty,
              let p = try? JSONDecoder().decode(Preferences.self, from: data)
        else { return nil }
        return p.sanitised()
    }

    /// ⚠️ **這個寫入器不自我收尾。** `NotifyState.save` 會在寫檔時清掉過期的
    /// `mutedUntil` —— 那是一個會自己刪東西的檔案。偏好檔繼承那個形狀就完了：
    /// 使用者的設定會在某次寫檔時被悄悄改掉。
    @discardableResult
    public static func save(_ p: Preferences, to url: URL) -> Bool {
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        guard let data = try? e.encode(p.sanitised()) else { return false }
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard keepAsideIfUnreadable(url) else { return false }
        do { try data.write(to: url, options: .atomic) } catch { return false }
        return true
    }

    /// 原檔整份不是 JSON 物件（手改壞了）的話，蓋掉之前改名成 `<檔名>.bad`，舊的那份蓋掉。
    /// 空檔沒有東西可留，不動既有的 `.bad`。
    ///
    /// - Returns: false ＝ 該留但改名失敗，那就不要寫。
    private static func keepAsideIfUnreadable(_ url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url), !data.isEmpty,
              !((try? JSONSerialization.jsonObject(with: data)) is [String: Any])
        else { return true }
        // `rename` 會原子地蓋掉舊的那一份，而且不會遞迴刪掉同名的資料夾。
        return rename(url.path, url.appendingPathExtension("bad").path) == 0
    }

    // ── 用量 ───────────────────────────────────────────────────
    // 新欄位附加在這裡。解碼那幾行在 `init(from:)` 最後。

    /// 數量用哪一套單位寫。nil ＝ 沒調過。
    public var tokenUnit: TokenUnit?

    /// 用量頁的專案怎麼分。nil ＝ 沒調過。
    public var projectGrouping: ProjectGroupingMode?

    /// 下拉面板要不要畫用量段。nil ＝ 沒調過。
    public var showsPanelUsage: Bool?
}

/// 用量頁的「專案」是什麼。
public enum ProjectGroupingMode: String, Equatable, Sendable, Codable, CaseIterable {
    /// 同一個 git repo 的子資料夾與工作樹算一個（`ProjectResolver`）。
    case repository
    /// 每個工作目錄各算一個。
    case folder

    public static let standard: ProjectGroupingMode = .repository

    public var label: String {
        switch self {
        case .repository: "依 repo"
        case .folder: "依資料夾"
        }
    }
}

extension Preferences {
    /// 實際用哪一套。**預設只定義在各自的 `standard`。**
    public var tokenUnitChoice: TokenUnit { tokenUnit ?? .standard }
    public var projectGroupingChoice: ProjectGroupingMode { projectGrouping ?? .standard }
    /// 沒調過 ＝ 開。
    public var panelUsageOn: Bool { showsPanelUsage ?? true }
}
