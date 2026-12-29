import SwiftUI
import QuotaMonsterCore

/// 一個 session 及其底下的 agent 結構。
///
/// 層級不用縮排表示，而是用**不同的 row 型別** —— 這樣樹再深也不會往右邊爬，
/// 7 隻 agent 的扇出只吃 3 行而不是 7 行。
struct SessionRow: View {
    let session: LiveSession
    /// 這一列要顯示的名字。由 `DataStore.displayName(for:)` 算好傳進來 ——
    /// 它要讀 transcript，不可以在 body 裡做。
    let title: String
    let tree: AgentTree?
    /// 這個 session 最後一次的 statusLine payload。只有裝了 tee 才會有。
    let context: StatusLinePayload?
    /// 這個 session 剛剛講完了一輪。nil 代表沒有。
    let finish: SessionFinish?
    /// 回覆第一行的標記。nil ＝ 不知道。
    var headline: TurnHeadline? = nil
    var origin: SessionOrigin = .unknown
    /// 帳號短標。nil ＝ 只有一個帳號，或判不出來 —— 不畫。
    var account: String? = nil
    /// 電腦短標。nil ＝ 清單上只有一台 —— 不畫。
    var machine: String? = nil
    /// 工單進度。nil ＝ 那一行不畫。高度估算看的是同一個值（`SessionListItem.shape`）。
    var tickets: RowTicketProgress? = nil
    /// ⚠️ 從外面注入，**不在這裡呼叫 `Date()`** —— 同一次繪製裡的所有時間
    /// 要來自同一個時刻，否則鮮度線與「N 分前完成」會各自對著不同的現在。
    let now: Date
    /// context 壓力的兩個門檻。預設值與偏好的解析都在 Core 的 `ContextThresholds`，
    /// 由 `DataStore.contextThresholds` 解析一次傳進來。
    let contextThresholds: ContextThresholds
    /// 圖釘與「先放著」。
    let pinning: RowPinning

    @Environment(\.colorScheme) private var scheme
    @Environment(\.forcedHoverRow) private var forcedHover
    @Environment(\.omitsRowPins) private var omitsPin
    @State private var hovering = false

