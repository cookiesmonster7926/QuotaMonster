import Foundation

/// 面板額度區塊那兩段字：**這個數字為什麼是這個數字，或為什麼沒有數字。**
///
/// ### 為什麼在 Core
/// `QuotaMonsterApp` 沒有測試（它碰 AppKit），而這裡的風險全在字串上 ——
/// 尤其是「叫一個已經裝好 tee 的人再去裝一次」這種謊。
/// 放在這裡，「tee 有在寫就不准說沒裝」是一個 `#expect`，不是一句承諾。
///
/// ### ⚠️ `~/.claude.json` 不會自己更新
/// 〔實測，單一機器〕那個檔案一直被 Claude Code 重寫（mtime 是當下），但
/// `cachedUsageUtilization.fetchedAtMs` 可以凍好幾天，整個欄位也可以不在。
/// 執行過 `/usage` 之後它又出現，`fetchedAtMs` 就是執行的時間 ——
/// 〔推論，時間吻合〕是 `/usage` 寫的。
///
/// 後果：不能指望它。現在的來源是兩個：每個帳號的額度報表
/// （偏好可關）與 statusline tee。文案不可以把 tee 講成「可選的加強」，
/// 也不可以說它是唯一的來源。
///
/// ### 為什麼拆成兩個函式
/// 角落那行註腳右對齊、10pt，塞得下的預算很小（見 `OutlookCaption` 檔頭那段
/// 寬度預算的實測）。一行安裝指令塞進去會把註腳擠到看不清楚。
/// 所以註腳保持短，指令走 `setupHint`，由面板放在額度欄位底下的空位。
public enum UsageSourceCaption {

    /// 角落那一行。**短。**
    public static func text(usage: UsageSnapshot?, source: UsageSource?,
                            statusLinePayloadCount: Int) -> String {
        guard let usage else {
            // ⚠️ 這裡原本只回「無讀數」，而那是新使用者第一眼唯一看得到的東西。
            return statusLinePayloadCount > 0
                ? "無讀數 · tee 有在寫，但那些 payload 還沒帶到額度"
                : "無讀數 · 沒裝 statusline tee"
        }

        let age: String
        switch usage.freshness {
        case .live:          age = "剛更新"
        case .aging(let m):  age = "\(m) 分鐘前"
        case .expired:       age = "已過期"
        }

        switch source {
        case .statusLine:
            // ⚠️ 不宣稱原因。`.expired` 可能是「超過一小時」，也可能是「年紀不知道」
            // （沒有錨點、沒有見證）—— 兩者都只說得出「沒看到一小時內的新讀數」。
            return usage.freshness == .expired ? "\(age) · 沒看到一小時內的新讀數" : age
        case .claudeJSON:
            guard usage.freshness == .expired else { return "\(age) · 來自 ~/.claude.json" }
            // ⚠️ tee 明明一秒前才寫過檔，卻說「沒裝 statusline tee」是最糟的謊：
            // 使用者會去重裝一個已經裝好的東西。
            return statusLinePayloadCount > 0
                ? "\(age) · tee 有在寫，但那些 payload 還沒帶到額度"
                : "\(age) · 沒裝 statusline tee，這份快取不會即時更新"
        case nil:
            return age
        }
    }

    /// 額度欄位底下的空狀態提示。**只有在使用者真的該動手時才回非 nil。**
    ///
    /// 「該動手」＝快取目錄裡一個 payload 都沒有，而且沒有東西可看：
    /// 額度報表開著時是「一個數字都沒有」（報表舊了會自己再問，不是安裝問題）；
    /// 關著時是「沒有任何活的讀數」。
    /// 只要 tee 有在寫，就一律回 nil —— 那時候問題不在安裝，叫他重裝只會更糟。
    /// - Parameter usageReportOn: 偏好裡「每個帳號的額度報表」。
    /// - Parameter hasRowReading: 任何帳號的任何一列有數字（分模型列不在 `usage` 裡）。
    /// - Parameter installCommand: 要印給使用者照做的那一行。
    ///
    ///   ⚠️ **由呼叫端給，Core 不可以自己編。**〔code review 2026-09-22〕
    ///   這裡原本寫死「`bash scripts/install_statusline_tee.sh --apply`」——
    ///   那是 repo 相對路徑，而**下載 DMG 的人沒有 repo**（實測 `.app` 裡
    ///   只有 `AppIcon.icns`）。新使用者唯一會看到的指引因此不可執行。
    ///
    ///   修法是把 `scripts/` 打進 bundle，由 App 層解析出真正的絕對路徑。
    ///   Core 不知道 bundle 是什麼，所以那個字串只能從外面進來。
    public static func setupHint(usage: UsageSnapshot?, source: UsageSource?,
                                 statusLinePayloadCount: Int,
                                 installCommand: String,
                                 usageReportOn: Bool, hasRowReading: Bool) -> String? {
        guard statusLinePayloadCount == 0 else { return nil }
        if usageReportOn, usage != nil || hasRowReading { return nil }
        let hasLiveReading = usage != nil && usage?.freshness != .expired
        guard !hasLiveReading else { return nil }
        return "額度數字有兩個來源：偏好裡的「每個帳號的額度報表」與 statusline tee"
             + "。安裝 tee：\(installCommand)"
    }
}
