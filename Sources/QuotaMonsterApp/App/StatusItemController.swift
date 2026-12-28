import AppKit
import SwiftUI
import QuotaMonsterCore

/// 控制器只用到狀態列項目上的那顆按鈕。抽出來是為了讓測試給一顆假的 ——
/// 建真的 `NSStatusItem` 會在選單列放一個圖示。
@MainActor
protocol StatusButtonHost: AnyObject {
    var statusButton: NSButton? { get }
}

extension NSStatusItem: StatusButtonHost {
    var statusButton: NSButton? { button }
}

/// 選單列項目本身。
@MainActor
final class StatusItemController {

    private let item: any StatusButtonHost
    private let popover: NSPopover
    private let panel: NSHostingController<PanelView>
    private let store: DataStore
    /// 清單的展開與凍結 —— 只活在「面板開著」這段時間。
    private let listState = PanelListState()
    private var lastRendered: GlyphState?
    /// 上次繪製時選單列是不是深色。外觀改變也要重畫，否則墨色會留在錯的那一邊。
    private var lastInkWasDark: Bool?
    private var breath = BreathController(
        reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
        lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
    private var animator: BreathAnimator?
    private var finishBlink = FinishBlinkController()
    private let preferences = PreferencesWindow(present: WindowPresentation.front)
    private var pulseTimer: Timer?
    private var pulseFrames: [NSImage] = []
    private var pulseBase: NSImage?
    private var pulseIndex = 0

    /// 面板用量段。主視窗那邊（`MainShell`）接好才有。
    var panelUsage: PanelUsageModel? {
        didSet { panel.rootView.usage = panelUsage }
    }

    /// 面板列上的工單進度。同樣是 `MainShell` 接好才有。
    var panelTickets: PanelTicketsModel? {
        didSet { listState.tickets = panelTickets }
    }

    /// - Parameters:
    ///   - host: 只有測試會給。正式路徑一律是 nil ＝ 在選單列建一個。
    ///   - popover: 只有測試會給，拿來看有沒有被叫去關。
    init(store: DataStore, host: (any StatusButtonHost)? = nil,
         popover: NSPopover = NSPopover()) {
        self.store = store
        self.popover = popover
        panel = NSHostingController(rootView: PanelView(store: store, listState: listState))
        // ⚠️ 固定寬度，**絕不使用 .variableLength**。
        // 寬度會變的 status item 會在每次 agent 開始或結束時推動選單列上所有鄰居。
        item = host ?? NSStatusBar.system.statusItem(withLength: GlyphGeometry.canvas)

        popover.behavior = .transient
        popover.animates = false
        popover.contentViewController = panel
        // 齒輪：先收起 popover（它是 .transient），再開設定視窗。
        // ⚠️ 先收再開這個順序是**推論**，沒有實機驗證；但 `.transient` 的文件
        // 說「與 popover 以外的元素互動時自動關閉」，賭它不值得。
        panel.rootView.openPreferences = { [weak self] in
            guard let self else { return }
            self.popover.performClose(nil)
            self.preferences.show(store: store)
        }

        // ⚠️ 版面切換之後 **下一跳** 重新指派 `popover.contentSize`。
        // 〔實測 2026-09-22，`--probe-panel-switch`，n=2、兩個方向〕
        // 翻版面的同一個 tick `fittingSize` 還是舊值，`main.async` 一跳之後就是新值
        // （594 ↔ 302），之後 1.5 秒都不再變 —— 所以一跳就夠，不必用計時器賭。
        // ⚠️ 同一次量測也發現 popover 的 **window 自己就跟上了**（620 ↔ 328），
        // 所以這一行不是為了畫面，是為了讓 `contentSize` 這個屬性不要過期 ——
        // `panelSize()` 的螢幕高度夾限（規矩 27）之後還要讀它。
        panel.rootView.onPanelStyleChange = { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.popover.isShown else { return }
                self.popover.contentSize = self.panelSize()
            }
        }

        // 用量段：收起 popover，開主視窗的用量頁。
        panel.rootView.openUsage = { [weak self] in
            self?.popover.performClose(nil)
            store.openMainWindow?(.usage)
        }

        // 按本機的一列：跳過去、收起 popover。
        // ⚠️ 先跳再收是**推論**：協作式轉移（`yieldActivation`）要趁自己還在前景。沒有實機驗證。
        panel.rootView.jump = SessionJump(canReach: { !store.unreachablePids.contains($0) }) { [weak self] pid in
            SessionActivator.activate(pid: pid)
            self?.popover.performClose(nil)
        }

        Self.unfreezeOnClose(of: popover, listState: listState)
        followPopover()

        item.statusButton?.target = self
        item.statusButton?.action = #selector(togglePanel)
        animator = BreathAnimator { [weak item] image in item?.statusButton?.image = image }
        render()
        checkWidthGuard()
    }

