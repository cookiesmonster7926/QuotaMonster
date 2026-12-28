import SwiftUI
import AppKit
import QuotaMonsterCore

/// `QuotaMonsterApp --render-panel <file.png>`：把面板離線渲染成 PNG。
///
/// 存在的理由：這台機器沒給終端機螢幕錄製權限，所以沒辦法截 popover 的圖。
/// `ImageRenderer` 可以在沒有視窗的情況下把 SwiftUI 畫出來，是唯一能自動檢查版面的辦法。
///
/// session 清單畫的是「面板剛打開、捲在最上面」看到的那一框（`ListViewport` 的 `offscreen`），
/// 螢幕高度上限也照 popover 的那一套夾。整份清單另外寫一張 `panel-rows.png`。
@MainActor
enum RenderPanel {
    /// `--with-usage-report`。回傳要印的說明；沒帶旗標回 nil、什麼都不做。
    static func readUsageReports(_ store: DataStore, arguments: [String]) -> String? {
        guard arguments.contains("--with-usage-report") else { return nil }
        guard !arguments.contains("--demo-accounts") else {
            return "⚠️ --with-usage-report 不能與 --demo-accounts 併用；沒有執行 claude"
        }
        guard store.preferences.usageReportOn else {
            return "⚠️ 偏好裡「每個帳號的額度報表」關著；沒有執行 claude"
        }
        store.readUsageReportsOnce()
        let accounts = store.accountBoard?.accounts ?? []
        let failed = accounts.compactMap(\.failure).map(AccountUsageCaption.text(for:))
        // 只印數量與原因，不印帳號名。
        return "額度報表：\(accounts.count) 個帳號各問一次（真的執行了 claude 的 /usage），"
            + (failed.isEmpty ? "全部拿到" : "\(failed.count) 個沒拿到：\(failed.joined(separator: "、"))")
    }

    /// 用量段的內容。這支指令不讀任何帳本：`--demo-usage <情境|off>` 給合成資料
    /// （情境同 `--render-panel-usage`，`off` ＝ 開關關掉）；沒給的話合成帳號配「ready」、
    /// 真的 store 畫「整理中」。
    private static func usageSection(_ store: DataStore, arguments: [String],
                                     synthetic: Bool) -> PanelUsageModel {
        var state = synthetic ? "ready" : "preparing"
        if let i = arguments.firstIndex(of: "--demo-usage") {
            state = arguments.count > i + 1 ? arguments[i + 1] : ""
        }
        var p = store.preferences
        if state == "off" {
            p.showsPanelUsage = false
            store.setPreferences(p, persist: false)
        }
        let usage = PanelUsageModel(store: store, feeds: nil)
        guard state != "off" else { return usage }
        guard let demo = RenderPanelUsage.section(state, unit: p.tokenUnitChoice) else {
            FileHandle.standardError.write(Data(
                "--demo-usage 認得的情境：off|\(RenderPanelUsage.scenarios.joined(separator: "|"))\n".utf8))
            exit(2)
        }
        usage.seed(summary: demo.summary, status: demo.status)
        let note = state == "preparing"
            ? "⚠️ 用量段沒有讀這台的帳本，畫的是「整理中」"
            : "⚠️ 用量段（\(state)）是**合成**的"
        FileHandle.standardError.write(Data((note + "\n").utf8))
        return usage
    }

