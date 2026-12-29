import Foundation

/// 一次更新做了什麼。花的時間由呼叫端量。
public struct TokenUpdateStats: Equatable, Sendable {
    /// 掃到幾個 `.jsonl`。
    public var filesFound = 0
    /// 大小與 inode 都沒變、沒開檔。
    public var filesUnchanged = 0
    public var filesRead = 0
    /// 其中被重寫、變短或換了檔、從頭讀的。
    public var filesRewritten = 0
    public var filesUnreadable = 0
    public var foldersUnreadable = 0
    public var bytesRead = 0
    /// 解出來的用量行數（含重複的）。
    public var records = 0
    /// 帳本裡新增或改變了幾筆。
    public var changed = 0
    /// 不計的行，照原因。
    public var skipped: [TokenSkip: Int] = [:]
    /// 紀錄資料夾不在或列不出來。
    public var projectsMissing = false
    public var cancelled = false
    public var compacted = false
    /// 帳本裡解不開的行數（原檔已另存）。
    public var badLines = 0
    /// 改名或另存留著的檔。
    public var setAside: [String] = []

    /// 以前的帳本有讀不懂的部分（已另存）。讀取進度壞掉不算：它只是快取，整份重讀就回來。
    public var ledgerDamaged: Bool {
        badLines > 0 || setAside.contains { $0.hasPrefix(TokenLedgerStore.ledgerName) }
    }

    public init() {}
}

public struct TokenUpdate: Sendable {
    public let ledger: TokenLedger
    public let stats: TokenUpdateStats
}

/// 掃紀錄檔、只讀新增的部分、併進帳本、存檔。
public enum TokenUsageUpdater {

    public static func defaultStore(home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/QuotaMonster/token-ledger")
    }

    /// 只把存好的帳本讀回來：**不掃紀錄檔、不寫任何東西**。內容等於上一次 `update` 交出的那一本。
    /// 沒有可用的帳本、或有任何一行讀不懂都丟錯：這裡沒辦法註明「少了一部分」。
    /// 跟 `update` 共用同一把鎖。
    public static func load(projects: URL, store: URL) async throws -> TokenLedger {
        let store = try TokenLedgerStore(directory: store, projects: projects)
        defer { store.close() }
        var ledger = TokenLedger()
        let loaded = try store.loadLedger(renaming: false) { ledger.add($0) }
        guard !loaded.missing else { throw TokenStoreError.io("沒有帳本") }
        guard loaded.badLines == 0 else { throw TokenStoreError.io("帳本有讀不懂的行") }
        return ledger
    }

    /// 非 main actor 隔離的 async：不會在主執行緒上跑。
    ///
    /// 取消後已經讀到的部分照常存檔，下一次接著做。`chunkSize` 是一次讀多少 byte。
    public static func update(
        projects: URL, store: URL, chunkSize: Int = 256 << 10,
        isCancelled: @escaping @Sendable () -> Bool = { Task.isCancelled }
    ) async throws -> TokenUpdate {
        let store = try TokenLedgerStore(directory: store, projects: projects)
        defer { store.close() }
        try store.checkWritable()
        var stats = TokenUpdateStats()

        var book = Book()
        let loaded = try store.loadLedger { book.load($0) }
        stats.badLines = loaded.badLines
        let saved = try store.loadProgress()
        stats.setAside = [loaded.setAside, saved.setAside].compactMap { $0 }

        // 進度只在「帳本就是寫進度時的那一本」時才算數。
        var progress = saved.progress ?? TokenProgress()
        if loaded.missing || loaded.badLines > 0 || loaded.validBytes < progress.ledgerBytes {
            progress.files = [:]
        }

        let scan = TokenLogScanner.scan(projects)
        stats.filesFound = scan.files.count
        stats.projectsMissing = scan.rootMissing
        stats.foldersUnreadable = scan.foldersUnreadable

        let buffer = TokenReadBuffer(chunkSize: chunkSize)
        for file in scan.files {
            if isCancelled() {
                stats.cancelled = true
                break
            }
            var state = progress.files[file.path]
            let read = TokenFileReader.read(file.path, state: &state, buffer: buffer,
                                            isCancelled: isCancelled) { line in
                switch TokenLineParser.parse(line, isSubagent: file.isSubagent) {
                case .record(let record):
                    stats.records += 1
                    book.add(record)
                case .skipped(let why):
                    stats.skipped[why, default: 0] += 1
                }
            }
            progress.files[file.path] = state
            stats.bytesRead += read.bytes
            if read.unchanged { stats.filesUnchanged += 1 }
            else if read.unreadable { if !gone(file.path) { stats.filesUnreadable += 1 } }
            else { stats.filesRead += 1 }
            if read.rewritten { stats.filesRewritten += 1 }
            if read.cancelled {
                stats.cancelled = true
                break
            }
        }
        // 刪掉的檔不用再記（帳本裡的歷史不受影響）。紀錄資料夾掃不到時不清。
        if !scan.rootMissing {
            let present = Set(scan.files.map(\.path))
            progress.files = progress.files.filter { present.contains($0.key) }
        }
        stats.changed = book.changed.count

        // 順序不可以換：帳本落盤成功才寫進度。中途中斷只會重讀，不會漏。
        var lines = loaded.lines
        var bytes = loaded.validBytes
        var rewrote = false
        if loaded.badLines > 0 {
            stats.setAside.append(try store.keep(store.ledger, as: "corrupt", moving: false))
        }
        // 整本重寫時一筆一筆建，不先組整份陣列。
        let ledger = book.ledger
        let everything = (0..<ledger.count).lazy.map(ledger.record(at:))
        if loaded.missing || loaded.badLines > 0 {
            bytes = try store.rewrite(everything)
            rewrote = true
        } else if !book.changed.isEmpty {
            // 只建要寫的那幾筆：整份 `records()` 是十萬筆的陣列。
            bytes = try store.append(book.changed.sorted().map(book.ledger.record(at:)), after: bytes)
            lines += book.changed.count
        }
        if !rewrote, lines > 2 * book.ledger.count {
            bytes = try store.rewrite(everything)
            stats.compacted = true
        }
        progress.ledgerBytes = bytes
        if progress != saved.progress { try store.save(progress) }

        return TokenUpdate(ledger: book.ledger, stats: stats)
    }

    /// 掃到之後才被刪掉的：沒有東西可讀，不是讀不到。
    private static func gone(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) != 0 && errno == ENOENT
    }

    /// 帳本加上「哪幾筆變了」。`TokenLedger` 新的鍵一律接在最後面，所以用位置當索引。
    private struct Book {
        var ledger = TokenLedger()
        var changed: Set<Int> = []

        /// 載入存檔用：併進帳本，不算變動。
        mutating func load(_ record: TokenRecord) {
            ledger.add(record)
        }

        mutating func add(_ record: TokenRecord) {
            let key = TokenLedger.Key(messageID: record.messageID, requestID: record.requestID)
            guard let i = ledger.position(of: key) else {
                changed.insert(ledger.count)
                ledger.add(record)
                return
            }
            let before = ledger.entries[i]
            ledger.add(record)
            let after = ledger.entries[i]
            if before.millis != after.millis || before.counts != after.counts
                || before.cwd != after.cwd || before.model != after.model
                || before.account != after.account || before.isSubagent != after.isSubagent {
                changed.insert(i)
            }
        }
    }
}
