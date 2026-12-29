import Foundation

/// 問 Rex（終端機）的那一句話：唯讀掃描腳本、argv、去哪裡找 `rex`。
///
/// ### 為什麼是一支腳本
/// 一個 `rex do` 行程把整台掃完約 0.1 秒；每個呼叫各開一個行程要 2–3 秒〔實測 Rex 1.0.1，高負載下〕。
///
/// ### ⚠️ 只讀
/// `rex do` 的腳本什麼都做得到（開分頁、送字、切畫面）。腳本裡只有四個讀取方法，
/// 由 `RexCommandTests` 守著。
///
/// ⚠️ 用 `session.attach_all`，**不是** `session.attach`：`attach` 會讓這條連線成為那個 session
/// 的 client（server 會廣播 client_connected、list_clients 看得到）；`attach_all` 不加入任何 session、
/// 不在 list_clients、不能 own block，但一樣能呼叫每個 session 的方法
/// 〔文件說 `rex api describe session.attach_all`〕。
/// 〔實測 Rex 1.0.1〕呼叫之後腳本的 `rex.client_id` 仍是 nil、連線中的 client 數不變。
///
/// ⚠️ 只帶回對 session 用得到的欄位。`title`／`msg` 是使用者的內容，腳本裡就丟掉。
public enum RexCommand {

    /// Lua（`rex do -e`）。回傳 `{host_id, sessions, blocks[], failed}`，由 `RexScan.parse` 讀。
    public static let scanScript = """
    local status, e1 = rex.call("server.status")
    if not status then error("server.status: " .. tostring(e1), 0) end
    local list, e2 = rex.call("session.attach_all", { event_scope = "session" })
    if not list then error("session.attach_all: " .. tostring(e2), 0) end
    local blocks, sessions, failed = {}, 0, 0
    for _, s in ipairs(list.sessions or {}) do
      sessions = sessions + 1
      local found = rex.call("session.list_blocks", { session_id = s.session_id })
      if not found then failed = failed + 1 end
      for _, b in ipairs(found and found.blocks or {}) do
        if b.creator_name == nil or b.creator_name == "com.superlogical.terminal" then
          local st = rex.call("com.superlogical.terminal.program_status",
                              { session_id = s.session_id, block_id = b.block_id })
          if not st then failed = failed + 1 end
          local records = {}
          for _, r in ipairs(st and st.records or {}) do
            records[#records + 1] = { state = r.state, kind = r.kind, id = r.id, app = r.app,
              updated_at = r.updated_at, owner = r.owner and { pid = r.owner.pid } }
          end
          blocks[#blocks + 1] = { session_id = s.session_id, window_id = b.window_id,
            block_id = b.block_id, host_id = b.host_id, records = records }
        end
      end
    end
    return { host_id = status.host_id, sessions = sessions, blocks = blocks, failed = failed }
    """

    /// ⚠️ `--autostart=false`：預設是 true，沒有 server 時會**自己啟動一個**〔文件說 `--help`〕。
    public static let scanArguments = [
        "--autostart=false", "--timeout", "3s", "do", "-e", scanScript, "--json",
    ]

    /// 整個行程最多等多久（`--timeout` 只管單一請求）。
    public static let timeout: TimeInterval = 5

    /// 給 rex 子行程的環境：拿掉 `REX_*`。
    ///
    /// GUI app 本來就沒有；從 Rex 的 pane 裡啟動時 `REX_SERVER` 可能指到別台機器，
    /// 而這裡只看本機。
    public static func environment(from all: [String: String]) -> [String: String] {
        all.filter { !$0.key.hasPrefix("REX_") }
    }

    /// 去哪裡找 rex。第一個存在而且可執行的就是它；一個都沒有 ＝ 沒裝 Rex。
    ///
    /// ⚠️ **不找 `/opt/homebrew/bin`、`/usr/local/bin`**：那裡叫 `rex` 的可能是別的工具
    /// （例如 Perl 的自動化工具 Rex），拿這組參數去執行它後果不明〔推論〕。
    public static func candidatePaths(home: URL) -> [URL] {
        [home.appendingPathComponent("Library/Application Support/com.superlogical.rex/RexServer"
                                     + "/Versions/Current/Rex Server.app/Contents/MacOS/rex"),
         URL(fileURLWithPath: "/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex")]
    }

    // ── 別台機器 ───────────────────────────────────────────────

