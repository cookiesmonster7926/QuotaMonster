import Foundation

/// 一筆額度讀數是從哪裡來的。UI 要據此說明它為什麼新、或為什麼舊。
public enum UsageSource: Equatable, Sendable {
    /// `~/.claude.json` 的 `cachedUsageUtilization`。Claude Code 自己維護，
    /// 寫入端有硬性 5 分鐘節流，而且實測可以整整 16 小時不更新。
    case claudeJSON
    /// statusline tee 的快取。跟著 API 回應走，秒級。
    case statusLine
}

/// 選中的那一筆，連同它的出處。
public struct SelectedUsage: Equatable, Sendable {
    public let snapshot: UsageSnapshot
    public let source: UsageSource
    /// 這個年紀有沒有根據。false ＝ 狀態列沒有錨點也沒有見證，年紀只是檔案時間 ——
    /// 閒置的 session 一直重寫就永遠看起來很新。
    public let grounded: Bool

    public init(snapshot: UsageSnapshot, source: UsageSource, grounded: Bool) {
        self.snapshot = snapshot
        self.source = source
        self.grounded = grounded
    }
}

/// 在兩個額度來源之間挑一個。
///
/// **整筆快照只能有一個來源，不做欄位層級的合併。** 這是刻意的：
/// 兩邊的 `five_hour` 可能屬於**不同的窗口**（一邊已經重置、一邊還沒），
/// 把它們拼進同一列會產生一組互相矛盾、但看起來完全正常的數字。
/// 少一個數字（顯示「—」）是誠實的，湊一個數字不是。
///
/// 代價：選了 statusline 就沒有 per-model 窗口（那個來源根本不提供
/// `seven_day_opus` / `seven_day_sonnet`，二進位 `U$o` 只組三個窗口）。
/// 實測這個帳號的 per-model 窗口本來就全是 null，所以沒有實際損失。
///
/// ### statusline 的多份 payload 怎麼挑
/// 每一拍從當下的 payload 重新推，不存磁碟、不看方案名稱：
///   1. 每份算一個**有效時間**（`effectiveTime`）：這組數字的年紀從哪裡算。
///   2. 剔除被更晚的讀數推翻的（`overturns`）。
///   3. 剩下的裡面，年紀有根據（錨點或見證）而且還沒過期（60 分鐘內）的優先，
///      挑其中有效時間最新的；一份都沒有時，看全部的有效時間。
public enum UsageSourceSelector {

