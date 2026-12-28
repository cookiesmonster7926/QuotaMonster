import Foundation

/// 存檔失敗。
public enum TokenStoreError: Error, Equatable {
    /// 指定的存檔位置在紀錄資料夾或 `.claude` 底下。
    case forbiddenLocation
    /// 另一個更新正在用這個存檔資料夾。
    case busy
    case io(String)
}

/// 讀取進度（`progress.json`）。它只是快取：丟掉就整份重讀，帳本的去重讓重讀無害。
struct TokenProgress: Codable, Equatable {
    static let version = 1
    var version = TokenProgress.version
    /// 寫這份進度時帳本有多大。帳本比它短 ＝ 不是同一本（被刪、被還原），進度作廢。
    var ledgerBytes: UInt64 = 0
    var files: [String: TokenFileState] = [:]
}

/// 存檔資料夾。`ledger.tsv` 一行一筆、只追加；`progress.json` 整份原子寫入。
///
/// 帳本格式：第一行 `qm-token-ledger\t<版本>`，之後每行 11 欄以 tab 分隔：
/// 訊息 id、request id、毫秒、cwd、模型、subagent(0/1)、input、cache creation、
/// cache read、output、帳號。空欄 ＝ 不知道。只有換行結尾的行才算數。
struct TokenLedgerStore {

    static let ledgerName = "ledger.tsv"
    static let progressName = "progress.json"
    private static let lockName = "lock"
    private static let magic = "qm-token-ledger"
    private static let version = 1

    let directory: URL
    private let lock: Int32
    var ledger: URL { directory.appendingPathComponent(Self.ledgerName) }
    var progress: URL { directory.appendingPathComponent(Self.progressName) }

    // MARK: - 資料夾

