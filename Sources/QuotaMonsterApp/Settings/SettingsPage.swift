import AppKit
import SwiftUI
import QuotaMonsterCore

/// 版面、字級、配色照使用者同意過的樣張。
enum SettingsTheme {
    static let background = Color(.sRGB, red: 30 / 255, green: 30 / 255, blue: 30 / 255)
    static let accent = Color(.sRGB, red: 0x33 / 255, green: 0x8C / 255, blue: 0xED / 255)
    static let sidebarWidth: CGFloat = 262
}

/// 左欄的一項，也是右邊的一張卡。**要多一類就在 `SettingsPage.categories` 加一段。**
struct SettingsCategory: Identifiable {
    let id: String
    let title: String
    let content: AnyView

    init(_ id: String, _ title: String, @ViewBuilder content: () -> some View) {
        self.id = id
        self.title = title
        self.content = AnyView(content())
    }
}

/// 「設定」那一頁：左欄分類、右邊卡片。不帶視窗，放進哪裡都可以（現在是主視窗的「設定」分頁）。
///
/// ⚠️ 樣張只有深色，卡片與色塊是疊在深底上的半透明白 —— 所以整頁固定深色。
struct SettingsPage: View {

    @Bindable var store: DataStore
    /// 音效清單。由呼叫端抓一次傳進來，不要每次重繪都掃目錄。
    let sounds: [String]
    var play: @MainActor () -> Void = SoundControl.playSound
    /// 登入時啟動：真相在系統那邊，不在偏好檔。測試與離屏渲染換成合成值。
    var loginState: @MainActor () -> LoginItemState = { LoginItem.state }
    var applyLogin: @MainActor (LoginItemState.Action) -> Void = { LoginItem.apply($0) }

    @State private var selected: String?
    @State private var loginRead: LoginItemState?

    var categories: [SettingsCategory] {
        [
            SettingsCategory("panel", "選單列面板") { panelRows },
            SettingsCategory("quota", "額度") { quotaRows },
            SettingsCategory("usage", "用量") { usageRows },
            SettingsCategory("notify", "通知") { notifyRows },
            SettingsCategory("machines", "電腦") { machineRows },
            SettingsCategory("general", "一般") { generalRows },
        ]
    }

