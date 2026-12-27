import Foundation

/// 工單看板（ticket-board mod）寫出來的一份 session 紀錄。
///
/// 格式的權威是 mod 的 `hooks/lib/share.ts`（`serialize`／`parse`）。app 自己保存的紀錄
/// 也用同一個格式，所以讀寫只有這一處。時間一律是毫秒，跟檔案裡一樣，不做換算。

public enum BoardTicketStatus: String, Equatable, Sendable {
    case running, completed, failed, unknown
}

public struct BoardTicket: Equatable, Sendable {
    public var id: String
    public var description: String
    /// 這張工單沒有名字，`description` 是 mod 填的固定字。
    public var isUnnamed: Bool
    public var type: String
    public var model: String?
    public var status: BoardTicketStatus
    public var calls: Int?
    public var tokens: Int?
    public var wroteFiles: Bool
    public var startMs: Double
    public var endMs: Double?
}

public struct BoardSession: Equatable, Sendable {
    public var sessionId: String
    public var atMs: Double
    public var project: String?
    public var branch: String?
    public var callLimit: Double
    public var tokenLimit: Double
    public var tickets: [BoardTicket]

    /// 看板一份檔最多幾張（mod `tracker.ts` 的 `MAX_TICKETS`）。
    static let boardTicketCap = 200
    /// 字串長度上限（以 code point 計；mod `share.ts` 的 `MAX_DESCRIPTION`／`MAX_SHORT`）。
    private static let maxDescription = 500
    private static let maxShort = 200
    /// 超過就當不知道（mod `share.ts` 的 `MAX_COUNT`）。
    private static let maxCount = 1e12
    /// 那份檔沒寫或寫壞上限時用的值（mod `limits.ts` 的 `DEFAULT_LIMITS` 與下限）。
    private static let defaultCallLimit = 60.0
    private static let defaultTokenLimit = 200_000.0

    /// 解析看板的共用檔。內容不可信：整份不可用回 nil，壞的那一張丟掉。永不丟錯。
    public static func parse(_ data: Data, fileSessionId: String) -> BoardSession? {
        decode(data, fileSessionId: fileSessionId, cap: boardTicketCap)?.session
    }