    /// `arguments` 只有測試會自己給；渲染指令就是行程的參數。
    static func run(path: String, arguments: [String] = CommandLine.arguments) {
        // 偏好在 `DataStore.init` 就讀進來了 —— popover 會照偏好畫，
        // 所以離線渲染也要照偏好畫，否則這張圖不是「它長什麼樣」，
        // 是「它在預設值下長什麼樣」。
        // `--demo-accounts <1|2|3>` 整份換成合成資料：家目錄是暫存資料夾，
        // 這台機器的偏好、額度、歷史、session 一個都不讀。
        var demoAccounts: Int?
        if let i = arguments.firstIndex(of: "--demo-accounts") {
            guard arguments.count > i + 1,
                  let n = Int(arguments[i + 1]), DemoAccounts.counts.contains(n) else {
                FileHandle.standardError.write(Data("--demo-accounts 要接 1、2 或 3\n".utf8))
                exit(2)
            }
            demoAccounts = n
        }
        // `--demo-machines <情境>` 也整份換成合成資料（沒指定帳號數就用一個合成帳號）。
        var demoMachines: String?
        if let i = arguments.firstIndex(of: "--demo-machines") {
            let state = arguments.count > i + 1 ? arguments[i + 1] : ""
            guard DemoMachines.states.contains(state) else {
                FileHandle.standardError.write(Data(
                    "--demo-machines 認得的情境：\(DemoMachines.states.joined(separator: "|"))\n".utf8))
                exit(2)
            }
            demoMachines = state
        }
        let synthetic = demoAccounts ?? (demoMachines == nil ? nil : 1)
        let store = synthetic.map { DemoAccounts.store(count: $0, now: Date()) } ?? DataStore()
        // `--panel simple|full` 與 `--chart` 一樣只覆寫記憶體，不碰使用者的偏好檔。
        if let i = arguments.firstIndex(of: "--panel"),
           arguments.count > i + 1,
           let style = PanelStyle(rawValue: arguments[i + 1]) {
            var p = store.preferences
            p.panelStyle = style
            store.setPreferences(p, persist: false)
        }
        FileHandle.standardError.write(
            Data("面板版面：\(store.panelStyle.label)（\(store.panelStyle.rawValue)）\n".utf8))
        // `--demo-update` 塞一筆合成的「有新版」，讓那一條的版面看得到。
        if arguments.contains("--demo-update") {
            store.seedSyntheticUpdate(.available(ReleaseVersion("9.9.9")!,
                                                 url: "https://example.invalid"))
            FileHandle.standardError.write(
                Data("⚠️ 「有新版 9.9.9」那一條是**合成**的，不是真的檢查結果\n".utf8))
        }
        // `--demo-outage` 塞一筆合成的「一直問不到」。
        if arguments.contains("--demo-outage") {
            store.seedSyntheticOutage()
            FileHandle.standardError.write(
                Data("⚠️ 「更新檢查連不上」那一條是**合成**的\n".utf8))
        }
        // `--chart daily|cumulative` 只覆寫記憶體，不碰使用者的偏好檔。
        if let i = arguments.firstIndex(of: "--chart"),
           arguments.count > i + 1,
           let style = ChartStyle(rawValue: arguments[i + 1]) {
            var p = store.preferences
            p.chartStyle = style
            store.setPreferences(p, persist: false)
        }
        FileHandle.standardError.write(
            Data("圖表樣式：\(store.chartStyle.label)（\(store.chartStyle.rawValue)）\n".utf8))
        // 合成帳號那份已經讀過一次了；再讀一次會把帳號換回這台機器的。
        if synthetic == nil { store.refresh() }
        if let note = readUsageReports(store, arguments: arguments) {
            FileHandle.standardError.write(Data((note + "\n").utf8))
        }

        // `--demo-remote <狀態>` 塞一份合成的遠端機器（走真的 `RemoteTracker`，只有資料是編的）。
        if let i = arguments.firstIndex(of: "--demo-remote"),
           arguments.count > i + 1 {
            let state = arguments[i + 1]
            guard let t = DemoRemote.tracker(state, now: store.lastRefresh) else {
                FileHandle.standardError.write(Data(
                    "--demo-remote 認得的狀態：\(DemoRemote.states.joined(separator: "|"))\n".utf8))
                exit(2)
            }
            store.seedSyntheticRemote(t)
            var p = store.preferences
            p.showsRemoteSessions = true      // 沒開的話 herdr 的機器算沒勾
            store.setPreferences(p, persist: false)
            FileHandle.standardError.write(Data(
                "⚠️ 遠端機器（\(state)）是**合成**的：機器名、專案、標題都是編的\n".utf8))
        }

        // `--demo-quota <狀態>` 塞一筆合成的額度讀數。
        var syntheticQuota = false
        if let i = arguments.firstIndex(of: "--demo-quota"),
           arguments.count > i + 1 {
            let state = arguments[i + 1]
            guard let s = DemoQuota.snapshot(state, now: store.lastRefresh) else {
                FileHandle.standardError.write(Data(
                    "--demo-quota 認得的狀態：\(DemoQuota.states.joined(separator: "|"))\n".utf8))
                exit(2)
            }
            store.seedSyntheticUsage(s)
            syntheticQuota = true
            FileHandle.standardError.write(Data(
                "⚠️ 額度的 5 小時／7 天讀數（\(state)）是**合成**的；分模型那一欄仍是這台機器的\n".utf8))
        }

        let listState = PanelListState()
        if let n = demoAccounts {
            listState.synthetic = DemoSections.items("mixed", now: store.lastRefresh)
            // `--demo-featured <第幾個>`：模擬點了那個帳號的小行。
            if let i = arguments.firstIndex(of: "--demo-featured"),
               arguments.count > i + 1,
               let k = Int(arguments[i + 1]),
               let accounts = store.accountBoard?.accounts, accounts.indices.contains(k - 1) {
                listState.feature(accounts[k - 1].id)
            }
            FileHandle.standardError.write(Data(
                ("⚠️ \(n) 個帳號、百分比、session 清單、歷史全部是**合成**的\n").utf8))
        }

        if let state = demoMachines {
            DemoMachines.apply(state, to: store, now: store.lastRefresh)
            listState.synthetic = state == "off"
                ? [] : DemoSections.items("mixed", now: store.lastRefresh)
            listState.expanded = .idle
            FileHandle.standardError.write(Data(
                ("⚠️ 電腦（\(state)）、電腦名、session 清單全部是**合成**的；沒有連任何機器\n").utf8))
        }

        // `--demo-sections <情境>` 塞一份合成的 session 清單（走真的 `PanelSections` 與 view）。
        if let i = arguments.firstIndex(of: "--demo-sections") {
            let state = arguments.count > i + 1 ? arguments[i + 1] : ""
            guard let items = DemoSections.items(state, now: store.lastRefresh) else {
                FileHandle.standardError.write(Data(
                    "--demo-sections 認得的情境：\(DemoSections.states.joined(separator: "|"))\n".utf8))
                exit(2)
            }
            if let opened = DemoSections.openedWith(state, now: store.lastRefresh) {
                listState.open(with: opened)
            }
            listState.synthetic = items
            listState.showDemoPins(state, now: store.lastRefresh)
            listState.expanded = DemoSections.expansion(state)
            // 簡易版面沒有清單，只看得到釘選；沒指定 `--panel simple` 就強制完整版。
            let simple = arguments.firstIndex(of: "--panel").map {
                arguments.count > $0 + 1 && arguments[$0 + 1] == PanelStyle.simple.rawValue
            } ?? false
            var p = store.preferences
            p.panelStyle = simple ? .simple : .full
            store.setPreferences(p, persist: false)
            // ⚠️ 與 `--demo-quota` 併用時，「額度區是這台機器的」就不成立了。
            let quotaNote = syntheticQuota ? "額度區見上一行" : "額度區仍是這台機器的"
            FileHandle.standardError.write(Data(
                ("⚠️ session 清單（\(state)）是**合成**的：名稱、專案、headline、來源、ctx 都是編的；"
                 + "\(quotaNote)；版面\(simple ? "照指定的簡易版" : "強制完整版")\n").utf8))
        }

        // `--demo-refuse`：在合成清單上按一顆沒釘的圖釘；釘滿時區標旁就寫拒絕的字。
        if arguments.contains("--demo-refuse"),
           let item = listState.synthetic?.first(where: { !listState.pins.isPinned($0.id) }) {
            listState.perform(.pin(PinnedSession(item.session, title: item.title, configDir: nil)))
        }
        // `--demo-hover <標題>`：當作游標停在合成清單的那一列上（離屏沒有游標）。
        var hovered: String?
        if let i = arguments.firstIndex(of: "--demo-hover"), arguments.count > i + 1 {
            hovered = listState.synthetic?.first { $0.title == arguments[i + 1] }?.id
        }

        // `--demo-finish` 塞一筆合成的完成標記，讓那一列的版面看得到。
        // ⚠️ 合成的，不是真的 —— 下面會把這件事印出來。
        if arguments.contains("--demo-finish"),
           let first = store.sessions.first {
            // 「高度成本 0pt」是這個設計的承諾。**量它，不要宣稱它。**
            // 量的是那一列本身：完成標記會讓列換區（執行中 → 閒置），整個面板的高度本來就會變。
            func rowHeight(_ finish: SessionFinish?) -> CGFloat {
                NSHostingController(rootView: SessionRow(
                    session: first, title: store.displayName(for: first.session),
                    tree: store.trees[first.session.sessionId],
                    context: store.statusLine[first.session.sessionId],
                    finish: finish, now: store.lastRefresh,
                    contextThresholds: store.contextThresholds,
                    pinning: RowPinning(
                        session: PinnedSession(first, title: store.displayName(for: first.session),
                                               configDir: nil),
                        setAside: nil, act: { _ in })).frame(width: 356))
                    .view.fittingSize.height
            }
            let finish = SessionFinish(
                sessionId: first.session.sessionId,
                finishedAt: store.lastRefresh.addingTimeInterval(-30),
                ranFor: 724)
            let before = rowHeight(nil)
            let after = rowHeight(finish)
            store.seedSyntheticFinish(finish)
            let note = "⚠️ 第一列是**合成**的完成標記（30 秒前完成、跑了 12m 04s），不是真的\n"
                + "列高 沒有標記=\(before)pt 有標記=\(after)pt Δ=\(after - before)pt\n"
            FileHandle.standardError.write(Data(note.utf8))
            if before != after {
                FileHandle.standardError.write(Data(
                    "✘ 完成標記改變了列高 —— 那一列的三個欄位必須等高替換\n".utf8))
                exit(1)
            }
        }

        // 預設用「popover 真正會給的高度」渲染：自然高度，夾在螢幕可用高度以內（規矩 27）。
        // 傳 --height <n> 可以指定固定高度，用來看被撐開時長什麼樣。
        var visible = NSScreen.main?.visibleFrame.height
        // `--visible-height <n>` 假裝螢幕可用高度是 n，用來看矮螢幕／高螢幕怎麼分高度。
        if let i = arguments.firstIndex(of: "--visible-height"),
           arguments.count > i + 1,
           let h = Double(arguments[i + 1]) {
            visible = h
            FileHandle.standardError.write(Data(
                "⚠️ 螢幕可用高度是 --visible-height 指定的 \(h)pt，不是這台的\n".utf8))
        }
        let cap = PanelFit.cap(visibleHeight: visible)
        let usage = usageSection(store, arguments: arguments, synthetic: synthetic != nil)
        func panel(maxHeight: CGFloat?, offscreen: Bool) -> PanelView {
            var view = PanelView(store: store, listState: listState, offscreen: offscreen,
                                 maxHeight: maxHeight, usage: usage)
            // 跟出貨的面板一樣接上（`--demo-hover` 才看得到滑過的底色）；圖沒有人按。
            view.jump = SessionJump { _ in }
            return view
        }
        // 自然高度用出貨的那個版本（清單是 `ScrollView`）量。
        let natural = NSHostingController(rootView: panel(maxHeight: nil, offscreen: false))
            .view.fittingSize.height
        // 夾過的高度走展開路徑同一支：清單收到整列，可能比上限矮一些。
        var height = StatusItemController.fit(
            NSHostingController(rootView: panel(maxHeight: nil, offscreen: false)),
            visibleHeight: visible).height
        if let i = arguments.firstIndex(of: "--height"),
           arguments.count > i + 1,
           let h = Double(arguments[i + 1]) {
            height = h
        }
        FileHandle.standardError.write(Data(
            ("面板自然高度 \(natural)pt，螢幕可用高度 \(visible.map { "\($0)pt" } ?? "不知道")，"
             + "這次用 \(height)pt 渲染\n").utf8))

        // 傳 --dark 就用深色外觀渲染。使用者的面板是深色的，用淺色渲染去判斷配色
        // 會一直判錯 —— 前面已經因為這件事看走眼兩次了。
        let dark = arguments.contains("--dark")
        let renderer = ImageRenderer(content:
            panel(maxHeight: cap, offscreen: true)
                .frame(width: 380, height: height)
                .background(Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, dark ? .dark : .light)
                .environment(\.forcedHoverRow, hovered)
        )
        if dark { renderer.proposedSize = .init(width: 380, height: height) }
        renderer.scale = 2

        guard let img = renderer.nsImage,
              let tiff = img.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            print("render failed"); return
        }
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        try? png.write(to: url)
        print("面板已渲染 → \(url.path)  (\(Int(img.size.width))×\(Int(img.size.height))pt)")

