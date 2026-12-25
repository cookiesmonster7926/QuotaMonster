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
}