    /// `dropped` 是被丟掉的工單張數：保存端靠它分辨「舊紀錄完整」與「讀得不完整」。
    static func decode(_ data: Data, fileSessionId: String,
                       cap: Int?) -> (session: BoardSession, dropped: Int)? {
        guard isSessionId(fileSessionId),
              let d = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              number(d["v"]) == 1,
              d["sessionId"] as? String == fileSessionId,
              let at = number(d["at"]), at > 0,
              let raw = d["tickets"] as? [Any]
        else { return nil }

        var tickets: [BoardTicket] = []
        var seen = Set<String>()
        for item in raw {
            guard let t = ticket(item), seen.insert(t.id).inserted else { continue }
            tickets.append(t)
        }
        let dropped = raw.count - tickets.count
        if let cap, tickets.count > cap {
            // 開始時間最新的幾張；同時間的留陣列後面的；留下來的維持原順序
            let keep = Set(tickets.indices.sorted {
                (tickets[$0].startMs, $0) > (tickets[$1].startMs, $1)
            }.prefix(cap))
            tickets = tickets.indices.filter(keep.contains).map { tickets[$0] }
        }

        let origin = d["origin"] as? [String: Any]
        let project = (origin?["project"] as? String).map { clean($0, maxShort) }
        let branch = (origin?["branch"] as? String).map { clean($0, maxShort) }
        let limits = d["limits"] as? [String: Any]
        let calls = limit(limits?["calls"]).map { $0.rounded(.down) }
        let tokens = limit(limits?["tokens"])

        let session = BoardSession(
            sessionId: fileSessionId,
            atMs: at,
            project: project.flatMap { $0.isEmpty ? nil : $0 },
            branch: branch.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 },
            callLimit: calls.flatMap { $0 >= 1 ? $0 : nil } ?? defaultCallLimit,
            tokenLimit: tokens.flatMap { $0 >= 8 ? $0 : nil } ?? defaultTokenLimit,
            tickets: tickets)
        return (session, dropped)
    }

    /// 寫回同一個格式。鍵排序固定，同樣的內容得到同樣的位元組。
    func encoded() -> Data? {
        func orNull(_ v: Any?) -> Any { v ?? NSNull() }
        let list: [[String: Any]] = tickets.map { t in
            var o: [String: Any] = [
                "id": t.id, "description": t.description, "type": t.type,
                "model": orNull(t.model), "status": t.status.rawValue,
                "calls": orNull(t.calls), "tokens": orNull(t.tokens),
                "wroteFiles": t.wroteFiles, "startTime": t.startMs,
            ]
            if t.isUnnamed { o["unnamed"] = true }
            if let end = t.endMs { o["endTime"] = end }
            return o
        }
        let object: [String: Any] = [
            "v": 1, "sessionId": sessionId, "at": atMs,
            "origin": ["project": orNull(project), "branch": orNull(branch)],
            "limits": ["calls": callLimit, "tokens": tokenLimit],
            "tickets": list,
        ]
        guard JSONSerialization.isValidJSONObject(object) else { return nil }
        return try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    /// `^[A-Za-z0-9-]{1,64}$`。檔名與刪除範圍都靠它，所以只收 ASCII。
    static func isSessionId(_ s: String) -> Bool {
        (1...64).contains(s.utf8.count)
            && s.utf8.allSatisfy { c in
                (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(c)
                    || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(c)
                    || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(c)
                    || c == UInt8(ascii: "-")
            }
    }

    /// `<session id>.json` → session id；其他檔名回 nil。
    static func sessionId(fromFileName name: String) -> String? {
        guard name.hasSuffix(".json") else { return nil }
        let id = String(name.dropLast(5))
        return isSessionId(id) ? id : nil
    }

    // ── 欄位 ───────────────────────────────────────────────────

    private static func ticket(_ item: Any) -> BoardTicket? {
        guard let d = item as? [String: Any],
              let rawId = d["id"] as? String,
              let description = d["description"] as? String,
              let type = d["type"] as? String,
              let status = (d["status"] as? String).flatMap(BoardTicketStatus.init(rawValue:)),
              let wroteFiles = bool(d["wroteFiles"]),
              let start = number(d["startTime"])
        else { return nil }
        let id = clean(rawId, maxShort)
        guard !id.isEmpty else { return nil }
        let model = (d["model"] as? String).map { clean($0, maxShort) }
        return BoardTicket(
            id: id,
            description: oneLine(description),
            isUnnamed: bool(d["unnamed"]) == true,
            type: clean(type, maxShort),
            model: model.flatMap { $0.isEmpty ? nil : $0 },
            status: status,
            calls: count(d["calls"]),
            tokens: count(d["tokens"]),
            wroteFiles: wroteFiles,
            startMs: start,
            endMs: number(d["endTime"]).flatMap { $0 >= start ? $0 : nil })
    }

    /// JSON 的布林在 Foundation 也是 NSNumber，要分開認。
    private static func number(_ v: Any?) -> Double? {
        guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
              n.doubleValue.isFinite else { return nil }
        return n.doubleValue
    }

    private static func bool(_ v: Any?) -> Bool? {
        guard let n = v as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
        return n.boolValue
    }

    private static func count(_ v: Any?) -> Int? {
        guard let n = number(v), n >= 0, n <= maxCount else { return nil }
        return Int(n)
    }

    /// 上限可以是數字或看起來是數字的字串（跟 mod 的 `parseLimits` 一樣）。
    private static func limit(_ v: Any?) -> Double? {
        let n = number(v) ?? (v as? String).flatMap {
            Double($0.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        guard let n, n.isFinite, n > 0 else { return nil }
        return n
    }

    private static func isControl(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x00...0x1F, 0x7F...0x9F, 0x2028, 0x2029: true
        default: false
        }
    }

    private static func clean(_ s: String, _ max: Int) -> String {
        var out = String.UnicodeScalarView()
        out.append(contentsOf: s.unicodeScalars.lazy.filter { !isControl($0) }.prefix(max))
        return String(out)
    }

    /// 描述壓成一行（mod `format.ts` 的 `oneLine`）：控制字元與空白收成一個空格，
    /// 零寬與雙向控制字元直接拿掉。截完再去尾端空白，重讀自己寫的檔才會得到同樣的字。
    private static func oneLine(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        var length = 0
        var space = false
        for c in s.unicodeScalars {
            if isControl(c) || c.properties.isWhitespace {
                space = length > 0
                continue
            }
            switch c.value {
            case 0x200B...0x200F, 0x202A...0x202E, 0x2066...0x2069, 0xFEFF: continue
            default: break
            }
            if length + (space ? 2 : 1) > maxDescription { break }
            if space {
                out.append(" ")
                length += 1
                space = false
            }
            out.append(c)
            length += 1
        }
        return String(out)
    }
}
