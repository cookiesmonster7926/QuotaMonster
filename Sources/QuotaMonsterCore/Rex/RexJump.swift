import Foundation

/// 連在本機 Rex server 上的一個 client（`rex client ls --json` 的一筆）。
///
/// ⚠️ client id 重連會變：每次要切之前重新列，不可以留著。
public struct RexClient: Equatable, Sendable {
    public let id: String
    /// `info.kind`：`app`、`cli`…。nil ＝ 它沒說。
    public let kind: String?
    /// 它掛著的那些 session。
    public let sessionIds: [String]
    /// 連線走 unix socket ＝ 就在這台電腦上〔實測，Rex 1.0.2：本機 `unix`，別台連過來 `tailscale`〕。
    /// 沒說也當成不是：切到別台裝置的畫面比不切更糟。
    public let isLocal: Bool

    public init(id: String, kind: String?, sessionIds: [String], isLocal: Bool) {
        self.id = id
        self.kind = kind
        self.sessionIds = sessionIds
        self.isLocal = isLocal
    }

    /// - Returns: nil ＝ 整份讀不懂。**不是「沒有 client」。**
    public static func parseList(_ data: Data) -> [RexClient]? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let entries = root["clients"] as? [Any] else { return nil }
        return entries.compactMap { entry in
            guard let d = entry as? [String: Any], let id = d["client_id"] as? String else { return nil }
            return RexClient(id: id,
                             kind: (d["info"] as? [String: Any])?["kind"] as? String,
                             sessionIds: (d["session_ids"] as? [Any])?.compactMap { $0 as? String } ?? [],
                             isLocal: (d["principal"] as? [String: Any])?["transport"] as? String == "unix")
        }
    }
}

/// 要切到哪裡。只有 `RexJump.plan` 建得出來，三個識別碼都驗過形狀。
public struct RexJumpTarget: Equatable, Sendable {
    public let clientId: String
    public let sessionId: String
    public let windowId: String
}

/// 為什麼不切（停在「Rex 已在前面」）。
public enum RexJumpStay: Equatable, Sendable {
    /// 掃描沒有結果。
    case noScan
    /// pid 對不到唯一的一個 pane。
    case unmatched(RexUnmatched)
    /// 那個 block 不在任何分頁裡。
    case noWindow
    /// `client ls` 失敗或讀不懂。
    case noClientList
    /// 沒有任何 Rex app 掛著那個 session。
    case noApp
    /// 兩個以上的 app 掛著它 —— 不猜。
    case severalApps
    /// 識別碼的形狀不對，不放進參數。
    case malformedId
}

public enum RexJumpPlan: Equatable, Sendable {
    case select(RexJumpTarget)
    case stay(RexJumpStay)
}

/// 「跳過去」切到那個 session 的分頁：判斷在這裡，執行在 App 的 `RexJumper`。
///
/// ⚠️ 這是這個 app 唯一會改 Rex 畫面的指令（`session.select`），只在使用者按下「跳過去」時用。
/// 需要 Rex 的 Remote Control 開著（預設關）〔文件說 `rex skill show`〕；被拒絕就算了，不改設定。
public enum RexJump {

    public static let clientListArguments = [
        "--autostart=false", "--timeout", "3s", "client", "ls", "--json",
    ]

    /// 這次「跳過去」叫到前面的是不是 Rex。
    public static func applies(to plan: ActivationPlan) -> Bool {
        guard case .bundle(let id) = plan else { return false }
        return id == SessionOrigin.rex.activationBundleId
    }

    /// - Parameters:
    ///   - pid: 要跳去的那個 session。
    ///   - scan: **按下去之後**重掃的結果（分頁可能搬走了）。
    public static func plan(pid: Int32, scan: RexScan?, clients: [RexClient]?) -> RexJumpPlan {
        guard let scan else { return .stay(.noScan) }
        let match = RexPaneMatch.match(pids: [pid], scan: scan)
        guard let pane = match.panes[pid] else {
            return .stay(.unmatched(match.unmatched[pid] ?? .noRecord))
        }
        guard let windowId = pane.windowId else { return .stay(.noWindow) }
        guard let clients else { return .stay(.noClientList) }
        let apps = clients.filter {
            $0.kind == "app" && $0.isLocal && $0.sessionIds.contains(pane.sessionId)
        }
        guard let app = apps.first else { return .stay(.noApp) }
        guard apps.count == 1 else { return .stay(.severalApps) }
        guard isIdentifier(app.id, "client:"), isIdentifier(pane.sessionId, "session:"),
              isIdentifier(windowId, "window:") else { return .stay(.malformedId) }
        return .select(RexJumpTarget(clientId: app.id, sessionId: pane.sessionId, windowId: windowId))
    }

    public static func selectArguments(_ target: RexJumpTarget) -> [String] {
        ["--autostart=false", "--timeout", "3s", "-C", target.clientId, "do", "session.select",
         "session_id=\(target.sessionId)", "window_id=\(target.windowId)"]
    }

    /// `prefix` 後面只有十六進位與 `-`。
    private static func isIdentifier(_ value: String, _ prefix: String) -> Bool {
        guard value.hasPrefix(prefix), value.utf8.count <= 128 else { return false }
        let rest = value.utf8.dropFirst(prefix.utf8.count)
        return !rest.isEmpty && rest.allSatisfy { c in
            (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(c)
                || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains(c)
                || (UInt8(ascii: "A")...UInt8(ascii: "F")).contains(c)
                || c == UInt8(ascii: "-")
        }
    }
}
