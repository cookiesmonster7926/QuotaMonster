import Foundation
import Observation
import QuotaMonsterCore

/// 應用程式的單一資料來源。
///
/// **零 token。** 本機 session 全部是讀既有的檔案（例外都可以關掉：有沒有新版問 GitHub，
/// 見 `ReleaseChecker`；遠端機器的 session 執行 herdr，見 `RemoteMonitor`，預設關；
/// 使用者勾了的電腦經 `rex -S` 連過去問，見 `RexHostsMonitor`，沒勾的一次都不連；
/// 裝了 Rex 就定時用唯讀腳本問本機的 Rex，見 `RexMonitor`，預設開、不連網；
/// 每 5 分鐘替每個帳號執行一次 `claude` 的 `/usage`，見 `UsageReportMonitor`，預設開、
/// 由 `claude` 連到 Anthropic）。session 來自 `~/.claude/sessions/`，agent 樹來自
/// `~/.claude/projects/<slug>/<sessionId>/subagents/`。
///
/// 額度每個帳號一份（`AccountBoard`），來源：
///   1. 官方 `/usage` 報表 —— 唯一有分模型列的地方
///   2. statusline tee 的快取 —— 跟著 API 回應走，秒級，而且是**唯一**
///      拿得到每個 session 的 context 壓力的地方。歸給寫它的那個 session 的帳號
///   3. `~/.claude.json` 的 `cachedUsageUtilization` —— 不會自己更新，不能指望
///
/// 整份取一邊，**不做欄位層級的合併**（理由見 `UsageSourceSelector`、`AccountUsage`）。
@MainActor
@Observable
final class DataStore {

    /// 預設帳號（`AccountBoard.historyAccount`）的兩個總量窗口。
    private(set) var usage: UsageSnapshot?
    /// 這筆 `usage` 是從哪裡來的。UI 要據此說明它為什麼新、或為什麼舊。nil 也包括「來自報表」。
    private(set) var usageSource: UsageSource?
    /// sessionId → 該 session 最後一次 statusLine payload。context 壓力從這裡來。
    private(set) var statusLine: [String: StatusLinePayload] = [:]
    /// 分模型的 7 天用量，**連同它自己的擷取時間**。
    ///
    /// 這份讀自 `~/.claude.json`（面板平常用的是 `accountBoard` 裡報表的分模型列），
    /// 所以它的新鮮度與上面那個 `usage` 是分開的 —— 畫它時一定要標出年齡。
    private(set) var scoped: ScopedBreakdown?
    /// 每個帳號各自的額度。nil ＝ 還沒算過第一拍。
    private(set) var accountBoard: AccountBoard?
    /// sessionId → `AccountUsage.id`。判不出帳號的不在裡面 —— 畫面上就不標，不猜。
    private(set) var sessionAccounts: [String: String] = [:]
    /// 快取目錄裡總共讀到幾份 payload（含沒有 session_id 的 _unkeyed）。
    ///
    /// UI 需要這個數字才分得出兩種完全不同的狀況：**沒裝 tee**，
    /// 以及**tee 有在寫、但那些 payload 剛好都沒有帶額度窗口**
    /// （例如 session 還沒發出第一個 API 呼叫）。少了它，面板會在 tee 明明
    /// 一秒前才寫過檔的時候說「沒裝 statusline tee」。
    private(set) var statusLinePayloadCount = 0
    /// 本機**要列出來、計數、通知**的 session。這台 Mac 沒勾時是空的。
    private(set) var sessions: [LiveSession] = []
    /// 註冊表裡全部活著的本機 session。帳號歸屬與來源判定看這一份 —— 不受「這台有沒有勾」影響。
    @ObservationIgnored private var localSessions: [LiveSession] = []
    private(set) var trees: [String: AgentTree] = [:]      // sessionId → tree
    /// sessionId → 從哪裡開的，以及（在 Rex 裡的話）pane 的狀態與 id。
    /// ⚠️ 面板只拿它畫來源標。BUSY／IDLE／等待只看註冊表，回覆標記只看 transcript
    /// （理由見 `TurnHeadline.shown`）；pane 狀態目前只有 `--dump` 印得出來。
    private(set) var placements: [String: SessionPlacement] = [:]
    /// 「跳過去」叫不到任何 app 的行程。面板上這些列按不了。
    private(set) var unreachablePids: Set<Int32> = []
    /// sessionId → 最後一則回覆的標記（`ReplyHeadline`），只看 transcript。
    /// ⚠️ 忙碌中的也在裡面 —— 畫不畫由 `TurnHeadline.shown` 決定。
    private(set) var headlines: [String: TurnHeadline] = [:]
    /// sessionId → 它剛剛講完的那一輪。見 `SessionFinish`。
    private(set) var finishes: [String: SessionFinish] = [:]
    private(set) var lastRefresh = Date.distantPast
    /// 使用者調過的那幾格。沒調過的欄位是 nil，見 `Preferences`。
    private(set) var preferences = Preferences.empty

    /// 額度分級的邊界 —— 解析一次，三個消費者（圖示、面板、T3）共用。
    ///
    /// ⚠️ 這個 computed property 是規矩 2 在這個功能上的執行手段：
    /// `?? .standard` 只出現在這裡一次，所有消費者都經過它。
    var quotaThresholds: QuotaThresholds {
        guard let c = preferences.quotaCritical, let t = preferences.quotaTight else {
            return .standard
        }
        return QuotaThresholds(critical: c, tight: t)
    }

    /// ctx 壓力的黃／紅門檻 —— 與 `quotaThresholds` 同一個做法：解析一次，消費者共用。
    /// 解析規則（兩格各自 `?? 預設`）在 Core 的 `ContextThresholds.init(_:)`。
    var contextThresholds: ContextThresholds { ContextThresholds(preferences) }

    var runningAgents: Int { trees.values.reduce(0) { $0 + $1.runningAgentCount } }
    var summary: SessionSummary { SessionSummary(sessions) }
    var glyph: GlyphState {
        // 圖示畫兩條弧最緊的帳號；`usage` 是預設帳號的。只有一個帳號時兩者是同一份。
        glyph(for: accountBoard.map { $0.iconAccount.snapshot } ?? usage)
    }

    private let home: URL

    /// 打開主視窗的某一頁。app 啟動時接上（見 `MainShell`）；診斷指令與測試建的沒有。
    @ObservationIgnored var openMainWindow: (@MainActor (MainTab) -> Void)?