        // ⚠️ **簡易版面沒有 session 清單，所以到此為止**（規矩 28：不寫使用者看不到的圖）。
        guard store.panelStyle == .full else {
            FileHandle.standardError.write(
                Data("簡易版面沒有 session 清單 —— 不另外渲染 rows。\n".utf8))
            return
        }

        // 清單整份（含要捲動才看得到的），順便把「估算高度」與「實際畫出來多高」對一次。
        let model = SessionListModel(store: store, state: listState)
        // 只畫圖，按鈕沒有人按。
        let main = MainSectionsContent(model: model, now: store.lastRefresh,
                                       contextThresholds: store.contextThresholds, act: { _ in })
        let look = CompactRowsContent(model: model, area: .look, now: store.lastRefresh,
                                      act: { _ in })
        let idle = CompactRowsContent(model: model, area: .idle, now: store.lastRefresh,
                                      act: { _ in })
        func measured(_ view: some View) -> CGFloat {
            NSHostingController(rootView: view.frame(width: 380)).view.fittingSize.height
        }
        let lists = model.lists
        if lists.mainContent > 0 {
            FileHandle.standardError.write(Data(
                ("清單（需要你＋執行中）估算 \(lists.mainContent)pt、實際 \(measured(main))pt、"
                 + "不捲動露出 \(lists.mainViewport)pt\n").utf8))
        }
        func report(_ name: String, _ count: Int, _ view: some View) {
            let block = PanelListLayout.idleList(rows: count)
            guard block.content > 0 else { return }
            FileHandle.standardError.write(Data(
                ("\(name)精簡列 估算 \(block.content)pt、實際 \(measured(view))pt、"
                 + "不捲動露出 \(block.natural)pt\n").utf8))
        }
        report("可以看", model.sections.look.count, look)
        report("閒置", model.sections.idle.count, idle)

        // 一行只能寫一區「收合」，這張圖兩區都攤開，所以照收合的寫法畫那一行。
        let all = VStack(spacing: 0) {
            if lists.mainContent > 0 { main }
            if lists.summary > 0 {
                CombinedSummaryRow(model: model, expanded: .nothing) { _ in }
                look
                idle
            }
        }
        .padding(.top, 12)
        .frame(width: 380)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.colorScheme, dark ? .dark : .light)

        let r2 = ImageRenderer(content: all)
        r2.scale = 2
        if let i2 = r2.nsImage, let t2 = i2.tiffRepresentation,
           let b2 = NSBitmapImageRep(data: t2),
           let p2 = b2.representation(using: .png, properties: [:]) {
            let u2 = url.deletingLastPathComponent()
                .appendingPathComponent("panel-rows.png")
            try? p2.write(to: u2)
            print("整份 session 清單已渲染 → \(u2.path)  (\(Int(i2.size.width))×\(Int(i2.size.height))pt)")
        }
    }
}