    var body: some View {
        let categories = categories
        ScrollViewReader { proxy in
            HStack(spacing: 0) {
                sidebar(categories) { id in
                    selected = id
                    proxy.scrollTo(id, anchor: .top)
                }
                Divider().opacity(0.6)
                ScrollView(.vertical) {
                    VStack(spacing: 14) {
                        ForEach(categories) { card($0).id($0.id) }
                        Text("這裡只放這幾項。其餘的門檻都有量測撐著 —— 調了會安靜地壞掉，所以它們不在這裡。")
                            .font(.system(size: 10.5)).foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(18)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SettingsTheme.background)
        .environment(\.colorScheme, .dark)
        // 面板 footer 也改得到登入時啟動，回到這扇視窗時重讀。
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            loginRead = loginState()
        }
    }

    private func sidebar(_ categories: [SettingsCategory],
                         pick: @escaping (String) -> Void) -> some View {
        let current = selected ?? categories.first?.id
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(categories) { category in
                let on = category.id == current
                Button { pick(category.id) } label: {
                    Text(category.title)
                        .font(.system(size: 12.5, weight: on ? .semibold : .regular))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10).padding(.vertical, 9)
                        .background {
                            if on {
                                RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.11))
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityIdentifier("settings.category.\(category.id)")
            }
            Spacer()
        }
        .padding(.horizontal, 8).padding(.top, 14)
        .frame(width: SettingsTheme.sidebarWidth)
        .background(Color.black.opacity(0.16))
    }

    private func card(_ category: SettingsCategory) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(category.title).font(.system(size: 12, weight: .semibold))
            category.content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.035)))
        .overlay(RoundedRectangle(cornerRadius: 10)
            .strokeBorder(Color.white.opacity(0.07), lineWidth: 0.7))
    }

    private func row(_ title: String, _ note: String,
                     @ViewBuilder control: () -> some View) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12.5))
                Text(note).font(.system(size: 10.5)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            control()
        }
        .frame(minHeight: 32)
    }

    private func onOff(_ field: String, _ title: String, _ note: String, _ isOn: Bool,
                       _ set: @escaping (Bool) -> Void) -> some View {
        row(title, note) {
            PrefSwitch(id: "pref.\(field).toggle", label: title, isOn: isOn) { set(!isOn) }
        }
    }

    // ── 選單列面板 ─────────────────────────────────────────────

    @ViewBuilder private var panelRows: some View {
        row("版面", "簡易＝放大的標記＋兩個讀數；完整＝連 session 一起看") {
            PanelStyleControl(store: store)
        }
        row("額度底下那張圖", "長條看「哪一天燒的」，曲線看「到現在燒了多少」") {
            PrefCycle(field: "chartStyle", name: "圖表樣式", value: store.chartStyle.label) {
                store.cycleChartStyle($0)
            }
        }
    }

    // ── 用量 ───────────────────────────────────────────────────

    @ViewBuilder private var usageRows: some View {
        let grouping = store.preferences.projectGroupingChoice
        row("專案怎麼歸類",
            grouping == .repository ? "同一個 repo 的工作樹算在一起" : "每個工作目錄各算一個") {
            PrefCycle(field: "projectGrouping", name: "專案歸類", value: grouping.label) {
                store.cycleProjectGrouping($0)
            }
        }
        row("數字的單位", "萬／億，或 K／M／B") {
            PrefCycle(field: "tokenUnit", name: "數字單位", value: store.preferences.tokenUnitChoice.label) {
                store.cycleTokenUnit($0)
            }
        }
        onOff("showsPanelUsage", "在面板顯示用量",
              "完整版面多一段今天與這 7 天的用量，清單改用捲的；螢幕高度不夠時先收起它，釘選優先",
              store.preferences.panelUsageOn) { store.setShowsPanelUsage($0) }
    }

    // ── 額度 ───────────────────────────────────────────────────

    @ViewBuilder private var quotaRows: some View {
        quotaThresholdRow
        onOff("readsUsageReport", "每個帳號的額度報表",
              "每 5 分鐘替每個帳號執行一次 claude，會連到 Anthropic，不花 token；關掉就沒有分模型用量",
              store.preferences.usageReportOn) { store.setReadsUsageReport($0) }
        if accounts.count > 1 { nicknameRows }
        contextRow
    }

    /// ⚠️ 說明那一行**必須**寫出「這同時決定額度警告什麼時候響」。
    /// T3 是在分級**變了的那一刻**發的，所以把 critical 調到 5%，
    /// 紅色警告也跟著晚到剩 5% 才響。
    private var quotaThresholdRow: some View {
        // 比較與加減都在整數百分比上做，存的時候才除回去（見 `PercentStep`）。
        let tight = Int((store.quotaThresholds.tight * 100).rounded())
        let critical = Int((store.quotaThresholds.critical * 100).rounded())
        func set(_ critical: Int, _ tight: Int) {
            store.setQuota(critical: Double(critical) / 100, tight: Double(tight) / 100)
        }
        return row("剩多少開始緊張", "這同時決定額度警告什麼時候響，不只是顏色") {
            HStack(spacing: 14) {
                PrefNudge(field: "quotaTight", name: "綠色門檻", current: "\(tight)%",
                          canDecrease: PercentStep.down(tight) > critical, canIncrease: tight < 90,
                          decrease: { set(critical, PercentStep.down(tight)) },
                          increase: { set(critical, PercentStep.up(tight)) }) {
                    swatch(.green, tight)
                }
                PrefNudge(field: "quotaCritical", name: "紅色門檻", current: "\(critical)%",
                          canDecrease: critical > PercentStep.size,
                          canIncrease: PercentStep.up(critical) < tight,
                          decrease: { set(PercentStep.down(critical), tight) },
                          increase: { set(PercentStep.up(critical), tight) }) {
                    swatch(.red, critical)
                }
            }
        }
    }

    /// ⚠️ 標題刻意寫「對齊我的狀態列」而不是「context 門檻」。
    /// **權威不在這個 app 裡，在使用者自己的狀態列腳本裡** ——
    /// 而規矩 24（黃／琥珀只代表「要你輸入」）唯一授權的例外就是這裡，
    /// 授權的理由正是「它抄的是使用者自己的色階」。
    private var contextRow: some View {
        // 與面板經過同一個解析點（`DataStore.contextThresholds`）—— 不另寫 `?? 預設`。
        let t = store.contextThresholds
        let yellow = t.yellow, red = t.red
        return row("對齊我的狀態列（context 壓力）",
                   "這兩個數要跟你自己的 statusline 腳本一樣，面板才是同一套語彙") {
            HStack(spacing: 14) {
                // ⚠️ 兩邊互相夾住 —— 讓「黃 ≥ 紅」在 UI 上就到不了。
                // `Preferences.sanitised()` 那一層擋的是手改 JSON，不是這裡。
                PrefNudge(field: "contextYellow", name: "context 黃色門檻", current: "\(yellow)%",
                          canDecrease: yellow > PercentStep.size,
                          canIncrease: PercentStep.up(yellow) < red,
                          decrease: { store.setContextYellow(PercentStep.down(yellow)) },
                          increase: { store.setContextYellow(PercentStep.up(yellow)) }) {
                    swatch(.yellow, yellow)
                }
                PrefNudge(field: "contextRed", name: "context 紅色門檻", current: "\(red)%",
                          canDecrease: PercentStep.down(red) > yellow, canIncrease: red < 100,
                          decrease: { store.setContextRed(PercentStep.down(red)) },
                          increase: { store.setContextRed(PercentStep.up(red)) }) {
                    swatch(.red, red)
                }
            }
        }
    }

    private var accounts: [ClaudeAccount] { store.accountBoard?.accounts.map(\.account) ?? [] }

    /// 只在兩個以上帳號時出現 —— 只有一個的話畫面上根本不寫名字。
    ///
    /// ⚠️ 這個 app 是 `.accessory`，**沒有應用程式選單列** —— ⌘C／⌘V 在視窗裡沒有作用，
    /// 而且沒有任何提示。暱稱很短、用打的就好。
    private var nicknameRows: some View {
        // 沒設暱稱時會叫什麼，寫在欄位的提示字裡。
        let defaults = AccountUsageName.names(for: accounts, nicknames: [:])
        return VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text("帳號暱稱").font(.system(size: 12.5))
                Text("面板上用來分辨帳號；留空就用欄位裡灰字那個名字")
                    .font(.system(size: 10.5)).foregroundStyle(.secondary)
            }
            ForEach(Array(zip(accounts, defaults)), id: \.0.id) { account, fallback in
                let key = AccountUsageName.key(configDir: account.configDir)
                HStack(spacing: 12) {
                    Text(account.configDir?.lastPathComponent ?? "預設帳號")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    NicknameField(initial: store.preferences.accountNicknames?[key] ?? "",
                                  placeholder: fallback,
                                  label: "暱稱，\(account.configDir?.lastPathComponent ?? "預設帳號")") {
                        store.setNickname($0, key: key)
                    }
                        .frame(width: 220)
                }
            }
        }
    }

    // ── 通知 ───────────────────────────────────────────────────

    @ViewBuilder private var notifyRows: some View {
        row("有人在等你時的音效", "轉到哪一個就試聽哪一個") {
            SoundControl(store: store, sounds: sounds, play: play)
        }
        row("「靜音到明早」的明早", "面板那一行本來就會寫出實際到期時刻") {
            let hour = store.morningHour
            let time = String(format: "%02d:00", hour)
            PrefNudge(field: "morningHour", name: "靜音到明早的時刻", current: time,
                      canDecrease: hour > 5, canIncrease: hour < 11,
                      decrease: { store.setMorningHour(hour - 1) },
                      increase: { store.setMorningHour(hour + 1) }) {
                Text(time)
            }
        }
    }

    // ── 電腦 ───────────────────────────────────────────────────

    /// ⚠️ **勾了就是同意定時連過去。** 清單裡可能有別人的共用機器，所以預設只開這台。
    @ViewBuilder private var machineRows: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("顯示哪幾台電腦").font(.system(size: 12.5))
                Text("勾了之後每 10 秒左右連過去讀那台的 session 標題與狀態；沒勾的一次都不連。"
                        + "面板與選單列的計數只算勾選的")
                    .font(.system(size: 10.5)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            MachineChecklist(store: store)
        }
        // ⚠️ 預設開（沒勾別台電腦時只問本機的 Rex，沒裝 Rex 的人一次都不會執行到）。
        onOff("readsRexStatus", "讀取 Rex 的 session 狀態",
              "裝了 Rex 的話每 3 秒左右用唯讀指令問一次本機的 Rex，按「跳過去」時會切它的分頁；只有上面勾了的電腦才會連過去。關掉就一次都不執行",
              store.readsRexStatus) { store.setReadsRexStatus($0) }
        // ⚠️ 預設關：打開之後 app 會定期執行 herdr，herdr 再經使用者自己的 SSH 連出去。
        onOff("showsRemoteSessions", "顯示 herdr 連著的遠端機器",
              "打開後每台機器每 10 秒左右執行一次 herdr，它會經你設好的 SSH 去問那台機器（只看得到 herdr 分頁裡的）；關掉就一次都不執行",
              store.showsRemoteSessions) { store.setShowsRemoteSessions($0) }
    }

    // ── 一般 ───────────────────────────────────────────────────

    @ViewBuilder private var generalRows: some View {
        // ⚠️ 這一格決定 app 會不會連網，所以必須關得掉。
        // 這段刻意不寫出那個網路型別的名字（README 與 SECURITY.md 請讀者 grep 它）。
        onOff("checksForUpdates", "每隔幾小時看看有沒有新版",
              "問 GitHub 最新版本號，app 自己發出的網路請求只有這一個；關掉就不發",
              store.checksForUpdates) { store.setChecksForUpdates($0) }
        loginRow
    }

    /// 不是 .app bundle 的時候整個不畫 —— 一個按了保證沒用的按鈕比沒有按鈕更糟。
    @ViewBuilder private var loginRow: some View {
        let state = loginRead ?? loginState()
        if state.isVisible {
            row("登入時自動啟動",
                state == .blockedBySystem ? "你在系統設定裡關掉了它，要到「登入項目」那一頁打開"
                                          : "登入這台 Mac 時自動打開 QuotaMonster") {
                if state == .blockedBySystem {
                    Button { pressLogin(state) } label: { PrefChip { Text("開啟系統設定") } }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("login.toggle")
                } else {
                    PrefSwitch(id: "login.toggle", label: "登入時自動啟動", isOn: state == .on) {
                        pressLogin(state)
                    }
                }
            }
        }
    }

    private func pressLogin(_ state: LoginItemState) {
        applyLogin(state.action)
        // ⚠️ 重讀，不要自己翻旗標：註冊可能失敗、也可能被系統設定擋著。
        loginRead = loginState()
    }

    private func swatch(_ colour: Color, _ percent: Int) -> some View {
        HStack(spacing: 5) {
            Circle().fill(colour).frame(width: 7, height: 7)
            Text("\(percent)%").frame(minWidth: 30, alignment: .trailing)
        }
    }
}