    /// - Parameter home: 家目錄。測試會傳一個假的進來；正式路徑一律用預設值。
    ///
    /// ⚠️ **偏好在這裡就讀完。** 原本讀在 `start()` 裡，於是三個不走 `start()`
    /// 的建立點（`RenderPanel`、`RenderPreferences`、`ProbePopover`）全部看不到
    /// 使用者的設定 —— 而那三個正是**用來驗證設定長什麼樣**的診斷。
    /// 在那三處各補一行只是把同一個洞留給第四個建立點；讀在 init
    /// 才能讓「建得出 DataStore 就一定有偏好」是結構上的事。
    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
        self.updates = ReleaseChecker(home: home)
        self.registry = SessionRegistryReader(home: home)
        loadPreferences()
        loadPins()
    }

    // ── 釘選 ───────────────────────────────────────────────────

    /// 釘選與先放著，唯一的一份。
    private(set) var pinBoard = PinBoard()
    /// 最近一拍註冊表讀不讀得到。讀不到（含還沒讀過）是「不知道」，不是「沒有 session」。
    private(set) var registryReadable = false
    /// 最近一拍註冊表檔是空的或解不開、所以不知道還在不在的那幾個釘選。
    private(set) var unreadablePins: Set<String> = []
    /// 每一拍的對應要不要寫檔。⚠️ 只有 `start()` 打開：`--render-panel`、探針、量測也走
    /// `refresh()`，不可以改使用者的檔。
    @ObservationIgnored var savesReconciledPins = false
    /// sessionId → 設定目錄。不知道的不在裡面。
    @ObservationIgnored private(set) var sessionConfigDirs: [String: String] = [:]
    @ObservationIgnored private var unreadableRegistry: Set<Int32> = []

    private var pinsFile: URL { PinStore.defaultURL(home: home) }

    /// `pins.json` 在、卻讀不到的期間按過的動作；nil ＝ 沒有這回事。
    /// ⚠️ 非 nil 時不可以存檔：畫面上那一份不是存下來的那一份。
    @ObservationIgnored private var heldPinActions: [HeldPinAction]?
    /// `process` 只有取消有：按的當下從畫面上查到的，重放時編號可能對不到。
    private typealias HeldPinAction = (action: PinAction, process: ProcessIdentity?)

    /// 上一次沒存進去，每拍重存到成功。記憶體那份是完整的，整份存就好。
    /// ⚠️ 只由 `savePins` 改，而它只在讀到內容之後才被呼叫。
    @ObservationIgnored private var hasUnsavedPins = false

    private func savePins() {
        hasUnsavedPins = !PinStore.save(pinBoard, to: pinsFile)
    }

    private func apply(_ action: PinAction, process: ProcessIdentity?,
                       to board: inout PinBoard) -> PinRefusal? {
        guard case .unpin(let id) = action else { return board.perform(action) }
        board.unpin(id, process: process, live: Set(localSessions.map(\.session.sessionId)))
        return nil
    }

    /// 讀不到就之後每拍再試；讀到了，把期間按過的套在讀到的那份上。
    private func loadPins() {
        let stored = PinStore.load(pinsFile)
        if stored == .unreadable {
            heldPinActions = heldPinActions ?? []
            return
        }
        var board = stored.board
        let held = heldPinActions ?? []
        for item in held { _ = apply(item.action, process: item.process, to: &board) }
        heldPinActions = nil
        pinBoard = board
        if !held.isEmpty { savePins() }
    }

    /// 按圖釘、取消、先放著。立刻改、立刻存；存不進去畫面照樣是按了的樣子，之後補存。
    func perform(_ action: PinAction) -> PinRefusal? {
        // 要在重讀之前查：讀回來的那份可能還是 `/clear` 之前的編號。
        var process: ProcessIdentity?
        if case .unpin(let id) = action {
            process = pinBoard.pins.first { $0.sessionId == id }?.process
        }
        if heldPinActions != nil { loadPins() }
        var next = pinBoard
        let refusal = apply(action, process: process, to: &next)
        guard next != pinBoard else { return refusal }
        // 取消的是這段期間釘的：那一次釘也丟掉。`/clear` 之後編號換了，重放時取消不到它。
        if let process {
            heldPinActions?.removeAll {
                if case .pin(let session) = $0.action { session.process == process } else { false }
            }
        }
        pinBoard = next
        if heldPinActions == nil {
            savePins()
        } else {
            heldPinActions?.append((action, process))
        }
        return refusal
    }

    /// 本機的列，還沒套釘選。閒置多久不算（數數字用不到）。
    private var sessionSummaries: [PanelRowSummary] {
        sessions.map { s in
            PanelRowSummary(s, finish: finishes[s.session.sessionId],
                            headline: headlines[s.session.sessionId], idleSeconds: nil)
        }
    }

    /// 面板以外數「等你／可以看」用的本機列：套過釘選與先放著。
    var countedRows: [PanelRowSummary] { pinBoard.apply(to: sessionSummaries) }

    /// 一拍一次：釘選跟著行程走、失效的「先放著」丟掉。有變才寫檔。
    private func reconcilePins() {
        if heldPinActions != nil { loadPins() }
        // 要在下一行之前：取消掉最後一個之後，那一份是空的，也得存進去。
        if hasUnsavedPins { savePins() }
        guard !pinBoard.pins.isEmpty || !pinBoard.setAside.isEmpty else { return }
        let shown = Set(sessions.map(\.session.sessionId))
        let live: [PinnedSession]? = registryReadable ? localSessions.map { s in
            let id = s.session.sessionId
            let process = ProcessIdentity(pid: s.session.pid, startedAt: s.session.startedAt)
            // 名字要讀 transcript，而 `displayName` 為了同名接序號會算整批的：一個釘選都
            // 對不到時就不叫它。佔位名不算標題，傳空的沿用存下來的。
            let named = shown.contains(id)
                && pinBoard.pins.contains { $0.sessionId == id || $0.process == process }
                && sourcedTitle(for: s.session) != nil
            return PinnedSession(s, title: named ? displayName(for: s.session) : "",
                                 configDir: sessionConfigDirs[id])
        } : nil
        var next = pinBoard
        if next.reconcile(sessions: live, rows: sessionSummaries) {
            pinBoard = next
            if savesReconciledPins, heldPinActions == nil { savePins() }
        }
        let alive = Set(localSessions.map(\.session.sessionId))
        let unsure = Set(pinBoard.pins
            .filter { pin in
                pin.process.map { unreadableRegistry.contains($0.pid) } == true
                    && !alive.contains(pin.sessionId)
            }
            .map(\.sessionId))
        if unsure != unreadablePins { unreadablePins = unsure }
    }
    private let usageReader = ClaudeJSONUsageReader()
    private let statusLineReader = StatusLineCacheReader()
    /// 跨拍記住每個 session 的讀數。只活在記憶體裡，重開就從頭看起。
    @ObservationIgnored private var witness = ReadingWitness()
    private let pruner = StatusLineCachePruner()
    private let history = UsageHistory()

    /// 「那一天沒用量」與「那一天我們沒在看」分得開，靠的是它。
    /// ⚠️ 刻意寫在**另一個檔案**，`usage-history.jsonl` 的語意一個字都不動 ——
    /// 理由（以及這一步為什麼曾經被擱置）見 `WatchLog` 的檔頭。
    private let watchLog = WatchLog()
    private var lastWatchMark: Date?
    private let registry: SessionRegistryReader
    /// 通知的決策層。`var` 因為 `update` 是 mutating。
    private var notifier = NotificationEngine()
    /// 送出去的那一端。App 層注入，Core 完全不知道它存在。
    private var presenter: NotificationPresenting?
    @ObservationIgnored private(set) var resolver = SessionLocator()
    private let treeBuilder = AgentTreeBuilder()
    /// 母 transcript 的增量游標 + 累積的事實，加上「這一拍要留哪些」（`TranscriptLedger`）。
    ///
    /// ⚠️ **只活在行程記憶體裡，不落地。** 「讀到哪裡了」是一個**抑制方向**的
    /// 觀測值（offset 之前的記錄不會再被讀到），而規矩 20 說可以寫到磁碟的
    /// 只有 `mutedUntil` —— 使用者直接下的指令。這個 repo 已經因為存了
    /// 「已通知過的 episode」而整個撤銷過一次（第三節第 18 條）。
    ///
    /// 代價：app 每次啟動要把每個活著的 session 的 transcript 重掃一次。
    /// 〔實測〕那是 `--bench-refresh` 的「第一拍」，之後每拍接近零。
    private var transcripts = TranscriptLedger()
    /// workflow 的 `journal.jsonl` 的增量游標 + 累積的事實。
    ///
    /// 與 `transcripts` 同一套機器、同一條「只活在行程記憶體裡」的理由。
    /// ⚠️ 名單不是這裡決定的：journal 要不要讀，是 `AgentTreeBuilder` 在新鮮度閘
    /// **之後**才決定的（死掉的 workflow 一個 byte 都不讀），所以清理用 `sweep()`
    /// ——「這一拍沒有人問過的就放掉」——而不是 `keep(only:)`。
    private var journals = WorkflowJournalWatcher()
    private let completionReader = TurnCompletionReader()
    /// 沉澱窗狀態機。I/O 兩支注入、回合起點當資料傳進去，所以它本身是純的、測得到。
    @ObservationIgnored private lazy var completionTracker = CompletionTracker(
        readTail: { [r = completionReader] in r.read($0) },
        modifiedAt: { [r = completionReader] in r.modifiedAt($0) })
    /// sessionId → transcript。
    ///
    /// 找到過就一直沿用到 session 死掉，不再問 `resolver`。
    private var transcriptPaths: [String: URL] = [:]

    /// 這一列該顯示的名字。
    ///
    /// 註冊表的 `name` 在 `nameSource == "derived"` 時是 Claude Code 從 cwd 湊的
    /// 佔位名（`rl-1b`、`usage-ff`）——**使用者從來沒有看過它**。
    /// 他真正看到的（VS Code 分頁上的 `0922作業`、終端機的 `修t2`）在 transcript 裡。
    ///
    /// ⚠️ 還要處理**同名**：〔實測 2026-09-22〕5 個存活 session 裡 4 個同名
    /// （fork／resume 沿用同一個 `aiTitle`）。判準全部在 `SessionTitle`（Core）。
    func displayName(for session: ClaudeSession) -> String {
        resolvedNames[session.sessionId] ?? rawTitle(for: session)
    }

    /// 這一輪所有存活 session 的顯示名，同名的已經接上唯一鍵。
    /// ⚠️ 必須一次算完整批 —— 「同名」是**整批**的性質，一個一個算看不出來。
    private var resolvedNames: [String: String] {
        SessionTitle.disambiguate(sessions.map {
            SessionTitle.Titled(id: $0.session.sessionId,
                                title: rawTitle(for: $0.session),
                                uniqueKey: $0.session.name)
        })
    }

    private func rawTitle(for session: ClaudeSession) -> String {
        sourcedTitle(for: session) ?? session.name ?? String(session.sessionId.prefix(8))
    }

    /// 有來歷的名字：使用者取的，或紀錄檔裡的標題。nil ＝ 只剩佔位名與編號可用。
    private func sourcedTitle(for session: ClaudeSession) -> String? {
        SessionTitle.isPlaceholder(session.nameSource)
            ? cachedTitle(for: session.sessionId) : session.name
    }

    private func cachedTitle(for sessionId: String) -> String? {
        let now = clock()
        if let hit = titles[sessionId],
           now.timeIntervalSince(hit.at) < SessionTitle.refreshInterval {
            return hit.title
        }
        // 優先用 transcriptPaths 這個既有的快取。
        //
        // ⚠️ **但不可以只靠它。** 它是在 `if detectsCompletions` 裡面被填的，
        // 而那個旗標只有真的 `start()` 之後才是 true ——`--render-panel` 這條路
        // 不會走到，於是診斷會畫出一張名字與真實面板**不一樣**的圖（規矩 28）。
        // 快取沒有就自己解析一次，結果（含 nil）快取 60 秒，不會反覆列舉。
        let url = transcriptPaths[sessionId] ?? {
            let u = resolver.transcript(
                sessionId: sessionId,
                projectsRoot: home.appendingPathComponent(".claude/projects", isDirectory: true))
            if let u { transcriptPaths[sessionId] = u }
            return u
        }()
        let title = url.flatMap { SessionTitle.aiTitle(inTranscript: $0) }
        titles[sessionId] = (title, now)
        return title
    }

    /// sessionId → （顯示名, 什麼時候撈的）。
    ///
    /// ⚠️ 只有 `nameSource == "derived"` 的 session 會進來（見 `SessionTitle`），
    /// 而且每 `SessionTitle.refreshInterval` 秒才重撈一次。
    private var titles: [String: (title: String?, at: Date)] = [:]
    private var timer: Timer?
    private var lastPrune = Date.distantPast
    /// 歷史檔自己的清理節奏，與 statusline 快取分開。理由見 `UsageHistory.pruneInterval`。
    private var lastHistoryPrune = Date.distantPast
    /// 最後一次寫進時間序列的取樣點。留在記憶體裡，才不必每 3 秒讀一次整個歷史檔。
    /// 開機時由 `start()` 從檔案讀回來，否則每次重啟都會再寫一筆一樣的。
    private var lastRecorded: UsageSample?
    /// 最近 24 小時的取樣點，給燒量估計用。
    ///
    /// ⚠️ **在 `refresh()` 裡種，不是在 `start()`。** `RenderPanel` 只建 DataStore
    /// 然後呼叫 `refresh()`，從來不呼叫 `start()` —— 種在 start 裡的話，
    /// 診斷指令畫出來的面板永遠沒有箭頭，而那正是要用它檢查的東西。
    private(set) var recentSamples: [UsageSample] = []

    /// 每日長條圖要的那一份。
    ///
    /// ⚠️ **不可以把 `sampleWindow` 從 24 小時放大到 7 天** —— 那個常數餵的是
    /// `UsageBurn` 的分段迴歸，放大它會靜靜地改掉燒量速率看到的東西。
    /// 這裡另外留一份，多留一天當緩衝（窗口邊界附近要取得到「邊界當下的值」）。
    private(set) var weekSamples: [UsageSample] = []
    static let weekWindow: TimeInterval = 8 * 86400

    /// 心跳與開機標記。`DailyUsage` 靠它分辨「那天沒用」與「那天我們沒在看」。
    /// ⚠️ 開機時讀一次，之後只追加我們自己寫出去的那些 —— 這個檔案只有我們在寫。
    private(set) var watchMarks: [WatchLog.Mark] = []
    private var samplesSeeded = false
    /// 只有真的在跑的 app 會寫時間序列。
    ///
    /// `--dump` / `--render-panel` 這些診斷指令也會建 DataStore 並呼叫 refresh()，
    /// 讓它們寫檔的話，光是跑幾次診斷就會在歷史裡塞進一堆重複的點。
    private var recordsHistory = false
    /// 通知也一樣只有真的在跑的 app 會發。
    ///
    /// `refresh()` 有六個呼叫點，包括 `--dump` 與 `--render-panel` ——
    /// 不擋的話，跑一次診斷指令就會浮出一排警示視窗。
    private var deliversNotifications = false
    /// 完成偵測也一樣只有真的在跑的 app 會做。
    ///
    /// 與 `recordsHistory` / `deliversNotifications` 同一條規矩：`refresh()` 有六個
    /// 呼叫點，包括 `--dump` 與 `--render-panel`。不擋的話，跑一次診斷指令就會
    /// 讀一輪 transcript 尾端，而那正是這個設計最想避免的成本。
    private var detectsCompletions = false

    /// 完成偵測那一段在最近一拍看了什麼。nil ＝ 這個 `DataStore` 沒跑過那一段。
    struct CompletionScan {
        /// 找得到 transcript、交給沉澱窗的 session 數。
        let transcripts: Int
        /// 其中要在那一段自己補讀的 transcript（建樹那一段沒讀到的）。
        let backfilled: [URL]
    }
    @ObservationIgnored private(set) var completionScan: CompletionScan?

    /// 只給 `--bench-refresh --with-completions` 用：**只**打開完成偵測。
    ///
    /// ⚠️ 不可以改成呼叫 `start()`：那會連通知、時間序列、更新檢查、遠端一起打開。
    /// 打開完成偵測本身碰不到它們 —— 通知在 `deliversNotifications` 後面、
    /// `presenter` 只有 `AppController` 會接、`notify-state.json` 只有 `setMute` 會寫；
    /// 完成偵測的結果只放進記憶體裡的 `finishes`。
    func enableCompletionDetectionForBench() { detectsCompletions = true }

    /// tee 寫出來的快取目錄。路徑常數在 Core，與 shell wrapper 有測試對帳。
    private var statusLineCache: URL { StatusLineCacheReader.defaultDirectory(home: home) }
    private var historyFile: URL { UsageHistory.defaultURL(home: home) }
    private var watchLogFile: URL { WatchLog.defaultURL(home: home) }

    /// 面板要印給使用者照做的那一行安裝指令。
    ///
    /// ⚠️〔code review 2026-09-22〕這裡原本寫死 repo 相對路徑
    /// `bash scripts/install_statusline_tee.sh --apply`，而**下載 DMG 的人沒有 repo** ——
    /// 新使用者唯一會看到的指引因此不可執行。`make_app.sh` 現在把 `scripts/`
    /// 打進 `Contents/Resources/`，這裡解析出絕對路徑。
    ///
    /// ⚠️ 純 CLI binary（`--render-panel` 那條路）沒有 bundle，
    /// 那時退回 repo 相對路徑 —— 在那個情境下它是對的。
    var installCommand: String {
        if let url = Bundle.main.resourceURL?
            .appendingPathComponent("scripts/install_statusline_tee.sh"),
           FileManager.default.isReadableFile(atPath: url.path) {
            // 路徑含空白（~/Applications/QuotaMonster.app 不會，但使用者可能改名），
            // 所以一定要引號。
            return "bash \"\(url.path)\" --apply"
        }
        return "bash scripts/install_statusline_tee.sh --apply"
    }

    /// 額度區塊底下要畫哪一種圖。判準與「為什麼這一格可以是旋鈕」見 `ChartStyle`。
    var chartStyle: ChartStyle { preferences.chartStyle ?? .standard }

    /// 下拉面板畫哪一種版面。
    var panelStyle: PanelStyle { preferences.panelStyle ?? .standard }

    // ── 有沒有新版 ─────────────────────────────────────────────

    /// ⚠️ app 自己的程式碼裡唯一會連網的東西。見 `ReleaseChecker` 的檔頭。
    /// 另外額度報表會執行 `claude`，由它連到 Anthropic（`usageReportOn`，預設開）。
    @ObservationIgnored private let updates: ReleaseChecker
    @ObservationIgnored private var updateTimer: Timer?
    /// 面板上那一行（nil ＝ 不說話）。Observable 要看得到它變，所以另外存一份。
    private(set) var updateCaption: String?
    private(set) var updateURL: String?

    /// 要不要去問。**預設開**，但關得掉 —— 關掉之後 app 自己的程式碼一個網路呼叫都不會發出。
    var checksForUpdates: Bool { preferences.checksForUpdates ?? true }

    func setChecksForUpdates(_ on: Bool) {
        var p = preferences
        p.checksForUpdates = on
        setPreferences(p)
        if on { checkForUpdatesIfDue() } else { updateCaption = nil; updateURL = nil }
    }

    /// 這個 app 自己的版本。
    ///
    /// ⚠️ **不是 .app bundle 的時候回 nil，於是整條檢查都不會跑。**
    /// 診斷指令（`--dump` / `--render-panel`…）就是那種情況 ——
    /// 一個診斷工具不該因為被跑了一次就送出網路請求。
    var currentVersion: ReleaseVersion? {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)
            .flatMap(ReleaseVersion.init)
    }

    /// ⚠️ **刻意不在 `refresh()` 裡。** 那個迴圈每 3 秒跑一次、穩態 62.8 毫秒
    /// （規矩 47），而網路請求的延遲是它的幾百倍而且會失敗。
    /// 這裡自己用一個 15 分鐘的計時器去問 `UpdateCheck.shouldCheck`
    /// （真正的節奏是小時級；計時器密一點只是為了讓睡醒之後很快補上）。
    private func startUpdateChecks() {
        checkForUpdatesIfDue()
        updateTimer?.invalidate()
        updateTimer = Timer.scheduledTimer(withTimeInterval: 900, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkForUpdatesIfDue() }
        }
    }

    /// 塞一個**合成**的更新提示，只給 `--render-panel --demo-update` 用。
    /// ⚠️ 合成的，不是真的 —— 診斷端會把這件事印出來（規矩 28）。
    func seedSyntheticUpdate(_ status: UpdateStatus) {
        updateCaption = UpdateCaption.text(status, lastSuccess: Date(), now: Date())
        if case .available(_, let url) = status { updateURL = url } else { updateURL = nil }
    }

    /// 塞一筆**合成**的額度讀數，只給 `--render-panel --demo-quota` 用。
    /// 歷史取樣一起清掉 —— 這台機器真的取樣點不可以畫在合成的數字底下。
    /// ⚠️ 合成的，不是真的 —— 診斷端會把這件事印出來（規矩 28）。
    func seedSyntheticUsage(_ snapshot: UsageSnapshot) {
        usage = snapshot
        usageSource = .statusLine
        statusLinePayloadCount = 1
        recentSamples = []
        weekSamples = []
        watchMarks = []
        // 這台機器真的帳號資料不可以蓋在合成的數字上。
        accountBoard = nil
        sessionAccounts = [:]
    }

    /// 合成的多帳號額度，只給離屏渲染與接線測試用。之後的 `refresh()` 不會蓋掉它。
    func seedSyntheticAccounts(_ board: AccountBoard, sessionAccounts: [String: String]) {
        syntheticAccounts = true
        accountBoard = board
        self.sessionAccounts = sessionAccounts
        followHistoryAccount(board)
    }

    /// 只給 `--render-panel --with-usage-report` 用：建構點與 app 同一個，每個帳號問一次
    /// 再重算。不啟動監視器，所以沒有下一次；沒 `start()` 的 DataStore 不寫歷史。
    func readUsageReportsOnce() {
        guard let monitor = makeUsageReportMonitor(home) as? UsageReportMonitor else { return }
        reports = monitor.readOnce()
        refresh()
    }

    /// 合成的 session 與 agent 樹，只給 `--probe-panel-clamp` 用（造出「內容比螢幕高」）。
    ///
    /// ⚠️ 不是只塞一次：popover 展開時 `PanelView.task` 會呼叫 `refresh()`，
    /// 那一拍會把 session 換回註冊表讀到的。所以 `refresh()` 看到它就用它，
    /// 不讀註冊表、也不建樹 —— session 清單不會一半真一半假。
    /// ⚠️ 只有 session 與 agent 樹是合成的：這個分支在讀完額度、歷史**之後**才 return，
    /// 所以額度區、新鮮度說明、每日長條仍是這台機器當下的資料。
    /// 診斷端要把「這是合成的」印出來（規矩 28）。
    @ObservationIgnored private var syntheticSessions: (sessions: [LiveSession],
                                                        trees: [String: AgentTree])?
    func seedSyntheticSessions(_ sessions: [LiveSession], trees: [String: AgentTree]) {
        syntheticSessions = (sessions, trees)
        localSessions = sessions
        self.sessions = sessions
        self.trees = trees
        registryReadable = true
    }

    /// 合成一個「已經三天問不到」。同上，只給診斷用。
    func seedSyntheticOutage() {
        updateCaption = UpdateCaption.text(.unknown(.offline),
                                           lastSuccess: Date().addingTimeInterval(-10 * 86400),
                                           now: Date())
        updateURL = nil
    }

    private func checkForUpdatesIfDue() {
        guard checksForUpdates, let current = currentVersion else { return }
        let now = Date()
        guard updates.shouldCheck(now: now) else { return }
        Task { @MainActor in
            await updates.check(current: current, now: now)
            updateCaption = UpdateCaption.text(updates.status,
                                               lastSuccess: updates.lastSuccess, now: Date())
            if case .available(_, let url) = updates.status { updateURL = url } else { updateURL = nil }
        }
    }

    // ── 遠端機器（herdr）──────────────────────────────────────

    /// ⚠️ 只有偏好打開、而且是真的 `start()` 過的 app 才有。診斷指令不執行 herdr
    /// （`--probe-remote` 例外：它就是用來看這件事的），與「診斷不連網」同一條。
    @ObservationIgnored private var remoteMonitor: RemoteMonitor?
    /// 最近一次的追蹤狀態。面板照它畫（`remoteView`）；Observable 要看得到它變，所以另外存一份。
    private(set) var remoteTracker: RemoteTracker?

    /// 要不要問 herdr。預設關，見 `Preferences.showsRemoteSessions`。
    var showsRemoteSessions: Bool { preferences.remoteSessionsOn }

    /// herdr 那邊的機器狀態（併進面板清單）。⚠️ `now` 用 `lastRefresh`，與 session 列同一個「現在」 ——
    /// 「N 秒前看到」跟著 3 秒一拍走，不另外起計時器。
    var remoteView: RemoteView { remoteTracker?.view(now: lastRefresh) ?? .hidden }

    func setShowsRemoteSessions(_ on: Bool) {
        var p = preferences
        p.showsRemoteSessions = on
        setPreferences(p)
        if on { startRemote() } else { stopRemote() }
    }

    private func startRemote() {
        guard remoteMonitor == nil else { return }
        let m = makeRemoteMonitor(home)
        m.onChange = { [weak self] t in self?.remoteTracker = t }
        remoteMonitor = m
        // ⚠️ 要在 `start()` 之前：取消勾選的那幾台一次都不讀。
        m.hide(preferences.hiddenMachineKeys)
        m.start()
    }

    private func stopRemote() {
        remoteMonitor?.onChange = nil
        remoteMonitor?.stop()
        remoteMonitor = nil
        remoteTracker = nil
    }

    /// 只給 `--render-panel --demo-remote` 用：塞一份**合成**的追蹤狀態（走同一個 `RemoteTracker`）。
    func seedSyntheticRemote(_ t: RemoteTracker) { remoteTracker = t }

    // ── 多台電腦 ───────────────────────────────────────────────

    @ObservationIgnored var makeRexHostsMonitor: @MainActor (URL) -> RexHostsMonitor
        = { RexHostsMonitor(home: $0) }
    @ObservationIgnored var makeRemoteMonitor: @MainActor (URL) -> RemoteMonitor
        = { RemoteMonitor(home: $0) }
    @ObservationIgnored private var rexHostsMonitor: RexHostsMonitor?
    /// 勾選的 Rex 主機目前讀到什麼。nil ＝ 沒在讀（沒 `start()`、或 Rex 偏好關掉）。
    private(set) var rexHosts: RexHostsTracker?

    /// 勾選清單、別台電腦的 session、讀不到的那幾台。面板與偏好照它畫。
    var machineBoard: MachineBoard {
        MachineBoard(preferences: preferences, rex: rexHosts, herdr: remoteTracker,
                     local: MachineCounts(SessionSummary(sessions)), now: lastRefresh)
    }

    /// 表頭與選單列的計數：勾選的電腦加起來。
    var sessionCounts: MachineCounts {
        MachineCounts(SessionSummary(sessions)) + machineBoard.remoteCounts
    }

    /// 勾或取消一台。併成一列的每個 key 一起改，順便記下各自的名字（只給顯示用）。
    func setMachine(_ choice: MachineChoice, shown: Bool) {
        var p = preferences
        for key in choice.keys { p.setMachine(key, shown: shown, name: choice.keyNames[key]) }
        setPreferences(p)
    }

    /// 只給離屏渲染用：塞一份**合成**的 Rex 主機狀態。
    func seedSyntheticRexHosts(_ t: RexHostsTracker) { rexHosts = t }

    private func startRexHosts() {
        guard rexHostsMonitor == nil else { return }
        let m = makeRexHostsMonitor(home)
        m.onChange = { [weak self] t in self?.rexHosts = t }
        rexHostsMonitor = m
        m.setPreferences(preferences)
        m.start()
    }

    private func stopRexHosts() {
        rexHostsMonitor?.onChange = nil
        rexHostsMonitor?.stop()
        rexHostsMonitor = nil
        rexHosts = nil
    }

    // ── 多帳號額度 ─────────────────────────────────────────────

    /// 現在。只有接線測試換掉它（通知要跨過合併視窗、帳號清單要到期）。
    @ObservationIgnored var clock: () -> Date = { Date() }
    /// 建報表監視器的地方。測試換成替身（真的那一支會執行 `claude`）。
    @ObservationIgnored var makeUsageReportMonitor: @MainActor (URL) -> any UsageReportPolling
        = { UsageReportMonitor(home: $0) }
    /// 找帳號（讀 `.claude.json`）。結果留 `UsageReportMonitor.discoveryInterval`。
    @ObservationIgnored var discoverAccounts: (URL) -> [ClaudeAccount]
        = { UsageReportMonitor.accounts(home: $0) }
    /// session → 設定目錄。測試換掉它，才不讀測試行程自己的環境。
    @ObservationIgnored var accountResolver = SessionAccountResolver()

    /// ⚠️ 只有真的 `start()` 過、而且偏好沒關掉的 app 才有。診斷指令與離屏渲染不執行 `claude`。
    @ObservationIgnored private var usageReportMonitor: (any UsageReportPolling)?
    /// 最近一次拿到的報表。監視器停掉就清空。
    @ObservationIgnored private var reports = UsageReportTracker()
    @ObservationIgnored private var accounts: [ClaudeAccount] = []
    @ObservationIgnored private var accountsFoundAt: Date?
    /// 這次執行中看過兩個以上帳號（見 `AccountBoard`）。
    @ObservationIgnored private var hadMultipleAccounts = false
    /// app 啟動時開始問報表的時間；nil ＝ 不必等（報表關著，或跑到一半關過）。
    /// 跑到一半才打開的不算：那時歷史的最高值與通知的底都已經有了。
    @ObservationIgnored private var reportsSince: Date?
    /// 時間序列在每個窗口裡收過的最高值。歷史帳號換了就重來。
    @ObservationIgnored private var historyWater: (account: String, water: WindowHighWater)?
    @ObservationIgnored private var syntheticAccounts = false
    /// 上一拍組帳號板用的讀數。改暱稱時拿它重組，不重讀任何檔案。
    @ObservationIgnored private var accountReadings: AccountReadings?
    private struct AccountReadings {
        let statusLine: [StatusLinePayload]
        let witnessed: [String: Date]
        let claudeJSON: UsageSnapshot?
        let reports: UsageReportTracker
        let now: Date
    }

    private func syncUsageReportMonitor() {
        // `timer` 有值 ＝ 真的在跑。
        if timer != nil, preferences.usageReportOn { startUsageReports() } else { stopUsageReports() }
    }

    private func startUsageReports() {
        guard usageReportMonitor == nil else { return }
        let m = makeUsageReportMonitor(home)
        m.onChange = { [weak self] _, tracker in self?.reports = tracker }
        usageReportMonitor = m
        m.start()
    }

    private func stopUsageReports() {
        usageReportMonitor?.onChange = nil
        usageReportMonitor?.stop()
        usageReportMonitor = nil
        reports = UsageReportTracker()
        reportsSince = nil
    }

    /// 這個帳號的歷史與通知記底還要不要等第一份報表。沒找到的帳號監視器不會問，不等。
    private func awaitsFirstReport(_ id: String, now: Date) -> Bool {
        accounts.contains { $0.id == id }
            && AccountUsage.awaitsFirstReport(reports.state(id), since: reportsSince, now: now)
    }

    /// 帳號額度與 session 歸屬的組法。app、`--dump`、`--trace-alerts` 同一支。
    nonisolated static func accountState(
        accounts: [ClaudeAccount], sessions: [LiveSession],
        origin: (ClaudeSession) -> SessionOrigin, resolver: inout SessionAccountResolver,
        statusLine: [StatusLinePayload], witnessed: [String: Date], claudeJSON: UsageSnapshot?,
        reports: UsageReportTracker, nicknames: [String: String],
        hadMultipleAccounts: Bool = false, now: Date,
        resolved: ([String: ProcessConfigDir]) -> Void = { _ in }
    ) -> (board: AccountBoard, sessionAccounts: [String: String]) {
        let dirs = resolver.resolve(sessions, origin: origin)
        resolved(dirs)
        let board = AccountBoard(accounts: accounts, sessionDirs: dirs, statusLine: statusLine,
                                 witnessed: witnessed, claudeJSON: claudeJSON, reports: reports,
                                 nicknames: nicknames, hadMultipleAccounts: hadMultipleAccounts,
                                 now: now)
        // 「哪個資料夾是哪個帳號」只有 `AccountUsageAttribution` 一處知道：拿每個判得出目錄的
        // session 當一份空的 payload 問它。判不出的不給它 —— 單帳號時它會把全部收走。
        let probes = dirs.filter { $0.value != .unknown }.map {
            StatusLinePayload(sessionId: $0.key, capturedAt: now,
                              numbersAnchoredAt: nil, fiveHourDropped: false)
        }
        var ids: [String: String] = [:]
        for (account, mine) in AccountUsageAttribution.assign(
            accounts: board.accounts.map(\.account), sessionDirs: dirs, statusLine: probes,
            hadMultipleAccounts: hadMultipleAccounts) {
            for case let session? in mine.map(\.sessionId) { ids[session] = account }
        }
        return (board, ids)
    }

    /// 門檻通知每個帳號各自判斷；兩個以上帳號才帶名字。
    nonisolated static func quotaReadings(_ board: AccountBoard) -> [QuotaReading] {
        let named = board.accounts.count > 1
        return board.accounts.map {
            QuotaReading(key: $0.id, accountName: named ? $0.name : nil, usage: $0.snapshot)
        }
    }

    private func updateAccounts(statusLine payloads: [StatusLinePayload], witnessed: [String: Date],
                                claudeJSON: UsageSnapshot?, now: Date) {
        if accountsFoundAt.map({ now.timeIntervalSince($0) >= UsageReportMonitor.discoveryInterval })
            ?? true {
            var found = discoverAccounts(home)
            // 找過的預設帳號這次沒看到，不是它不在了的證據（設定檔可能剛好讀不到）。拿掉它的話，
            // 另一個帳號會頂上來變成歷史帳號，數字寫進同一份歷史就分不開了。
            // 代價：真的登出之後，那一列會留到 app 重開。
            if let known = accounts.first(where: { $0.configDir == nil }),
               !found.contains(where: { $0.configDir == nil }) {
                found.insert(known, at: 0)
            }
            accounts = found
            accountsFoundAt = now
            if found.count > 1 { hadMultipleAccounts = true }
        }
        let readings = AccountReadings(statusLine: payloads, witnessed: witnessed,
                                       claudeJSON: claudeJSON, reports: reports, now: now)
        accountReadings = readings
        buildAccounts(readings)
    }

    private func buildAccounts(_ r: AccountReadings) {
        let placed = placements
        var dirs: [String: ProcessConfigDir] = [:]
        let state = Self.accountState(
            accounts: accounts, sessions: localSessions,
            origin: { placed[$0.sessionId]?.origin ?? .unknown }, resolver: &accountResolver,
            statusLine: r.statusLine, witnessed: r.witnessed, claudeJSON: r.claudeJSON,
            reports: r.reports, nicknames: preferences.accountNicknames ?? [:],
            hadMultipleAccounts: hadMultipleAccounts, now: r.now, resolved: { dirs = $0 })
        sessionConfigDirs = dirs.compactMapValues { dir in
            switch dir {
            case .default:             home.appendingPathComponent(".claude").path
            case .directory(let path): path
            case .unknown:             nil
            }
        }
        if state.board != accountBoard { accountBoard = state.board }
        if state.sessionAccounts != sessionAccounts { sessionAccounts = state.sessionAccounts }
        followHistoryAccount(state.board)
    }

    /// 暱稱改了：面板與 session 列上的名字立刻換。暱稱欄每打一個字就走到這裡，
    /// 所以不可以跑 `refresh()`（重讀 session 與 transcript、判斷通知）。
    private func renameAccounts() {
        guard !syntheticAccounts, accountBoard != nil, let last = accountReadings else { return }
        buildAccounts(last)
    }

    /// `usage`／`usageSource` 是歷史帳號（預設帳號）的那一份：歷史、每日圖、預測、心跳都跟著它。
    /// 預設帳號不在時是 nil，那幾樣整個沒有。
    private func followHistoryAccount(_ board: AccountBoard) {
        usage = board.historyAccount?.snapshot
        switch board.historyAccount?.snapshotSource {
        case .statusLine: usageSource = .statusLine
        case .claudeJSON: usageSource = .claudeJSON
        // 報表沒有自己的 `UsageSource`：註腳只寫年齡，不冒充另外兩個。
        case .report, nil: usageSource = nil
        }
    }

    /// 時間序列只收歷史帳號的、來自狀態列或報表的讀數；同一個窗口裡往回掉的那一格記成
    /// 不知道（關掉 session 會退回比較舊的報表值）。第一份報表到之前不寫。
    private func recordSample(now: Date) {
        guard recordsHistory, let account = accountBoard?.historyAccount,
              !awaitsFirstReport(account.id, now: now),
              account.snapshotSource == .statusLine || account.snapshotSource == .report,
              let snapshot = account.snapshot
        else { return }
        var water = historyWater.flatMap { $0.account == account.id ? $0.water : nil }
            ?? WindowHighWater()
        guard let fresh = water.advanced(snapshot), let sample = UsageSample(fresh, at: now)
        else { return }
        water.record(snapshot)
        historyWater = (account.id, water)
        // 數字沒變就不寫 —— 三秒輪詢一天會問兩萬多次。
        guard UsageHistory.shouldRecord(sample, previous: lastRecorded),
              history.append(sample, to: historyFile) else { return }
        lastRecorded = sample
        recentSamples.append(sample)
        weekSamples.append(sample)
    }

    // ── 來源與 Rex ─────────────────────────────────────────────

    /// ⚠️ 只有真的 `start()` 過的 app 才有。診斷指令的來源判定只靠行程鏈與註冊表
    /// （`--dump` 例外：它自己掃一次，走同一支 `RexMonitor.scan`）。
    @ObservationIgnored private var rexMonitor: (any RexPolling)?
    @ObservationIgnored private var origins = SessionOriginTracker()
    /// 建掃描器的地方。測試換成替身（真的那一支會執行 `rex`）。
    @ObservationIgnored var makeRexMonitor: @MainActor (URL) -> any RexPolling = { RexMonitor(home: $0) }

    func origin(of sessionId: String) -> SessionOrigin { placements[sessionId]?.origin ?? .unknown }

    /// 要不要問 Rex。預設開，見 `Preferences.readsRexStatus`。
    var readsRexStatus: Bool { preferences.rexStatusOn }

    func setReadsRexStatus(_ on: Bool) {
        var p = preferences
        p.readsRexStatus = on
        setPreferences(p)
        if on {
            // 只有在跑的 app（有計時器）才啟動；診斷建的 DataStore 按了也不執行 rex。
            if timer != nil { startRex() }
        } else {
            stopRex()
            // pane 的證據跟著作廢，來源退回行程鏈與 entrypoint。
            origins.scanningStopped()
            updatePlacements()
        }
    }

    private func startRex() {
        startRexHosts()
        guard rexMonitor == nil else { return }
        let m = makeRexMonitor(home)
        m.onOutcome = { [weak self] outcome in
            guard let self else { return }
            // 勾到的主機如果回報同一個 host_id，就是這台，不重複算。
            if case .scanned(let scan) = outcome, let id = scan.hostId, !id.isEmpty {
                rexHostsMonitor?.setLocalHostId(id)
            }
            origins.scanned(outcome, pids: localSessions.map(\.session.pid))
            updatePlacements()
        }
        rexMonitor = m
        m.start()
    }

    private func stopRex() {
        stopRexHosts()
        rexMonitor?.onOutcome = nil
        rexMonitor?.stop()
        rexMonitor = nil
    }

    /// 行程鏈證據。只有接線測試換掉它。
    @ObservationIgnored var hostEvidence: (ClaudeSession) -> HostEvidence
        = { SessionActivator.hostEvidence(pid: $0.pid, entrypoint: $0.entrypoint) }

    private func updatePlacements() {
        let next = origins.placements(for: localSessions, gather: hostEvidence)
        // 3 秒一拍；沒變就不驚動畫面。
        if next != placements { placements = next }
        let unreachable = origins.unreachable
        if unreachable != unreachablePids { unreachablePids = unreachable }
    }

    /// 切換版面。⚠️ 走 `setPreferences` 所以會落地 —— 這是使用者直接下的指令。
    func setPanelStyle(_ s: PanelStyle) {
        var p = preferences
        p.panelStyle = s
        setPreferences(p)
    }

    /// 累計曲線的點。⚠️ 與長條圖吃同一份 `weekSamples`，
    /// 兩張圖不可以各自撈一次資料 —— 那會變成兩份可能不一致的真相。
    var cumulativePoints: [DailyUsage.CumulativePoint]? {
        guard let resetsAt = usage?.sevenDay?.resetsAt else { return nil }
        return DailyUsage.cumulative(samples: weekSamples, resetsAt: resetsAt, now: lastRefresh)
    }

    /// 7 天窗口的起點與重置時刻。曲線要靠它們把時間映射到 x 軸。
    var quotaWindow: (start: Date, reset: Date)? {
        guard let reset = usage?.sevenDay?.resetsAt else { return nil }
        return (reset.addingTimeInterval(-Double(DailyUsage.days) * 86400), reset)
    }

    /// 每日長條圖的七根。⚠️ 判準全部在 `DailyUsage`（Core），這裡只餵資料。
    /// 沒有 7 天窗口的重置時間就畫不出來 —— 那不是「全部 0%」，是「沒有這張圖」。
    var dailyBars: [DailyUsageBar]? {
        guard let resetsAt = usage?.sevenDay?.resetsAt else { return nil }
        return DailyUsage.bars(samples: weekSamples, marks: watchMarks,
                               resetsAt: resetsAt, now: lastRefresh)
    }
    private var notifyStateFile: URL { NotifyState.defaultURL(home: home) }
    private var preferencesFile: URL { Preferences.defaultURL(home: home) }

    /// 清理的間隔。刪檔比讀檔貴得多，而且垃圾累積得很慢
    /// （只有 SIGKILL 才會留下孤兒），沒必要跟著 3 秒的輪詢一起做。
    static let pruneInterval: TimeInterval = 60

    /// 慢輪詢。FSEvents 監看是 V2 的事；先用固定間隔把功能跑通。
    /// 全部是 stat + 小檔案解析，成本可以忽略。
    static let refreshInterval: TimeInterval = 3

    /// 記憶體裡留多久的取樣點。燒量估計最多只看回一個 5 小時窗口，
    /// 24 小時已經是很寬的餘裕，而且它讓整份歷史不必每三秒讀一次。
    static let sampleWindow: TimeInterval = 24 * 3600

    func start() {
        // ⚠️ 只有真的 `start()` 才會連網 —— 診斷指令走的是 `refresh()`，碰不到這裡。
        startUpdateChecks()
        // 再讀一次：init 之後、start 之前有可能被另一個行程改過
        // （例如使用者在上一次執行裡改了設定）。成本是一次小檔案讀取。
        loadPreferences()
        // 遠端機器：只有真的在跑的 app、而且使用者打開了，才執行 herdr。
        // ⚠️ 要在上面那次重讀**之後**判斷 —— 之前判斷的話，偏好剛被改成關的那一刻照樣會啟動（code review）。
        if showsRemoteSessions { startRemote() }
        // 先把上一筆讀回來，重啟才不會又寫一次一模一樣的紀錄。
        lastRecorded = history.last(historyFile)
        // 靜音是使用者直接下的指令，時間跨度（「到明早」約 12 小時）遠長於
        // 這個 app 的一次執行。不讀回來 = 在他明確要求安靜的時段裡出聲。
        if let saved = NotifyState.load(notifyStateFile) {
            notifier.restore(mutedUntil: saved.mutedUntil)
        }
        // ⚠️ 開機標記要在 `recordsHistory` 之前寫：它標的是「這裡是一次執行的起點」，
        // 而心跳的空隙**推不出**「重開了」還是「機器睡著了」—— 睡醒不會有 boot。
        // ⚠️ 開機標記**不是觀測證據**（sawLiveReading 留 false）——
        // 它只說「這裡是一次執行的起點」。
        watchLog.append(WatchLog.Mark(at: Date(), kind: .boot), to: watchLogFile)
        lastWatchMark = Date()
        // 要在第一次 `refresh()` 之前：那一拍監視器還沒建，也不可以寫歷史或記底。
        if preferences.usageReportOn { reportsSince = clock() }
        recordsHistory = true
        savesReconciledPins = true
        deliversNotifications = true
        detectsCompletions = true
        refresh()
        let t = Timer(timeInterval: Self.refreshInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        // .common 模式，才不會在選單追蹤時停住。
        RunLoop.main.add(t, forMode: .common)
        timer = t
        // 放在第一次 `refresh()` 之後：掃描結果要對著活著的 session。
        // 偏好關掉的話一次 `rex` 都不執行。
        if readsRexStatus { startRex() }
        // 偏好關掉的話一次 `claude` 都不執行。
        syncUsageReportMonitor()
    }

    /// 結束 app 時呼叫。⚠️ 遠端也要停：在途的 herdr 收掉，不留子行程（code review）。
    /// Rex 與 `claude` 同理。
    func stop() { timer?.invalidate(); timer = nil; stopRemote(); stopRex(); stopUsageReports() }

    func attach(presenter: NotificationPresenting) { self.presenter = presenter }

    /// 只給 `--render-panel --demo-finish` 用：塞一筆**合成的**完成標記。
    ///
    /// 為什麼需要它：完成訊號一天只出現幾次，而「畫面上沒有那一列」**不是**
    /// 「那個版面不成立」的證據。靠等一個真的剛完成的 session 來驗收版面，
    /// 等於把驗收交給運氣。
    /// ⚠️ 診斷輸出必須講明那一列是合成的。
    func seedSyntheticFinish(_ finish: SessionFinish) { finishes[finish.sessionId] = finish }

    // ── 靜音 ───────────────────────────────────────────────────

    var mutedUntil: Date? { notifier.mutedUntil }
    var isMuted: Bool { notifier.isMuted(at: Date()) }

    /// nil 代表解除。循環的順序由 `MutePolicy.next` 決定。
    func setMute(_ until: Date?) {
        if let until { notifier.mute(until: until) } else { notifier.unmute() }
        persistNotifyState()
    }

    // ── 偏好 ───────────────────────────────────────────────────

    /// 把磁碟上的偏好讀進來。`start()` 會呼叫，`--render-panel` 也會 ——
    ///
    /// ⚠️ 〔實測 2026-09-22〕在此之前**離線渲染完全看不到偏好**：`RenderPanel.run`
    /// 只呼叫 `refresh()`，而讀檔在 `start()` 裡。於是「改了偏好、渲染一張圖來看」
    /// 這個驗證動作，量到的一直是預設值 —— 它會在偏好真的壞掉時照樣給綠燈。
    /// 一個**只在真實 app 走的那條路上才讀設定**的診斷工具，等於沒有診斷。
    func loadPreferences() {
        if let saved = Preferences.load(preferencesFile) { preferences = saved }
        applyPreferences()
    }

    /// - Parameter persist: false 只改記憶體，**不寫檔**。
    ///   只有離線渲染（`--render-panel --chart …`）用得到 ——
    ///   一個診斷指令不可以改掉使用者真正的設定檔。
    func setPreferences(_ p: Preferences, persist: Bool = true) {
        let before = preferences
        preferences = p.sanitised()
        if persist { Preferences.save(preferences, to: preferencesFile) }
        applyPreferences()
        if before.shownMachines != preferences.shownMachines {
            // 取消勾選的立刻停、收掉在途的行程；畫面不等下一拍。
            rexHostsMonitor?.setPreferences(preferences)
            remoteMonitor?.hide(preferences.hiddenMachineKeys)
            if timer != nil { refresh() }
        }
        if before.accountNicknames != preferences.accountNicknames { renameAccounts() }
        guard before.usageReportOn != preferences.usageReportOn else { return }
        // 關掉要立刻停、收掉在途的 `claude`。
        syncUsageReportMonitor()
        // 畫面上的帳號列不等下一拍。
        if timer != nil { refresh() }
    }

    /// 把偏好推到那些「不是每次繪製都會去問」的地方。
    ///
    /// 音效與通知引擎的額度門檻 —— 其餘（「明早」幾點、ctx 門檻）都是在用到的那一刻
    /// 以 `?? 預設` 解析，所以不需要推。
    private func applyPreferences() {
        AlertSound.choice = preferences.alertSound ?? .named(AlertSound.defaultName)
        notifier.setQuotaThresholds(quotaThresholds)
    }

    private func persistNotifyState() {
        NotifyState.save(NotifyState(mutedUntil: notifier.mutedUntil), to: notifyStateFile)
    }

    func refresh() {
        let now = clock()

        // 過期的窗口在這裡就會被丟掉，所以「有值」一律代表「還在這個窗口裡」。
        let payloads = statusLineReader.read(directory: statusLineCache, now: now)
        statusLinePayloadCount = payloads.count
        statusLine = Dictionary(payloads.compactMap { p in p.sessionId.map { ($0, p) } },
                                uniquingKeysWith: { $1.capturedAt > $0.capturedAt ? $1 : $0 })

        let claudeJSON = home.appendingPathComponent(".claude.json")
        let fromClaudeJSON = try? usageReader.read(claudeJSON, now: now, expectedAccount: nil)
        scoped = try? usageReader.readScoped(claudeJSON, now: now)
        let witnessed = witness.observe(payloads)

        // session 要在額度之前：狀態列的數字歸給哪個帳號，看寫它的那個 session 還活著沒有。
        if let synthetic = syntheticSessions {
            localSessions = synthetic.sessions
        } else {
            let read = registry.snapshot(directory: home.appendingPathComponent(".claude/sessions"))
            registryReadable = read != nil
            unreadableRegistry = read?.unreadable ?? []
            localSessions = SessionStateResolver().resolve(read?.sessions ?? [])
            // 帳號歸屬要知道哪些是桌面 App，來源先算。
            updatePlacements()
        }
        // 這台沒勾：下面的樹、完成偵測、通知全部當作本機沒有 session。帳號歸屬照算。
        sessions = preferences.showsThisMac ? localSessions : []
        if !syntheticAccounts {
            updateAccounts(statusLine: payloads, witnessed: witnessed,
                           claudeJSON: fromClaudeJSON, now: now)
        }

        // 時間序列：磁碟上沒有別的地方記錄額度隨時間的變化，長條圖與燒量速率
        // 都要靠自己累積。
        if !samplesSeeded {
            samplesSeeded = true
            // ⚠️ 只讀一次檔案，兩個視窗各自過濾 —— 讀兩次等於把成本翻倍。
            let all = history.read(historyFile, now: now)
            recentSamples = all.filter { now.timeIntervalSince($0.at) <= Self.sampleWindow }
            weekSamples = all.filter { now.timeIntervalSince($0.at) <= Self.weekWindow }
            watchMarks = watchLog.read(watchLogFile)
        }

        recordSample(now: now)

        if now.timeIntervalSince(lastPrune) > Self.pruneInterval {
            pruner.prune(directory: statusLineCache, now: now)
            lastPrune = now
        }
        // 心跳。⚠️ 與歷史同一個閘（`recordsHistory`）—— 診斷指令不可以留下心跳，
        // 否則「那時 app 醒著」會被一支跑了兩秒就結束的 CLI 汙染。
        if recordsHistory, WatchLog.shouldWrite(lastWatchMark: lastWatchMark, now: now) {
            // ⚠️ 記的是「**那一刻看得到帳號的變化嗎**」，不是「app 醒著嗎」。
            // 只有讀數是 live 的時候，帳號層級的變化才會被我們及時看到。
            // 理由與代價見 `WatchLog.Mark.sawLiveReading`。
            let mark = WatchLog.Mark(at: now, kind: .heartbeat,
                                     sawLiveReading: usage?.freshness == .live)
            if watchLog.append(mark, to: watchLogFile) {
                lastWatchMark = now
                watchMarks.append(mark)
            }
        }

        if now.timeIntervalSince(lastHistoryPrune) > UsageHistory.pruneInterval {
            history.prune(historyFile, now: now)
            watchLog.prune(watchLogFile, now: now)
            recentSamples.removeAll { now.timeIntervalSince($0.at) > Self.sampleWindow }
            weekSamples.removeAll { now.timeIntervalSince($0.at) > Self.weekWindow }
            watchMarks.removeAll { now.timeIntervalSince($0.at) > WatchLog.retention }
            lastHistoryPrune = now
        }

        if let synthetic = syntheticSessions {
            trees = preferences.showsThisMac ? synthetic.trees : [:]
            lastRefresh = now
            return
        }

        let projects = home.appendingPathComponent(".claude/projects", isDirectory: true)
        // 這一拍的查詢共用一份專案資料夾清單；漏了這行就永遠看不到新出現的紀錄檔。
        resolver.beginTick()
        var built: [String: AgentTree] = [:]
        for s in sessions {
            guard let paths = resolver.locate(sessionId: s.session.sessionId,
                                              projectsRoot: projects) else { continue }
            built[s.session.sessionId] = treeBuilder.build(
                paths: paths, sessionId: s.session.sessionId,
                facts: transcripts.read(paths.transcript),
                journals: &journals,
                sessionStartedAt: s.session.startedAt, now: now)
        }
        trees = built
        // 這一拍建樹時沒有人問過的 journal 就放掉。`transcripts` 不在這裡清：
        // 完成偵測還要補讀，由下面的 `closeTick` 一起做。
        journals.sweep()

        // 每個活著的 session 的 transcript：回合起點（完成偵測）與回覆標記都看這一份名單。
        // ⚠️ 不看 `detectsCompletions` —— `--render-panel` 也要畫得出回覆標記（規矩 28）。
        var transcriptFiles: [String: URL] = [:]
        for s in sessions {
            let id = s.session.sessionId
            if let cached = transcriptPaths[id] {
                transcriptFiles[id] = cached
                continue
            }
            // ⚠️ 不可以用 `resolver.locate()` —— 它硬性要求 `<sessionId>/` 目錄存在，
            // 而〔實測〕40 個 transcript 只有 15 個有那個兄弟目錄。
            guard let url = resolver.transcript(sessionId: id, projectsRoot: projects)
            else { continue }
            transcriptPaths[id] = url
            transcriptFiles[id] = url
        }
        let alive = Set(sessions.map(\.session.sessionId))
        transcriptPaths = transcriptPaths.filter { alive.contains($0.key) }
        titles = titles.filter { alive.contains($0.key) }

        // 回合起點從往前掃的游標拿（第三節第 33 條）。
        // ⚠️ 上面建樹那一段只餵得到有 `<sessionId>/` 兄弟目錄的 session，
        // 其餘的在這裡補讀 —— 否則它們的起點永遠是「整個沒看到」。
        // ⚠️ 代價：舊作法對這些 session 只在「安靜 → 又動起來」時讀一次 64KB 尾端；
        // 現在 app 啟動後的**第一拍**要把它們也整份解析一次（游標從 0 開始），
        // 而且它們的事實（含 toolUseIds）從此跟著常駐，直到 session 死掉。
        // 與上面 `transcripts` 註解裡那個「第一拍補課」是
        // 同一種成本，只是多涵蓋了沒有兄弟目錄的 session。只付一次。
        // 〔代理量測，`--bench-refresh 2` 有與沒有 `--with-completions` 的整個行程 CPU 秒數
        // 相減，各 6 次，load average 310–970〕20 個 session、補讀 2 份共 2.8 MB：
        // 中位多 0.1 秒（逐輪配對 0.01–0.36）。同樣條件下第一拍牆鐘的離散（5–35 秒）
        // 遠大於這個差，看不出來。數字在 docs/quotamonster.md 第五節；
        // 要重量用 `--bench-refresh`（回覆標記也要這次補讀，所以不加旗標一樣會補讀）。
        // 不改成「只跑 TurnOpener 的輕量讀取」：成本大頭是切行與 JSON 解析，
        // 少收 toolUseIds 省不到延遲。
        // ⚠️ 每拍都要呼叫一次 —— 死掉的 session 靠它放掉。
        let openings = transcripts.closeTick(completion: transcriptFiles)
        let marks = transcriptFiles.compactMapValues { transcripts.headline(of: $0) }
        if marks != headlines { headlines = marks }

        // 完成偵測。**在通知之前**，因為選單列的 glyph 要讀 `finishes`。
        if detectsCompletions {
            completionScan = CompletionScan(transcripts: transcriptFiles.count,
                                            backfilled: transcripts.backfilled)
            let out = completionTracker.update(
                CompletionInput(transcripts: transcriptFiles, openings: openings), now: now)
            for f in out.finishes { finishes[f.sessionId] = f }
            // ⚠️ 「又動起來了」的證據是 **transcript 的 mtime 前進**，不是
            // `session.isWorking` —— 註冊表的 status 是黏著的（回合結束後七分鐘
            // 一直回報 shell），拿它當證據的話標記會在產生後的第一拍就被清掉。
            finishes = FinishCaption.prune(finishes, wrote: out.wrote, now: now)
        }
        // `prune` 不清「整個沒看到」的 session，取消勾選這台時要自己清。
        if !preferences.showsThisMac, !finishes.isEmpty { finishes = [:] }

        // 要在回覆標記與完成偵測之後：「先放著」失不失效看那兩樣。
        reconcilePins()

        // 通知在這裡驅動：這是這一拍裡 usage / sessions / trees 全部一致的第一個點。
        if deliversNotifications {
            // 還在等第一份報表的帳號不交出去：拿舊讀數記底，報表一到就像變差了一次。
            let quotas = (accountBoard.map(Self.quotaReadings) ?? [])
                .filter { !awaitsFirstReport($0.key, now: now) }
            let input = NotificationInput(sessions: sessions, trees: trees, quotas: quotas,
                                          presence: ScreenPresence.snapshot())
            notifier.update(input, now: now)
            for event in notifier.flush(now: now) {
                // 這台沒勾：還在合併視窗裡的那一則也不送。額度通知不受影響。
                if case .quotaTier = event {} else if !preferences.showsThisMac { continue }
                presenter?.present(event)
            }
            // 已經不在等的，浮窗要立刻收掉。
            presenter?.resolve(stillWaiting: Set(sessions.filter(\.needsHuman)
                                                         .map(\.session.sessionId)))
        }

        lastRefresh = now
    }
}
