import Foundation

/// 元素放在直接跟系統要的記憶體裡的陣列（見 `PageBuffer`）：帳本一放掉，記憶體就還回去。
/// 值語意跟 `Array` 一樣，寫的時候發現有別人也拿著才複製。
struct PageArray<Element: BitwiseCopyable>: RandomAccessCollection, Sendable {
    private var storage: PageBuffer
    private(set) var count = 0

    init() { storage = PageBuffer(capacity: 16 << 10) }

    /// `count` 個每個 byte 都是 0 的元素。
    init(zeroed count: Int) {
        storage = PageBuffer(capacity: count * MemoryLayout<Element>.stride)
        self.count = count
    }

    var startIndex: Int { 0 }
    var endIndex: Int { count }

    /// 第一個元素的位置。只在下一次寫入之前有效。
    var base: UnsafeMutableRawPointer { storage.base }

    subscript(i: Int) -> Element {
        get {
            precondition(i >= 0 && i < count)
            return storage.base.load(fromByteOffset: i * MemoryLayout<Element>.stride, as: Element.self)
        }
        set {
            precondition(i >= 0 && i < count)
            reserve(count)
            storage.base.storeBytes(of: newValue, toByteOffset: i * MemoryLayout<Element>.stride,
                                    as: Element.self)
        }
    }

    mutating func append(_ element: Element) {
        reserve(count + 1)
        storage.base.storeBytes(of: element, toByteOffset: count * MemoryLayout<Element>.stride,
                                as: Element.self)
        count += 1
    }