    /// - Parameters:
    ///   - statusLine: 快取目錄裡的所有 payload。額度是**帳號層級**的，
    ///     所以哪個 session 寫的都一樣，只取其中一份。
    ///   - witnessed: sessionId → 親眼看到它的數字變了時推得的年紀下界（`ReadingWitness`）。
    ///     一次性的讀取沒有這種證據，傳空的。⚠️ 刻意不給預設值。
    /// - Returns: 兩邊都沒有可用讀數時回 nil。**絕不回一個全 0 的快照** ——
    ///   0% 和「不知道」在視覺上必須不同。
    public static func pick(claudeJSON: UsageSnapshot?,
                            statusLine: [StatusLinePayload],
                            witnessed: [String: Date],
                            now: Date) -> SelectedUsage? {
        // 兩個窗口都沒有數字的快照不是一筆讀數，不可以拿它的時間去贏過 statusline。
        let claudeJSON = claudeJSON.flatMap { $0.fiveHour == nil && $0.sevenDay == nil ? nil : $0 }

        let remaining = statusLine.filter { a in
            !statusLine.contains { b in overturns(b, a, witnessed: witnessed) }
        }
        let usable = remaining.filter(\.hasAnyWindow)   // 只有 context 壓力的 payload 不算額度來源
        // 兩階挑選。沒有錨點也沒有見證的檔案時間可能只是閒置 session 在重寫，所以只要
        // 有一份年紀有根據、而且還沒過期的讀數，它就優先（畫面上標它的年紀）；沒有這種
        // 讀數時才看全部的有效時間，剛開、還沒對話的 session 仍然挑得到。
        // 代價：剛開、還沒講話的分頁，最多 60 分鐘會輸給較舊但標了年紀的讀數。
        let grounded = usable.filter { p in
            groundedTime(p, witnessed: witnessed).map {
                ClaudeJSONUsageReader.freshness(fetchedAt: $0, now: now) != .expired
            } ?? false
        }
        let fromStatusLine = (grounded.isEmpty ? usable : grounded)
            .max { isOlder($0, $1, witnessed: witnessed) }
            .map { picked in
                // 「沒有 5 小時窗口」是一個主張，要全部成立才說：挑中的有錨點或有見證、
                // 剩下的（含挑中的）沒有一份提過 `five_hour`、另一個來源也沒有。
                // 還有一條「不是 `.expired`」在 `snapshot` 裡。
                //
                // ⚠️〔讀碼〕已知限制：`~/.claude.json` 裡剛過期的 `five_hour` 讀出來就是
                // nil，沒有「提過」這個訊號，這裡可能誤報（repo 記載那個來源已不再更新）。
                let isGrounded = groundedTime(picked, witnessed: witnessed) != nil
                return SelectedUsage(
                    snapshot: snapshot(from: picked,
                                       time: effectiveTime(picked, witnessed: witnessed),
                                       noFiveHourAnywhere: isGrounded
                                           && !remaining.contains(where: \.mentionsFiveHour)
                                           && claudeJSON?.fiveHour == nil,
                                       now: now),
                    source: .statusLine, grounded: isGrounded)
            }
        // `fetchedAtMs` 是寫進檔案的讀取時間，算有根據。
        let fromClaudeJSON = claudeJSON.map {
            SelectedUsage(snapshot: $0, source: .claudeJSON, grounded: true)
        }

        switch (fromStatusLine, fromClaudeJSON) {
        case (nil, nil):
            return nil
        case (let s?, nil):
            return s
        case (nil, let c?):
            return c
        case (let s?, let c?):
            // 過期的不可以贏過沒過期的；兩邊同級才比誰新。
            let sExpired = s.snapshot.freshness == .expired
            let useStatusLine = sExpired == (c.snapshot.freshness == .expired)
                ? s.snapshot.fetchedAt > c.snapshot.fetchedAt
                : !sExpired
            return useStatusLine ? s : c
        }
    }

    /// 有根據的年紀：錨點與見證取比較新的。兩者都沒有是 nil。
    ///
    /// 見證是某一拍的檔案時間；時鐘往回撥的話它會落在這一拍的檔案時間之後，
    /// 而數字不可能比寫下它的檔案還晚量到，所以夾住。
    private static func groundedTime(_ p: StatusLinePayload,
                                     witnessed: [String: Date]) -> Date? {
        let seen = p.sessionId.flatMap { witnessed[$0] }.map { min($0, p.capturedAt) }
        return [p.numbersAnchoredAt, seen].compactMap { $0 }.max()
    }

    /// 這份 payload 的數字年紀從哪裡算。nil 是**不知道**。
    ///
    ///   - 有錨點或見證 → 兩者取比較新的。閒置的 session 也一直重寫快取，數字卻是舊的
    ///     〔實測 2026-12-26〕：檔案時間相差 20 秒內的 12 份快取，
    ///     7 天百分比是 8、23、25、22、26、18……。
    ///   - 都沒有、但帶著還活著的 `five_hour` → 檔案時間。年紀被 5 小時窗口夾住；
    ///     留給剛開、還沒對話的 session 與停用提示快取的人。
    ///   - 其餘 → nil。
    ///
    /// ⚠️ 已知限制：第二條仍然是拿檔案時間當年紀。沒有任何一份有「沒過期的錨點或見證」
    /// 時，一個沒有錨點、一直重寫的閒置分頁會贏、把舊數字顯示成 live〔審查已重現〕；
    /// 它的有效時間永遠很新，`overturns` 也剔不掉它。後果不只是數字舊：門檻通知會
    /// 重複發，換過帳號的話舊帳號的數字可能回來。
    private static func effectiveTime(_ p: StatusLinePayload,
                                      witnessed: [String: Date]) -> Date? {
        groundedTime(p, witnessed: witnessed) ?? (p.fiveHour != nil ? p.capturedAt : nil)
    }

    /// 有效時間舊的排前面；不知道的排最前面。相同時比檔案寫入時間。
    private static func isOlder(_ a: StatusLinePayload, _ b: StatusLinePayload,
                                witnessed: [String: Date]) -> Bool {
        let x = effectiveTime(a, witnessed: witnessed) ?? .distantPast
        let y = effectiveTime(b, witnessed: witnessed) ?? .distantPast
        return x == y ? a.capturedAt < b.capturedAt : x < y
    }