    /// header 那一行的高度。⚠️ **釘死它**，因為面板高度是**同步估算**的
    /// （`PanelListLayout`；量的要等下一輪 runloop，第一次展開會縮一半）——
    /// 換成勾之後那一行如果長高，整個面板的高度就會算錯。
    nonisolated static let headerHeight: CGFloat = PanelListLayout.rowHeader

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            header
            // 寫什麼、畫不畫在 Core；高度估算問的是同一支（`SessionListItem.shape`）。
            if let line = PanelCaption.needLine(session: session, finish: finish,
                                                headline: headline,
                                                stalledAgents: tree?.runningAgentCount ?? 0) {
                HStack(spacing: 6) {
                    Text(line)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.orange)
                        .lineLimit(1).truncationMode(.tail)
                    if let summary = pinning.setAside {
                        Spacer(minLength: 0)
                        SetAsideButton(title: title) { pinning.act(.setAside(summary)) }
                    }
                }
                .frame(height: PanelListLayout.needLineHeight)
            }
            contextRow
            if let tickets { ticketRow(tickets) }
            if let tree {
                // 只顯示還在跑的。已完成的 workflow 收合成一行 ——
                // 八個 10/10 的綠色 pip 沒有告訴你任何需要知道的事，
                // 只是把還在跑的那一個推出畫面。
                //
                // ⚠️ 2026-09-22：agent 也收合。以前**每一隻**都列出來，而
                // `isFresh` 只濾掉「不是這一輪的」—— 於是這個 session 開過的每一隻
                // 都一直掛著，全是灰點。使用者回報的正是這件事：
                // 「顯示成 subagent 就會讓使用者不知道到底是什麼還沒好」。
                // **有自己一行的＝還沒好**，其餘進收合那一行。
                //
                // ⚠️ 畫哪些行由 Core 的 `detailLines` 決定，這裡**不可以自己再判斷**：
                // `PanelView` 的高度估算用的是同一個值的 `count`。這裡多畫或少畫一行，
                // 估算不會跟著變，面板高度就會跟畫面對不上 —— 而 App 層沒有測試抓得到。
                let lines = tree.detailLines
                let tally = lines.workflows
                let agents = lines.agents

                ForEach(lines.liveWorkflows, id: \.workflowId) { wf in
                    workflowRow(wf)
                }
                ForEach(agents.outstanding, id: \.meta.agentId) { a in
                    agentRow(a)
                }
                if lines.hasCollapsedLine {
                    HStack(spacing: 6) {
                        Rectangle().fill(.quaternary).frame(width: 1).padding(.leading, 2)
                        // ⚠️ 這一行本來寫「另有 N 個 workflow 已完成」，把失敗的也
                        // 算進去。而 T2 刻意不對失敗的批次出聲（那是對的），
                        // 所以這一行是「有東西壞了」唯一的落腳處。
                        // 分類在 `WorkflowTally`，那邊有測試。
                        Text("另有").font(.system(size: 9.5)).foregroundStyle(.tertiary)
                        ForEach(Array(tally.collapsed.enumerated()), id: \.offset) { i, part in
                            if i > 0 {
                                Text("·").font(.system(size: 9.5)).foregroundStyle(.quaternary)
                            }
                            Text(part.text)
                                .font(.system(size: 9.5))
                                .foregroundStyle(colour(TallyTone(part.outcome)))
                        }
                        // agent 這一行原本只能說「已結束 N 隻」——〔2026-09-22〕
                        // 真實下場讀得到了（`TranscriptWatcher`），所以它與 workflow
                        // 那一行用**完全一樣**的形狀與用詞，包括顏色。
                        // ⚠️ 讀不到下場的那些是「狀態不明」，不是「已完成」。
                        ForEach(Array(agents.collapsed.enumerated()), id: \.offset) { i, part in
                            if i > 0 || !tally.collapsed.isEmpty {
                                Text("·").font(.system(size: 9.5)).foregroundStyle(.quaternary)
                            }
                            Text(part.text)
                                .font(.system(size: 9.5))
                                .foregroundStyle(colour(TallyTone(part.outcome)))
                        }
                        Spacer()
                    }
                    // 沒有種類標籤，自然高度比子列矮 1pt —— 釘成一樣，高度估算才對得上。
                    .frame(height: PanelListLayout.detailLine - 5)
                }
            }
        }
        .padding(9)
        .background(RoundedRectangle(cornerRadius: 7).fill(.quaternary.opacity(0.35)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .modifier(RowJumpArea(pid: session.session.pid, rowID: session.session.sessionId,
                              corner: 7))
    }

    private var header: some View {
        HStack(spacing: 7) {
            // ⚠️ **固定 10pt 槽。** 圓點 6pt、勾 9.5pt —— 不給固定寬度的話，
            // 一輪講完的那一刻整列的名字會往右跳一下。
            ZStack {
                switch status {
                case .finished where !awaitsDecision:
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(SignalPalette.color(glow, onDark: scheme == .dark))
                case .finished, .busy, .idle:
                    Circle()
                        .fill(session.needsHuman || awaitsDecision ? Color.orange
                              : status == .busy ? Color.accentColor
                                                : Color.secondary.opacity(0.5))
                        .frame(width: 6, height: 6)
                }
            }
            .frame(width: 10, height: 10)
            // ⚠️ 不可以直接用 `session.session.name` —— 那在 nameSource 是 "derived"
            // 時是 Claude Code 從 cwd 湊的佔位名（`rl-1b`），使用者從來沒有看過它。
            // 由 `DataStore.displayName(for:)` 解析（判準在 Core 的 `SessionTitle`）。
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1).truncationMode(.tail).layoutPriority(2)
            RowProject(name: session.project, size: 10, droppable: account != nil || machine != nil)
            OriginBadge(origin: origin)
            if let machine { MachineBadge(name: machine) }
            if let account { AccountBadge(name: account) }
            Spacer(minLength: 4)
            // 狀態與時間永遠不被擠掉 —— 它們比完整路徑重要。
            HStack(spacing: 6) {
                if awaitsDecision {
                    badge(PanelCaption.needsYou, AnyShapeStyle(.orange))
                } else if case .finished(let finish) = status {
                    Text(FinishCaption.label(finishedAt: finish.finishedAt, now: now))
                        .font(.system(size: 10))
                        .foregroundStyle(SignalPalette.color(glow, onDark: scheme == .dark))
                    // ⚠️ 算不出跑多久就**整格不畫**。「跑了 0m 00s」看起來像一個
                    // 量到的數字，而〔代理量測 2026-10-19〕約四分之一的完成算不出來
                    // （幾乎全是被背景通知叫醒、不是人開的那一輪；第三節第 33 條）。
                    if let ran = FinishCaption.ranFor(finish.ranFor) {
                        TimeUnderPin(time: Text(ran)
                            .font(.system(size: 10, design: .monospaced)).monospacedDigit(),
                                     pin: pin())
                    }
                } else if let word = PanelCaption.badge(status, needsHuman: session.needsHuman) {
                    badge(word, session.needsHuman ? AnyShapeStyle(.orange)
                                : status == .busy ? AnyShapeStyle(Color.accentColor)
                                                  : AnyShapeStyle(.tertiary))
                }
            }
            .fixedSize()
            .layoutPriority(3)
            .overlay(alignment: .trailing) {
                // 做完了但不知道跑多久：沒有時間可蓋，圖釘塞進卡片右邊 9pt 的內距，
                // 才不壓到狀態字。
                if case .finished(let finish) = status, !awaitsDecision,
                   FinishCaption.ranFor(finish.ranFor) == nil, !omitsPin {
                    pin(width: 9).offset(x: 9)
                }
            }
        }
        // ⚠️ 高度釘死 —— 見 `headerHeight`。
        .frame(height: Self.headerHeight)
        .overlay(alignment: .topLeading) { freshnessLine }
    }

    /// 狀態字，後面接開了多久（圖釘蓋在時間上）。
    @ViewBuilder private func badge(_ word: String, _ tint: AnyShapeStyle) -> some View {
        Text(word)
            .font(.system(size: 8.5, weight: .semibold)).tracking(0.5)
            .foregroundStyle(tint)
        TimeUnderPin(time: Text(SessionElapsed.label(startedAt: session.session.startedAt, now: now))
            .font(.system(size: 10, design: .monospaced)).monospacedDigit(),
                     pin: pin())
    }

    private func pin(width: CGFloat = PinButton.slot) -> PinButton {
        PinButton(title: title, pinned: false, width: width,
                  visible: hovering || forcedHover == session.session.sessionId) {
            pinning.act(.pin(pinning.session))
        }
    }

    /// 勾／BUSY／IDLE。判斷在 Core 的 `SessionRowStatus`（完成標記壓過註冊表的 status）；
    /// 這裡只畫它。
    private var status: SessionRowStatus {
        SessionRowStatus(session: session, finish: finish)
    }

    /// 回覆要你決定（不含等權限那種）。點、徽章、鮮度線都問這一個。
    private var awaitsDecision: Bool {
        PanelCaption.awaitsDecision(PanelRowSummary(session, finish: finish, headline: headline,
                                                    idleSeconds: nil))
    }

    /// 這個 session 現在該用哪一格丁香紫。
    private var glow: FinishGlow {
        FinishGlow.at(finishedAt: finish?.finishedAt, now: now)
    }

    /// 坐在卡片上緣、10 分鐘內排空的鮮度線。**高度成本 0pt**（它是 overlay）。
    @ViewBuilder private var freshnessLine: some View {
        if case .finished(let finish) = status, !awaitsDecision {
            GeometryReader { geo in
                Rectangle()
                    .fill(SignalPalette.color(glow, onDark: scheme == .dark))
                    .frame(width: geo.size.width
                           * CGFloat(FinishCaption.drainFraction(finishedAt: finish.finishedAt,
                                                                 now: now)),
                           height: 1.5)
            }
            .frame(height: 1.5)
            .offset(y: -6)
            .allowsHitTesting(false)
        }
    }

    /// context 壓力。畫不畫、什麼級、數字什麼色、窗口怎麼寫都在 Core 的 `ContextGauge`；
    /// 建不出來（沒有讀數）就整行不畫 —— 一條 0% 的長條看起來像「還很空」，
    /// 但實際意思是「不知道」。
    @ViewBuilder private var contextRow: some View {
        if let gauge = ContextGauge(context, thresholds: contextThresholds) {
            let used = gauge.percent
            HStack(spacing: 6) {
                Text("ctx")
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundStyle(.tertiary)
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.quaternary).frame(height: 3)
                        Capsule().fill(colour(gauge.pressure))
                            .frame(width: geo.size.width * CGFloat(used) / 100, height: 3)
                        // 20 萬 token 那條線。位置不知道就不畫（Core）。
                        if let fraction = gauge.costLineFraction {
                            Rectangle().fill(.secondary)
                                .frame(width: 1, height: 7)
                                .offset(x: geo.size.width * CGFloat(fraction) - 0.5)
                        }
                    }
                    .frame(height: 3)
                    .frame(maxHeight: .infinity, alignment: .center)
                }
                .frame(height: 9)
                Text("\(used)%")
                    .font(.system(size: 9.5, design: .monospaced)).monospacedDigit()
                    // ⚠️ 這裡曾經寫死第二份 `70`（規矩 2）。數字上不上色由
                    // `ContextGauge.colouredNumber` 回答，與長條的門檻同一份。
                    .foregroundStyle(gauge.colouredNumber
                                     ? AnyShapeStyle(colour(gauge.pressure))
                                     : AnyShapeStyle(.secondary))
                    .frame(width: 28, alignment: .trailing)
                // ⚠️ 這三格各自固定寬（沒有字也佔著）：每一列的長條才會一樣長、
                // 20 萬那條線的位置才能上下對照；缺一邊時有的那一格也不換位置。
                let cells = gauge.panelCells
                HStack(spacing: 0) {
                    cell(cells.tokens).frame(width: 34, alignment: .trailing)
                    cell(cells.separator).frame(width: 9)
                    // 靠左：常見的「40 萬」才不會跟斜線之間多出一段；「100 萬」向右長滿。
                    cell(cells.window).frame(width: 33, alignment: .leading)
                }
                .font(.system(size: 9, design: .monospaced))
                .foregroundStyle(.tertiary)
                // 「不到 1 萬」比一般的寬。
                .lineLimit(1).minimumScaleFactor(0.7)
            }
        }
    }

    /// ctx 右側的一格。⚠️ 空字串換成一個空格：`Text("")` 的高度跟有字的不一樣，列高估算會差掉。
    private func cell(_ text: String) -> Text { Text(text.isEmpty ? " " : text) }

    /// 收合那一行的顏色。**語氣在 Core 的 `TallyTone`**，workflow 與 agent 兩邊都經過它，
    /// 這裡只把語氣翻成顏色 —— 搬移前是兩支各自 switch 的函式，「必須一致」只是一句註解。
    ///
    /// **失敗用紅** —— 面板裡紅色已經是「壞消息」（ctx ≥ 紅門檻就是紅的），
    /// 借同一個語彙不會多開一套。
    /// ⚠️ **不可以用琥珀／黃** —— 那是「要你輸入」專屬的，
    /// 拿去表示別的東西會把整個 app 裡唯一有時限的訊號稀釋掉。
    /// 「狀態不明」用 secondary 而不是紅：它不是壞消息，它是**沒有消息**。
    private func colour(_ tone: TallyTone) -> AnyShapeStyle {
        switch tone {
        case .bad:     return AnyShapeStyle(.red)
        case .unknown: return AnyShapeStyle(.secondary)
        case .quiet:   return AnyShapeStyle(.tertiary)
        }
    }

    /// ctx 細條的顏色。門檻與「哪一級」在 Core 的 `ContextThresholds` / `ContextPressure`。
    ///
    /// ⚠️ 規矩 24（黃／琥珀只代表「要你輸入」）**唯一授權的例外就是這裡**，
    /// 理由是它抄使用者自己狀態列腳本的色階 —— 見 `ContextThresholds` 的檔頭。
    private func colour(_ pressure: ContextPressure) -> Color {
        pressure.barColour
    }

    /// 扇出先給「形狀」再給名字：一排 pip 讓你在讀到任何文字之前就知道進度。
    /// 種類標籤。⚠️ **載重的**：使用者回報「顯示成 subagent 就不知道是什麼還沒好」——
    /// 兩種子列長得不一樣但沒有一個字說得出哪個是哪個。
    private func kindBadge(_ text: String, _ colour: Color) -> some View {
        Text(text)
            .font(.system(size: 8, weight: .semibold, design: .monospaced))
            .foregroundStyle(.white)
            .padding(.horizontal, 3).padding(.vertical, 0.5)
            .background(RoundedRectangle(cornerRadius: 2.5).fill(colour))
    }

    private func ticketRow(_ tickets: RowTicketProgress) -> some View {
        HStack(spacing: 6) {
            Rectangle().fill(.quaternary).frame(width: 1).padding(.leading, 2)
            kindBadge("單", Color(red: 0.42, green: 0.36, blue: 0.84))
            Text(PanelCaption.tickets(tickets))
                .font(.system(size: 10.5, weight: .medium)).monospacedDigit().lineLimit(1)
            Spacer(minLength: 4)
        }
        // 與其他子列同高，高度估算（`PanelListLayout.detailLine`）才對得上。
        .frame(height: PanelListLayout.detailLine - 5)
    }

    private func workflowRow(_ wf: WorkflowGroup) -> some View {
        HStack(spacing: 6) {
            Rectangle().fill(.quaternary).frame(width: 1).padding(.leading, 2)
            kindBadge("WF", Color(red: 0.42, green: 0.36, blue: 0.84))
            Text(wf.latestPhase ?? "workflow")
                .font(.system(size: 10.5, weight: .medium))
            Text(wf.workflowId)
                .font(.system(size: 9, design: .monospaced)).foregroundStyle(.tertiary)
                .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            HStack(spacing: 2) {
                ForEach(0..<min(wf.total, 10), id: \.self) { i in
                    RoundedRectangle(cornerRadius: 1)
                        .fill(i < wf.finishedCount ? Color.green.opacity(0.75)
                              : Color.accentColor.opacity(0.75))
                        .frame(width: 5, height: 7)
                }
            }
            Text("\(wf.finishedCount)/\(wf.total)")
                .font(.system(size: 9.5, design: .monospaced)).monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }

    private func agentRow(_ a: AgentNode) -> some View {
        HStack(spacing: 6) {
            Rectangle().fill(.quaternary).frame(width: 1).padding(.leading, 2)
            kindBadge("AG", Color(red: 0.29, green: 0.56, blue: 0.71))
            Circle().fill(colour(a.runState)).frame(width: 4, height: 4)
            Text(a.meta.description)
                .font(.system(size: 10.5)).lineLimit(1)
            Spacer(minLength: 4)
            Text(a.meta.agentType)
                .font(.system(size: 9, design: .monospaced)).foregroundStyle(.tertiary)
                .lineLimit(1)
        }
    }

    private func colour(_ s: AgentRunState) -> Color {
        switch s {
        case .running: return .accentColor
        // ⚠️ 降調是**載重的**：這顆點是推定的，不可以畫得跟 journal 讀到的一樣篤定。
        // 判準與誤差見 `AgentActivity`（實測 0.45% 的時刻會誤判）。
        case .likelyRunning: return .accentColor.opacity(0.45)
        case .finished: return .green.opacity(0.7)
        case .unknown: return .secondary.opacity(0.45)   // 誠實標示，不假裝知道
        }
    }
}