    /// 建資料夾、鎖住。用完要 `close()`。
    init(directory: URL, projects: URL) throws {
        try Self.refuseForbidden(directory, projects: projects)
        try Self.prepare(directory)
        self.directory = directory
        lock = open(directory.appendingPathComponent(Self.lockName).path,
                    O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw TokenStoreError.io("lock: \(Self.reason())") }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            Darwin.close(lock)
            throw TokenStoreError.busy
        }
    }

    /// 先明確解鎖：只靠 `close` 的話，剛好在這時開出來的子行程手上那一份還鎖著。
    func close() {
        flock(lock, LOCK_UN)
        Darwin.close(lock)
    }

    private static func refuseForbidden(_ directory: URL, projects: URL) throws {
        let real = realPath(directory)
        let inside = realPath(projects)
        let claude = (directory.standardizedFileURL.pathComponents + URL(fileURLWithPath: real).pathComponents)
            .contains { $0.lowercased() == ".claude" }
        guard !claude, real != inside, !real.hasPrefix(inside + "/") else {
            throw TokenStoreError.forbiddenLocation
        }
    }

    /// 解開符號連結；還不存在的尾段原樣接回去。
    private static func realPath(_ url: URL) -> String {
        var existing = url.standardizedFileURL
        var rest: [String] = []
        while existing.path != "/", !FileManager.default.fileExists(atPath: existing.path) {
            rest.insert(existing.lastPathComponent, at: 0)
            existing.deleteLastPathComponent()
        }
        var real = existing.resolvingSymlinksInPath()
        for part in rest { real.appendPathComponent(part) }
        return real.path
    }

    /// 新建的、空的、或只放我們檔案的資料夾設成 0700；別人在用的資料夾不改它的權限。
    private static func prepare(_ directory: URL) throws {
        let fm = FileManager.default
        do {
            if !fm.fileExists(atPath: directory.path) {
                try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            let ours = try fm.contentsOfDirectory(atPath: directory.path).allSatisfy {
                $0.hasPrefix(ledgerName) || $0.hasPrefix(progressName) || $0.hasPrefix(projectsName)
                    || $0 == lockName || $0 == ".DS_Store"
            }
            if ours {
                try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            }
        } catch {
            throw TokenStoreError.io("store folder: \(error.localizedDescription)")
        }
    }

    // MARK: - 帳本

    struct Loaded {
        /// 沒有可用的帳本（不在，或剛剛改名留著了）。
        var missing = true
        /// 資料行數（不含標頭，含重複的）。
        var lines = 0
        /// 到最後一個換行為止的大小；之後是寫到一半的殘行。
        var validBytes: UInt64 = 0
        /// 換行結尾、卻解不開的行。寫到一半不會長這樣，是檔案壞了。
        var badLines = 0
        var setAside: String?
    }

    /// 逐筆交給 `record`。整份壞掉或版本較新的檔改名留著。
    func loadLedger(_ record: (TokenRecord) -> Void) throws -> Loaded {
        var loaded = Loaded()
        guard let data = try contents(of: ledger) else { return loaded }
        let newline = UInt8(ascii: "\n")
        let header = data.prefix(while: { $0 != newline })
        let fields = String(decoding: header.prefix(64), as: UTF8.self).split(separator: "\t")
        let found = fields.count == 2 && fields[0] == Self.magic ? Int(fields[1]) : nil
        guard found == Self.version, header.count < data.count else {
            let kind = (found ?? 0) > Self.version ? "newer" : "corrupt"
            loaded.setAside = try keep(ledger, as: kind, moving: true)
            return loaded
        }
        loaded.missing = false
        // 用 memchr 找換行：`Data.firstIndex` 走泛型集合，十萬行時慢得看得出來。
        var start = header.count + 1
        data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            while start < bytes.count, let hit = memchr(base + start, Int32(newline), bytes.count - start) {
                let end = base.distance(to: UnsafeRawPointer(hit))
                if let found = Self.decode(UnsafeRawBufferPointer(rebasing: bytes[start..<end])) {
                    record(found)
                    loaded.lines += 1
                } else {
                    loaded.badLines += 1
                }
                start = end + 1
            }
        }
        loaded.validBytes = UInt64(start)
        return loaded
    }

    /// 追加在 `validBytes` 之後：先切掉殘行，新的一行才不會黏在它後面。回傳新的大小。
    func append(_ records: [TokenRecord], after validBytes: UInt64) throws -> UInt64 {
        var data = Data()
        for record in records { data.append(Self.encode(record)) }
        let fd = open(ledger.path, O_WRONLY)
        guard fd >= 0 else { throw TokenStoreError.io("ledger: \(Self.reason())") }
        defer { Darwin.close(fd) }
        guard ftruncate(fd, off_t(validBytes)) == 0, lseek(fd, 0, SEEK_END) >= 0,
              Self.write(data, to: fd), fsync(fd) == 0
        else { throw TokenStoreError.io("ledger: \(Self.reason())") }
        return validBytes + UInt64(data.count)
    }

    /// 整份重寫（原子）。回傳大小。
    func rewrite(_ records: [TokenRecord]) throws -> UInt64 {
        var data = Data("\(Self.magic)\t\(Self.version)\n".utf8)
        for record in records { data.append(Self.encode(record)) }
        try replace(ledger, with: data)
        return UInt64(data.count)
    }

    /// 含結尾換行。
    static func encode(_ record: TokenRecord) -> Data {
        let c = record.counts
        let fields = [escape(record.messageID), escape(record.requestID), String(record.timestampMillis),
                      escape(record.cwd ?? ""), escape(record.model ?? ""), record.isSubagent ? "1" : "0",
                      String(c.input), String(c.cacheCreation), String(c.cacheRead), String(c.output),
                      escape(record.account ?? "")]
        return Data((fields.joined(separator: "\t") + "\n").utf8)
    }

    /// `line` 不含換行。欄數不對或數字超出範圍回 nil。
    static func decode(_ line: Data) -> TokenRecord? {
        line.withUnsafeBytes { decode($0) }
    }

    private static func decode(_ line: UnsafeRawBufferPointer) -> TokenRecord? {
        guard let base = line.baseAddress else { return nil }
        var text: [String] = []
        text.reserveCapacity(11)
        var from = 0
        while from <= line.count, text.count <= 11 {
            let hit = memchr(base + from, 0x09, line.count - from)
            let end = hit.map { base.distance(to: UnsafeRawPointer($0)) } ?? line.count
            text.append(String(decoding: UnsafeRawBufferPointer(rebasing: line[from..<end]), as: UTF8.self))
            from = end + 1
        }
        guard text.count == 11 else { return nil }
        // 絕大多數的行沒有跳脫字元，整行看一次就好，不必每一欄各找一次。
        let hasEscapes = memchr(base, 0x5C, line.count) != nil
        func unescaped(_ i: Int) -> String { hasEscapes ? unescape(text[i]) : text[i] }
        func count(_ i: Int) -> Int? {
            Int(text[i]).flatMap { (0...TokenLineParser.maxTokens).contains($0) ? $0 : nil }
        }
        func optional(_ i: Int) -> String? { text[i].isEmpty ? nil : unescaped(i) }
        guard !text[0].isEmpty, !text[1].isEmpty,
              let millis = Int64(text[2]), millis.magnitude < 100_000_000_000_000,
              text[5] == "0" || text[5] == "1",
              let input = count(6), let creation = count(7), let read = count(8), let output = count(9)
        else { return nil }
        return TokenRecord(messageID: unescaped(0), requestID: unescaped(1),
                           timestampMillis: millis, cwd: optional(3), model: optional(4),
                           isSubagent: text[5] == "1",
                           counts: TokenCounts(input: input, cacheCreation: creation,
                                               cacheRead: read, output: output),
                           account: optional(10))
    }

    private static func escape(_ s: String) -> String {
        guard s.utf8.contains(where: { $0 == 0x5C || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D })
        else { return s }
        var out = ""
        for scalar in s.unicodeScalars {
            switch scalar {
            case "\\": out += "\\\\"
            case "\t": out += "\\t"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    private static func unescape(_ s: String) -> String {
        var out = ""
        var escaped = false
        for scalar in s.unicodeScalars {
            if escaped {
                escaped = false
                switch scalar {
                case "t": out += "\t"
                case "n": out += "\n"
                case "r": out += "\r"
                default: out.unicodeScalars.append(scalar)
                }
            } else if scalar == "\\" {
                escaped = true
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    // MARK: - 讀取進度

    /// nil ＝ 沒有可用的進度。壞掉或版本較新的檔改名留著。
    func loadProgress() throws -> (progress: TokenProgress?, setAside: String?) {
        guard let data = try contents(of: progress) else { return (nil, nil) }
        struct Header: Decodable { let version: Int }
        let found = (try? JSONDecoder().decode(Header.self, from: data))?.version
        if found == TokenProgress.version,
           let progress = try? JSONDecoder().decode(TokenProgress.self, from: data) {
            return (progress, nil)
        }
        let kind = (found ?? 0) > TokenProgress.version ? "newer" : "corrupt"
        return (nil, try keep(progress, as: kind, moving: true))
    }

    func save(_ value: TokenProgress) throws {
        do {
            try replace(progress, with: try JSONEncoder().encode(value))
        } catch let error as TokenStoreError {
            throw error
        } catch {
            throw TokenStoreError.io("progress: \(error.localizedDescription)")
        }
    }

    // MARK: - 檔案

    /// nil ＝ 檔案不在。在但讀不到要丟錯 —— 當成不在的話接著就會覆寫它。
    func contents(of url: URL) throws -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            return try Data(contentsOf: url)
        } catch {
            throw TokenStoreError.io("\(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    /// 把檔案另存成 `<原名>.<kind>`（已經有就加序號，不覆寫），回傳新檔名。
    func keep(_ url: URL, as kind: String, moving: Bool) throws -> String {
        let fm = FileManager.default
        let base = "\(url.lastPathComponent).\(kind)"
        var name = base
        var n = 0
        while fm.fileExists(atPath: directory.appendingPathComponent(name).path) {
            n += 1
            name = "\(base)-\(n)"
        }
        do {
            let target = directory.appendingPathComponent(name)
            if moving { try fm.moveItem(at: url, to: target) } else { try fm.copyItem(at: url, to: target) }
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        } catch {
            throw TokenStoreError.io("\(name): \(error.localizedDescription)")
        }
        return name
    }

    /// 寫到旁邊的暫存檔、落盤、再換上去。
    func replace(_ url: URL, with data: Data) throws {
        let temporary = url.path + ".tmp"
        unlink(temporary)
        let fd = open(temporary, O_CREAT | O_EXCL | O_WRONLY, 0o600)
        guard fd >= 0 else { throw TokenStoreError.io("\(url.lastPathComponent): \(Self.reason())") }
        let written = Self.write(data, to: fd) && fsync(fd) == 0
        Darwin.close(fd)
        guard written, rename(temporary, url.path) == 0 else {
            let why = Self.reason()
            unlink(temporary)
            throw TokenStoreError.io("\(url.lastPathComponent): \(why)")
        }
    }

    private static func write(_ data: Data, to fd: Int32) -> Bool {
        data.withUnsafeBytes { buffer in
            var done = 0
            while done < buffer.count {
                let n = Darwin.write(fd, buffer.baseAddress! + done, buffer.count - done)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { return false }
                done += n
            }
            return true
        }
    }

    private static func reason() -> String { String(cString: strerror(errno)) }
}