    /// `b` 是否證明 `a` 是另一個帳號（或另一個方案）的舊數字。
    ///
    /// `b` 在 `a` 那個 5 小時窗口進行中、由更晚的 API 回應量到，卻完全沒有 5 小時窗口。
    /// 同一個帳號不可能這樣，所以帳號或方案換了。
    ///
    /// `b` 一個活的窗口都沒有的話，它什麼額度都沒量到，不能拿來推翻別人。
    /// `a` 沒有 `resets_at` 時算不出窗口起點，不剔除。
    ///
    /// ⚠️〔讀碼〕已知限制：剔除只影響 `hasNoFiveHourWindow`，不影響挑哪一份改標。
    /// 能推翻 `a` 的 `b` 時間一定晚於 `a`，挑選本來就不會挑到 `a`。
    private static func overturns(_ b: StatusLinePayload, _ a: StatusLinePayload,
                                  witnessed: [String: Date]) -> Bool {
        guard let resetsAt = a.fiveHour?.resetsAt,
              let aTime = effectiveTime(a, witnessed: witnessed),
              b.hasAnyWindow, !b.mentionsFiveHour, let bTime = b.numbersAnchoredAt
        else { return false }
        return bTime > aTime && bTime > resetsAt.addingTimeInterval(-UsagePace.fiveHour)
    }

    /// 新鮮度沿用 `ClaudeJSONUsageReader` 的 300 秒 / 3600 秒門檻，不發明第四種狀態。
    ///
    /// ### ⚠️ 這裡原本有一段被實測推翻的推論
    /// 原註解寫：「這對 statusline 來說是保守的 —— 這個來源是**事件驅動**的，
    /// 會讓額度數字變大的活動，本身就是會觸發重新寫入的活動。」
    /// **那個方向不成立。** 〔實測，讀 Claude Code 2.1.277 的二進位〕payload 的
    /// `rate_limits` 不是每次渲染去問來的，是從行程記憶體的 `Eu.rawUtilization` 重發：
    /// ```
    /// function k2(){return xPr(Eu.rawUtilization)}
    /// function u0t(e,n){let r=n/1000;return IZ(e)&&e.resets_at>r&&e.resets_at<r+31536000}
    /// ```
    /// 而那個欄位**只有 API 回應才會更新**。渲染由 UI 事件觸發，可以完全不帶新的回應 ——
    /// 於是檔案很新、數字很舊，我們卻拿檔案 mtime 當那組數字的年紀。
    /// 年紀現在由 `effectiveTime` 回答。
    ///
    /// 沒有有效時間時降成 `.expired`，是刻意重用既有狀態：Sources 裡有很多地方在問
    /// `.expired`（不上色、不預測、不發通知、降調），新增一個 case 會讓那些地方
    /// **靜靜地**把它當成可信 —— 那正是這個 bug 本來的樣子。
    ///
    /// ### ⚠️ 「沒有 5 小時窗口」仍可能說錯
    /// `u0t` 是**逐窗口**過濾的〔讀碼 2.1.277、2.1.331〕：窗口一重置，之後渲染的
    /// payload 連 `five_hour` 這個鍵都沒有，跟「方案沒有這個窗口」長得一樣。
    /// 〔推論，未實測〕有 5 小時窗口的帳號在重置後、下一次回應前，如果快取裡沒有
    /// 任何一份還寫著舊窗口，這裡會說它沒有 —— 最長到有效時間滿 3600 秒為止。
    private static func snapshot(from p: StatusLinePayload, time: Date?,
                                 noFiveHourAnywhere: Bool, now: Date) -> UsageSnapshot {
        let freshness = time.map { ClaudeJSONUsageReader.freshness(fetchedAt: $0, now: now) }
            ?? .expired
        return UsageSnapshot(
            fiveHour: p.fiveHour,
            sevenDay: p.sevenDay,
            perModel: [:],
            freshness: freshness,
            // 不知道年紀時只剩檔案時間可報；它已經是 `.expired`。
            fetchedAt: time ?? p.capturedAt,
            hasNoFiveHourWindow: noFiveHourAnywhere && freshness != .expired)
    }
}