    /// 寫之前叫：放得下 `needed` 個，而且這塊記憶體只有自己拿著。
    private mutating func reserve(_ needed: Int) {
        let bytes = needed * MemoryLayout<Element>.stride
        guard bytes > storage.capacity || !isKnownUniquelyReferenced(&storage) else { return }
        var capacity = storage.capacity
        while capacity < bytes { capacity *= 2 }
        let next = PageBuffer(capacity: capacity)
        next.base.copyMemory(from: storage.base, byteCount: count * MemoryLayout<Element>.stride)
        storage = next
    }
}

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

    /// 四個數字攤開放：`PageArray` 只收可以照 byte 搬的型別。
    struct Entry: BitwiseCopyable, Sendable {
        var millis: Int64
        private var input, cacheCreation, cacheRead, output: Int
        var cwd: Int32
        var model: Int32
        var account: Int32
        var isSubagent: Bool

        init(millis: Int64, counts: TokenCounts, cwd: Int32, model: Int32, account: Int32,
             isSubagent: Bool) {
            self.millis = millis
            (input, cacheCreation, cacheRead, output)
                = (counts.input, counts.cacheCreation, counts.cacheRead, counts.output)
            self.cwd = cwd
            self.model = model
            self.account = account
            self.isSubagent = isSubagent
        }

        var counts: TokenCounts {
            get {
                TokenCounts(input: input, cacheCreation: cacheCreation,
                            cacheRead: cacheRead, output: output)
            }
            set {
                (input, cacheCreation, cacheRead, output)
                    = (newValue.input, newValue.cacheCreation, newValue.cacheRead, newValue.output)
            }
        }
    }

    /// 一個鍵在 `keyBytes` 裡的位置：兩段 UTF-8 接在一起。
    private struct KeyRef: BitwiseCopyable, Sendable {
        var start: Int
        var message: Int32
        var request: Int32
    }

    private(set) var entries = PageArray<Entry>()
    // 鍵不存成 `String`、索引不用 `Dictionary`：十萬個字串加兩份大雜湊表放掉之後，
    // 配置器會把那幾十 MB 留著不還。
    private var keyBytes = PageArray<UInt8>()
    private var keyRefs = PageArray<KeyRef>()
    /// 開放定址的雜湊表，大小是 2 的次方、至少是筆數的兩倍。0 ＝ 空，其他是位置加一。
    private var slots = PageArray<Int32>(zeroed: 1 << 10)
    private(set) var cwds = Table()
    private(set) var models = Table()
    private var accounts = Table()
    /// 最早那一筆的時間；空帳本是 nil。
    public private(set) var earliestMillis: Int64?

    public init() {}

    public var count: Int { entries.count }

    public mutating func add(_ record: TokenRecord) {
        earliestMillis = min(record.timestampMillis, earliestMillis ?? record.timestampMillis)
        let found = find(Key(messageID: record.messageID, requestID: record.requestID))
        guard let position = found.position else {
            insert(Key(messageID: record.messageID, requestID: record.requestID), at: found.slot)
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
        entries.indices.map(record(at:))
    }

    /// 這個鍵在第幾筆（`record(at:)` 的索引）。新的鍵一律接在最後面，位置不會變。
    func position(of key: Key) -> Int? { find(key).position }

    /// 第 `i` 筆（合併後的）。只要幾筆時用它，不必為此建整份 `records()`。
    func record(at i: Int) -> TokenRecord {
        let entry = entries[i], ref = keyRefs[i]
        let first = UnsafeRawBufferPointer(start: keyBytes.base + ref.start, count: Int(ref.message))
        let second = UnsafeRawBufferPointer(start: keyBytes.base + ref.start + Int(ref.message),
                                            count: Int(ref.request))
        return TokenRecord(messageID: String(decoding: first, as: UTF8.self),
                           requestID: String(decoding: second, as: UTF8.self),
                           timestampMillis: entry.millis, cwd: cwds[entry.cwd],
                           model: models[entry.model], isSubagent: entry.isSubagent,
                           counts: entry.counts, account: accounts[entry.account])
    }

    // MARK: - 鍵的索引（比的是 UTF-8 的 byte）

    private static func hash(_ message: UnsafeRawBufferPointer,
                             _ request: UnsafeRawBufferPointer) -> Int {
        var hasher = Hasher()
        hasher.combine(bytes: message)
        hasher.combine(message.count)
        hasher.combine(bytes: request)
        return hasher.finalize()
    }

    /// `position` nil ＝ 沒有這個鍵，`slot` 是它該放的空格。
    private func find(_ key: Key) -> (slot: Int, position: Int?) {
        var message = key.messageID, request = key.requestID
        return message.withUTF8 { message in
            request.withUTF8 { request in
                let message = UnsafeRawBufferPointer(message), request = UnsafeRawBufferPointer(request)
                let mask = slots.count - 1
                var slot = Self.hash(message, request) & mask
                while slots[slot] != 0 {
                    let i = Int(slots[slot]) - 1
                    if matches(i, message, request) { return (slot, i) }
                    slot = (slot + 1) & mask
                }
                return (slot, nil)
            }
        }
    }

    private func matches(_ i: Int, _ message: UnsafeRawBufferPointer,
                         _ request: UnsafeRawBufferPointer) -> Bool {
        let ref = keyRefs[i]
        guard Int(ref.message) == message.count, Int(ref.request) == request.count else { return false }
        let stored = keyBytes.base + ref.start
        return (message.count == 0 || memcmp(stored, message.baseAddress!, message.count) == 0)
            && (request.count == 0 || memcmp(stored + message.count, request.baseAddress!, request.count) == 0)
    }

    /// 在 `find` 給的空格登記下一個位置。
    private mutating func insert(_ key: Key, at slot: Int) {
        let start = keyBytes.count
        for byte in key.messageID.utf8 { keyBytes.append(byte) }
        let middle = keyBytes.count
        for byte in key.requestID.utf8 { keyBytes.append(byte) }
        keyRefs.append(KeyRef(start: start, message: Int32(middle - start),
                              request: Int32(keyBytes.count - middle)))
        slots[slot] = Int32(keyRefs.count)
        if keyRefs.count * 2 > slots.count { grow() }
    }

    private mutating func grow() {
        var larger = PageArray<Int32>(zeroed: slots.count * 2)
        let mask = larger.count - 1
        for (i, ref) in keyRefs.enumerated() {
            let stored = keyBytes.base + ref.start
            var slot = Self.hash(
                UnsafeRawBufferPointer(start: stored, count: Int(ref.message)),
                UnsafeRawBufferPointer(start: stored + Int(ref.message), count: Int(ref.request))) & mask
            while larger[slot] != 0 { slot = (slot + 1) & mask }
            larger[slot] = Int32(i + 1)
        }
        slots = larger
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