    /// 面板開、關告訴用量段；關也告訴工單進度（開在 `prepareToShow`，量尺寸之前）。
    /// 掛在通知上的理由同 `unfreezeOnClose`。
    private func followPopover() {
        let center = NotificationCenter.default
        center.addObserver(forName: NSPopover.willShowNotification, object: popover,
                           queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.panelUsage?.open() }
        }
        center.addObserver(forName: NSPopover.didCloseNotification, object: popover,
                           queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.panelUsage?.close()
                self?.panelTickets?.close()
            }
        }
    }

    /// 非 template 狀態下「黑色筆畫」要用的顏色。
    ///
    /// ⚠️ 平常有顏色之後圖示就不再是 template image，AppKit 不會再幫我們翻色。
    /// 深色選單列上畫黑色 = 圖示直接消失。所以要自己問選單列按鈕現在是什麼外觀。
    ///
    /// 問的是 `button.effectiveAppearance` 而不是 `NSApp.effectiveAppearance`：
    /// 前者才是那顆按鈕真正被畫上去的環境。
    private var inkIsDark: Bool {
        let appearance = item.statusButton?.effectiveAppearance ?? NSApp.effectiveAppearance
        return appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    func render() {
        let state = store.glyph
        let wasAlerting = lastRendered?.isAlerting ?? false
        let dark = inkIsDark

        // 排程判斷每次都要跑（它靠時間推進，不只靠狀態變化）。
        if breath.update(blockedCount: state.blockedSessions, now: Date()) {
            animator?.start(state: state)
        }
        // ⚠️ 餵**原始欄位** `finishGlow`，不是 `creatureGlow`。
        // `creatureGlow` 在有人被擋住時是 `.none`，所以警示一解除它就會走
        // `.none → .fresh` —— 那會在「你剛回答完問題」的那一拍補一次眨眼，
        // 而完成訊號的規矩是**丟掉不是排隊**。
        //
        // ⚠️ 這一行必須在下面那個「狀態沒變就跳過」的 guard **之前**，
        // 否則衰退到 `.none` 的那一拍會被擋掉，下一次完成就不會眨眼了。
        let blink = finishBlink.update(glow: state.finishGlow)
        if wasAlerting && !state.isAlerting {
            animator?.stop()          // 離開不做轉場
        }

        // ⚠️ tooltip 要在下面的 guard **之前**：「N 個回覆在等你看」不在 `GlyphState` 裡，
        // 回覆標記變了而圖示沒變的那一拍也要換字。
        let tip = Self.tooltip(state, store: store)
        if item.statusButton?.toolTip != tip { item.statusButton?.toolTip = tip }

        // 狀態沒變、外觀也沒變才可以跳過重畫。
        guard state != lastRendered || dark != lastInkWasDark else { return }
        lastRendered = state
        lastInkWasDark = dark

        // ⚠️ 要重畫了，就先把 pulse 停掉。
        //
        // 一次性動畫捕捉的是**開始時**那張圖，結束時會把它還原回去。
        // 狀態在中途改變的話，還原等於把一張舊圖蓋回來，而且要撐到下一次
        // 狀態改變為止。
        //
        // ⚠️ 這裡原本寫著「T2 的 pulse 正好在一批 agent 跑完時發，而那一刻
        // runningAgents 本來就變了」——〔算術，非觀測〕那個時序不成立：
        // 合併視窗 4 秒 > 輪詢 3 秒，所以事件要到第 N+2 拍才送出，而 render()
        // 早在 6 秒前就把那次 runningAgents 變化消化掉了。真正會撞的是
        // 動畫那 1.5 秒內**任何其他**狀態變化（下一階段的 agent 開跑、
        // 額度分級變了、freshness 翻面），而這一行擋的就是那個。
        cancelPulse()

        // 呼吸中的話，畫面由 animator 接管，不要在這裡覆蓋掉它。
        if animator?.isRunning != true {
            let ink: NSColor = dark ? .white : .black
            item.statusButton?.image = GlyphRenderer.image(for: state, ink: ink)
            // 眨一次眼。⚠️ 有人在等你的時候不眨 —— 那件事比較急，而且
            // `creatureGlow` 已經把丁香紫蓋掉了，眨了也只是整張圖暗一下。
            if blink && !state.isAlerting { blinkFinish(state, ink: ink) }
        }
    }

    /// 「眨完睜開變了個樣子」——**不是閃一下**。
    ///
    /// 換色發生在最暗的那一格，所以使用者看到的是一次眨眼，而不是一次閃爍；
    /// 動畫的終點值就是物件的靜止值。曲線與警示狀態共用同一條 `Breath`，
    /// 但只跑**一個**週期（警示是四次爆發）—— 同一種節奏代表「同一個 app 在說話」，
    /// 次數的差別代表「這件事沒那麼急」。
    private func blinkFinish(_ state: GlyphState, ink: NSColor) {
        let before = GlyphRenderer.image(for: state.with(finishGlow: .none), ink: ink)
        let after = GlyphRenderer.image(for: state, ink: ink)
        let mid = Breath.frameCount / 2
        let frames = (0..<Breath.frameCount).map { i in
            Self.dimmed(i < mid ? before : after, to: CGFloat(Breath.opacity(atFrame: i)))
        }
        play(frames: frames, settlingOn: after)
    }

    // ── 通知層要的兩件事 ───────────────────────────────────────

    /// 選單列圖示在螢幕座標裡的位置。警示浮窗錨在這裡 ——
    /// 眼睛本來就要往選單列去，就在那裡接住它。
    var screenAnchor: NSRect? {
        guard let button = item.statusButton, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    /// T2／T3 的**瞬時訊號**：一次呼吸，然後消失。
    ///
    /// 與警示狀態刻意共用 `Breath` 的曲線，但只跑**一個**週期（警示是四次爆發）。
    /// 同一種節奏代表「同一個 app 在說話」，次數的差別代表「這件事沒那麼急」。
    ///
    /// ⚠️ 跑完就 `invalidate` 並釋放整個 frame 陣列，不是暫停 ——
    /// 這個 app 在動的那幾秒之外不留任何重複性計時器。
    /// - Returns: **真的播了嗎。**
    ///
    /// ⚠️ 它會因為四個理由安靜地不播（減少動態、低耗電、警示中讓路、還在播）。
    /// 對 T2 的**失敗**那一批來說，圖示是唯一的通道（失敗刻意不出聲），
    /// 所以「沒播」等於那一則事件完全沒有留下痕跡 —— 呼叫端必須知道。
    @discardableResult
    func pulse() -> Bool {
        guard let base = item.statusButton?.image else { return false }
        return play(frames: (0..<Breath.frameCount).map { i in
            Self.dimmed(base, to: CGFloat(Breath.opacity(atFrame: i)))
        }, settlingOn: base)
    }

    /// 放一段一次性的動畫，結束停在 `final`。
    ///
    /// ⚠️ **進場一定要自己畫 frame 0。** `pulseTick()` 是先 `pulseIndex += 1`
    /// 才取圖，所以 frame 0 從來不由計時器畫出來。`pulse()` 沒事（它的 frame 0
    /// 就是當下那張圖），但眨眼的 frame 0 是「換色前」那一張 —— 少了這一行，
    /// 使用者會看到「滿色丁香 → 突然跳回舊色 → 淡下去 → 再變丁香」。
    @discardableResult
    private func play(frames: [NSImage], settlingOn final: NSImage) -> Bool {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              !ProcessInfo.processInfo.isLowPowerModeEnabled,
              animator?.isRunning != true,      // 警示中就不要插隊，那件事比較重要
              pulseTimer == nil,                // 播放中不插隊
              let first = frames.first else { return false }

        // 可變狀態放實例屬性，不放 closure 的區域變數 ——
        // Swift 6 會把跨隔離邊界的可變捕獲當成資料競爭，而它是對的。
        pulseFrames = frames
        pulseBase = final
        pulseIndex = 0
        item.statusButton?.image = first
        let t = Timer(timeInterval: 1.0 / Breath.frameRate, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pulseTick() }
        }
        t.tolerance = 0.02
        RunLoop.main.add(t, forMode: .common)
        pulseTimer = t
        return true
    }

    private func pulseTick() {
        pulseIndex += 1
        guard pulseIndex < Breath.frameCount, pulseIndex < pulseFrames.count else {
            // 回到原圖才收工 —— 動畫的終點值就是物件的靜止值。
            let base = pulseBase
            cancelPulse()
            item.statusButton?.image = base
            return
        }
        item.statusButton?.image = pulseFrames[pulseIndex]
    }

    /// 停掉 pulse 並釋放 frame，**不還原圖片** —— 呼叫端自己決定要畫什麼。
    private func cancelPulse() {
        pulseTimer?.invalidate()
        pulseTimer = nil
        pulseFrames = []
        pulseBase = nil
        pulseIndex = 0
    }

    /// 整張圖降透明度。刻意用 `draw(in:from:operation:fraction:)` ——
    /// ⚠️ **這裡不可以出現任何仿射變換 API**，見
    /// `~/.claude/retrospectives/2026-09-18_quotamonster_silcombine-crash.md`。
    private static func dimmed(_ image: NSImage, to fraction: CGFloat) -> NSImage {
        let out = NSImage(size: image.size)
        out.lockFocus()
        image.draw(in: NSRect(origin: .zero, size: image.size),
                   from: .zero, operation: .sourceOver, fraction: fraction)
        out.unlockFocus()
        out.isTemplate = image.isTemplate
        return out
    }

    /// Stage 0 實測：60pt 的項目會被靜默推到 y = -33（螢幕外），
    /// `isVisible` 仍然回 true，沒有錯誤也沒有 callback。
    /// 22pt 目前安全，但選單列愈擠愈可能中招 —— 中了要明講，否則會被當成 crash。
    private func checkWidthGuard() {
        guard let y = item.statusButton?.window?.frame.origin.y, y < 0 else { return }
        NSLog("QuotaMonster: 圖示被選單列空間擠掉了（window.origin.y = \(y)）。"
              + "請關掉一些選單列 app，或使用 Ice/Bartender 之類的工具整理。")
    }

    /// 字在 Core（`GlyphTooltip`）。這裡只把 store 的列交過去。
    /// `static`：測試不建狀態列項目就能問它。不走 `sessionListItems`，那一支會讀標題。
    static func tooltip(_ state: GlyphState, store: DataStore) -> String {
        let replies = GlyphTooltip.replies(store.countedRows)
        guard let accounts = store.accountBoard?.accounts, accounts.count > 1 else {
            return GlyphTooltip.text(state, replies: replies)
        }
        // 兩個以上帳號：每個一行，session 的那幾段自己一行。
        let activity = GlyphState(fiveHourRemaining: nil, sevenDayRemaining: nil,
                                  runningAgents: state.runningAgents,
                                  blockedSessions: state.blockedSessions,
                                  exhausted: false, freshness: .live)
        return (accounts.map(accountLine) + [GlyphTooltip.text(activity, replies: replies)])
            .joined(separator: "\n")
    }

    /// 一個帳號一行：「名稱：5 小時剩 x% · 7 天剩 y%」。缺的畫「—」，不是 0。
    private static func accountLine(_ account: AccountUsage) -> String {
        let numbered = account.drawnRows.filter { $0.percent != nil }
        guard !numbered.isEmpty else {
            let why = account.failure.map(AccountUsageCaption.text(for:)) ?? "沒有讀數"
            return "\(account.name)：\(why)"
        }
        let allExpired = numbered.allSatisfy { $0.freshness == .expired }
        let parts = account.drawnRows.map { row -> String in
            let label: String
            switch row.kind {
            case .fiveHour:          label = "5 小時"
            case .sevenDay:          label = "7 天"
            case .scoped(let name):  label = (name ?? "分模型") + " "
            case .unknown(let kind): label = kind + " "
            }
            guard let percent = row.percent else {
                return "\(label.trimmingCharacters(in: .whitespaces)) —"
            }
            let old = !allExpired && row.freshness == .expired ? "（已過期）" : ""
            return "\(label)剩 \(max(0, 100 - percent))%\(old)"
        }
        return "\(account.name)：\(parts.joined(separator: " · "))"
            + (allExpired ? "（讀數已過期）" : "")
    }

    // ── 只給 `--probe-panel-clamp` ──────────────────────────────
    // 探針走的是**跟點圖示同一條**展開路徑，量到的才是使用者會看到的那個框，
    // 不是探針自己另外組的一份（規矩 28）。

    func toggleForProbe() { togglePanel() }

    var probePopover: NSPopover { popover }
    var probeHosting: NSHostingController<PanelView> { panel }
    var probeScreen: NSScreen? { currentScreen }
    /// 只給測試：拿出貨的那一份清單狀態走展開路徑。
    var probeListState: PanelListState { listState }

    @objc private func togglePanel() {
        guard let button = item.statusButton else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            // 螢幕可能換了（外接螢幕），所以每次展開都重算上限（`fit`）。
            popover.contentSize = Self.prepareToShow(store: store, listState: listState,
                                                     panel: panel,
                                                     visibleHeight: currentScreen?.visibleFrame.height)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    /// 展開前的那一段：重讀 → 凍住分區 → 量尺寸。不需要 `NSStatusItem`，所以測得到。
    ///
    /// ⚠️ 在量尺寸**之前**凍住：哪一列在哪一區，到面板關掉為止都不動。
    static func prepareToShow(store: DataStore, listState: PanelListState,
                              panel: NSHostingController<PanelView>,
                              visibleHeight: CGFloat?) -> NSSize {
        store.refresh()
        // 進度那一行佔高度：要在量之前填好。
        listState.tickets?.open()
        listState.open(with: store.sessionListItems, in: store)
        return fit(panel, visibleHeight: visibleHeight)
    }

    /// 關掉面板就解凍。⚠️ 掛在通知上而不是 `togglePanel` 的關閉分支：
    /// `.transient` 的 popover 點外面自己關掉時，不會經過那裡。
    @discardableResult
    static func unfreezeOnClose(of popover: NSPopover,
                                listState: PanelListState) -> any NSObjectProtocol {
        NotificationCenter.default.addObserver(
            forName: NSPopover.didCloseNotification, object: popover, queue: .main
        ) { [listState] _ in
            MainActor.assumeIsolated { listState.close() }
        }
    }

    /// ⚠️ **展開之前一定要自己算尺寸並指派給 `popover.contentSize`。**
    ///
    /// 不指派的話 `NSPopover` 會一直用它 320×320 的預設值，而且 SwiftUI 不會把它改過來
    /// （實測等 1.5 秒後 `contentSize` 仍然是 320×320）。後果有兩個，而且都看得出來：
    ///   1. 面板被壓扁 —— 內容只剩 345pt 高，session 清單被擠掉
    ///   2. **面板往上長進選單列** —— 實測 popover 視窗頂緣落在 y = 953，
    ///      而選單列底緣是 y = 923，整整重疊 30pt
    ///
    /// 指派之後頂緣回到 y = 928：只剩箭頭尖端指向選單列項目（本來就該這樣），
    /// 圓角本體離選單列底緣還有約 8pt。
    ///
    /// 量測方式見 `QuotaMonsterApp --probe-popover`。
    ///
    /// ⚠️ contentSize 的夾限**單獨擋不住**面板超出螢幕：〔實測 2026-10-19，`--probe-panel-clamp`〕
    /// contentSize 夾到 899，視窗照樣被 SwiftUI 的最小高度撐到 1668。真正的上限在
    /// `PanelView.maxHeight`（`fit` 先指派），contentSize 的夾限留著當第二道保險，
    /// 而且兩邊用同一個 `PanelFit.cap`，不會漂開。
    private func panelSize() -> NSSize {
        Self.fit(panel, visibleHeight: currentScreen?.visibleFrame.height)
    }

    /// 把上限交給版面，再量 —— `panelSize()` 的本體，抽出來是為了讓測試走得到
    /// （`PanelHeightCapTests.fitAssignsTheCapBeforeMeasuring`；建 `StatusItemController`
    /// 會真的在選單列放一個圖示）。
    ///
    /// ⚠️ 上限要在量 `fittingSize` **之前**交給 `PanelView.maxHeight` —— 夾 contentSize
    /// 擋不住視窗，見 `PanelFit` 的檔頭。這一行是整個修法的入口，拿掉它測試會紅。
    /// `visibleHeight` 是 nil（不知道螢幕多高）時不夾，不是夾到 0。
    static func fit(_ panel: NSHostingController<PanelView>, visibleHeight: CGFloat?) -> NSSize {
        let cap = PanelFit.cap(visibleHeight: visibleHeight)
        if panel.rootView.maxHeight != cap { panel.rootView.maxHeight = cap }
        var size = panel.view.fittingSize
        size.height = PanelFit.height(natural: size.height, cap: cap)
        return size
    }

    private var currentScreen: NSScreen? { item.statusButton?.window?.screen ?? NSScreen.main }
}