    /// 主機清單（本機指令，不連任何機器〔實測 7 台 0.03 秒〕）。
    public static let hostsArguments = ["--autostart=false", "hosts", "--json"]

    /// 連一台遠端最多等多久（整個行程）。
    public static let remoteTimeout: TimeInterval = 15

    /// 能不能拿去給 `-S`：`https://`、有主機名、沒有帳密、整串只有可見的 ASCII（沒有空白與控制字元）。
    /// 開頭固定是 `https://`，所以不會被當成旗標。
    public static func isValidHttpsAddress(_ address: String) -> Bool {
        guard address.hasPrefix("https://"), address.utf8.count <= 512,
              address.unicodeScalars.allSatisfy({ (0x21...0x7E).contains($0.value) }),
              let parts = URLComponents(string: address),
              parts.user == nil, parts.password == nil,
              let host = parts.host, !host.isEmpty, !host.hasPrefix("-") else { return false }
        return host.unicodeScalars.allSatisfy { u in
            (u >= "a" && u <= "z") || (u >= "A" && u <= "Z") || (u >= "0" && u <= "9")
                || u == "." || u == "-" || u == ":" || u == "[" || u == "]"
        }
    }

    /// 在 `address` 那台上跑唯讀腳本。
    ///
    /// ⚠️ **只收 https 位址，不收標籤與 `ssh://`**：經 ssh 連線時，對方沒有 server 的話 Rex 會替他
    /// 啟動一個〔文件說 `rex skill show`〕，而用標籤連時 ssh 是後備。清單裡有別人的共用機器，
    /// 這個 app 不可以在別人的機器上啟動任何東西。
    ///
    /// 給 https 位址時 Rex 不會自己改走 ssh〔實測 Rex 1.0.1〕：對一台同時有 https 與 ssh 位址的
    /// 主機，讓 https 連不上，PATH 裡的假 `ssh` 沒有被叫到；直接給 `ssh://` 時有。
    ///
    /// - Returns: nil ＝ 不是合格的位址，不可以執行。
    public static func remoteScanArguments(address: String) -> [String]? {
        guard isValidHttpsAddress(address) else { return nil }
        return ["--autostart=false", "--timeout", "8s", "-S", address, "do", "-e", remoteScanScript, "--json"]
    }

    /// 別台機器用的腳本：與 `scanScript` 一樣只讀，多帶回 claude-code 紀錄的標題與那個終端機的標題
    /// （`com.superlogical.terminal.title`，只問有 claude-code 的 block）。別的程式的標題不帶。
    ///
    /// ⚠️ 本機那支不帶標題（app 自己讀得到），所以兩支分開寫、不共用。
    public static let remoteScanScript = """
    local status, e1 = rex.call("server.status")
    if not status then error("server.status: " .. tostring(e1), 0) end
    local list, e2 = rex.call("session.attach_all", { event_scope = "session" })
    if not list then error("session.attach_all: " .. tostring(e2), 0) end
    local blocks, sessions, failed = {}, 0, 0
    for _, s in ipairs(list.sessions or {}) do
      sessions = sessions + 1
      local found = rex.call("session.list_blocks", { session_id = s.session_id })
      if not found then failed = failed + 1 end
      for _, b in ipairs(found and found.blocks or {}) do
        if b.creator_name == nil or b.creator_name == "com.superlogical.terminal" then
          local st = rex.call("com.superlogical.terminal.program_status",
                              { session_id = s.session_id, block_id = b.block_id })
          if not st then failed = failed + 1 end
          local records, claude = {}, false
          for _, r in ipairs(st and st.records or {}) do
            local record = { state = r.state, kind = r.kind, id = r.id, app = r.app,
              updated_at = r.updated_at, owner = r.owner and { pid = r.owner.pid } }
            if r.app == "claude-code" then
              claude = true
              record.title = r.title
            end
            records[#records + 1] = record
          end
          local block_title = nil
          if claude then
            local t = rex.call("com.superlogical.terminal.title",
                               { session_id = s.session_id, block_id = b.block_id })
            block_title = t and t.title
          end
          blocks[#blocks + 1] = { session_id = s.session_id, window_id = b.window_id,
            block_id = b.block_id, host_id = b.host_id, records = records, title = block_title }
        end
      end
    end
    return { host_id = status.host_id, sessions = sessions, blocks = blocks, failed = failed }
    """
}
