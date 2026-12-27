import Foundation

/// 每則訊息一筆的帳本，鍵是 `(message.id, requestId)`，**全域**去重
/// （續跑會把舊紀錄抄進新檔，只在單一檔內去重不夠）。每日彙總永遠由這裡算出來。
///
/// 合併規則讓結果與餵入的順序、次數無關：
/// - 四個數字各自取最大。
/// - 歸屬（時間、專案、模型、是否 subagent）整組取**時間戳最早**的那一筆。
///   時間戳相同時用固定次序：主線先於 subagent；再比 `cwd`、再比 `model`
///   （字典序小的先，不知道的排最後）。
/// - 帳號：知道的勝過不知道的；兩個都知道時取字典序小的。
///
/// 字串放進字串表、每筆只存索引：幾萬則訊息共用幾十個路徑。
public struct TokenLedger: Sendable {

    struct Key: Hashable, Sendable {
        let messageID: String
        let requestID: String
    }

    /// 字串表。索引 -1 ＝ nil。
    struct Table: Sendable {
        private(set) var strings: [String] = []
        private var indices: [String: Int32] = [:]

        mutating func index(of string: String?) -> Int32 {
            guard let string else { return -1 }
            if let i = indices[string] { return i }
            let i = Int32(strings.count)
            strings.append(string)
            indices[string] = i
            return i
        }

        subscript(_ index: Int32) -> String? { index < 0 ? nil : strings[Int(index)] }
    }

    struct Entry: Sendable {
        var millis: Int64
        var counts: TokenCounts
        var cwd: Int32
        var model: Int32
        var account: Int32
        var isSubagent: Bool
    }

    private(set) var entries: [Entry] = []
    private var keys: [Key] = []
    private var positions: [Key: Int] = [:]
    private(set) var cwds = Table()
    private(set) var models = Table()
    private var accounts = Table()
    /// 最早那一筆的時間；空帳本是 nil。
    public private(set) var earliestMillis: Int64?

    public init() {}

    public var count: Int { entries.count }

    public mutating func add(_ record: TokenRecord) {
        earliestMillis = min(record.timestampMillis, earliestMillis ?? record.timestampMillis)
        let key = Key(messageID: record.messageID, requestID: record.requestID)
        guard let position = positions[key] else {
            positions[key] = entries.count
            keys.append(key)
            entries.append(Entry(millis: record.timestampMillis, counts: record.counts,
                                 cwd: cwds.index(of: record.cwd),
                                 model: models.index(of: record.model),
                                 account: accounts.index(of: record.account),
                                 isSubagent: record.isSubagent))
            return
        }

        var entry = entries[position]
        entry.counts.formMaximum(record.counts)
        if attributionPrecedes(record, entry) {
            entry.millis = record.timestampMillis
            entry.isSubagent = record.isSubagent
            entry.cwd = cwds.index(of: record.cwd)
            entry.model = models.index(of: record.model)
        }
        if let account = record.account, accounts[entry.account].map({ account < $0 }) ?? true {
            entry.account = accounts.index(of: account)
        }
        entries[position] = entry
    }

    /// 全部紀錄（合併後的）。順序不保證有意義；餵回 `add` 會得到同一本帳。
    public func records() -> [TokenRecord] {
        zip(keys, entries).map { key, entry in
            TokenRecord(messageID: key.messageID, requestID: key.requestID,
                        timestampMillis: entry.millis, cwd: cwds[entry.cwd],
                        model: models[entry.model], isSubagent: entry.isSubagent,
                        counts: entry.counts, account: accounts[entry.account])
        }
    }

    private func attributionPrecedes(_ record: TokenRecord, _ entry: Entry) -> Bool {
        if record.timestampMillis != entry.millis { return record.timestampMillis < entry.millis }
        if record.isSubagent != entry.isSubagent { return !record.isSubagent }
        if record.cwd != cwds[entry.cwd] { return Self.knownFirst(record.cwd, cwds[entry.cwd]) }
        return Self.knownFirst(record.model, models[entry.model])
    }

    private static func knownFirst(_ a: String?, _ b: String?) -> Bool {
        guard let a else { return false }
        guard let b else { return true }
        return a < b
    }
}
