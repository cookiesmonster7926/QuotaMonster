import Darwin
import Foundation
import Testing
@testable import QuotaMonsterCore

/// 帳本分段讀、分段寫。所有資料都是編的。
@Suite("帳本的分段讀寫")
struct TokenLedgerStoreTests {

    private final class Sandbox {
        let root: URL
        var store: TokenLedgerStore

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("qm-store-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root.appendingPathComponent("projects"),
                                                    withIntermediateDirectories: true)
            store = try TokenLedgerStore(directory: root.appendingPathComponent("store"),
                                         projects: root.appendingPathComponent("projects"))
        }

        deinit {
            store.close()
            try? FileManager.default.removeItem(at: root)
        }

        func names() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: store.directory.path).sorted()
        }

        func bytes() throws -> Data { try Data(contentsOf: store.ledger) }

        func load(chunkSize: Int) throws -> (TokenLedgerStore.Loaded, [TokenRecord]) {
            var found: [TokenRecord] = []
            let loaded = try store.loadLedger(chunkSize: chunkSize) { found.append($0) }
            return (loaded, found)
        }
    }

    private static let header = "qm-token-ledger\t1\n"

    private static func records(_ n: Int) -> [TokenRecord] {
        (0..<n).map {
            TokenLedgerTests.record("msg_\($0)", "req_\($0)", at: Int64($0),
                                    cwd: $0 % 3 == 0 ? "/tmp/demo/a\tb\nc\\d" : "/tmp/demo/alpha",
                                    output: $0)
        }
    }

    private static func expected(_ records: [TokenRecord]) -> Data {
        records.reduce(into: Data(header.utf8)) { $0.append(TokenLedgerStore.encode($1)) }
    }

    // MARK: - 寫

    @Test("分段寫出來跟一次組好的逐位元組相同，而且真的分了段", arguments: [1, 64, 300, 1 << 20])
    func segmentsAddUpToTheSameBytes(_ flushSize: Int) throws {
        let s = try Sandbox()
        let records = Self.records(20)
        let sizes = Locked<[Int]>([])
        s.store.flushSize = flushSize
        s.store.put = { data, fd in
            sizes.mutate { $0.append(data.count) }
            return TokenLedgerStore.write(data, to: fd)
        }

        let size = try s.store.rewrite(records)
        let want = Self.expected(records)
        #expect(try s.bytes() == want)
        #expect(size == UInt64(want.count))
        // 每一段最多是門檻加一行。
        let longest = records.map { TokenLedgerStore.encode($0).count }.max()! + Self.header.utf8.count
        #expect(sizes.value.allSatisfy { $0 <= flushSize + longest })
        if flushSize < want.count { #expect(sizes.value.count > 1) }
    }

    @Test("空帳本只寫標頭")
    func anEmptyLedgerIsJustTheHeader() throws {
        let s = try Sandbox()
        #expect(try s.store.rewrite([TokenRecord]()) == UInt64(Self.header.utf8.count))
        #expect(try s.bytes() == Data(Self.header.utf8))
    }

    @Test("重寫到一半寫不進去：原帳本不動、暫存檔不留")
    func aFailedRewriteKeepsTheOriginal() throws {
        let s = try Sandbox()
        _ = try s.store.rewrite(Self.records(3))
        let before = try s.bytes()
        let calls = Locked(0)
        s.store.flushSize = 1
        s.store.put = { data, fd in
            guard calls.mutate({ $0 += 1; return $0 }) < 3 else {
                errno = ENOSPC
                return false
            }
            return TokenLedgerStore.write(data, to: fd)
        }

        #expect(throws: TokenStoreError.self) { _ = try s.store.rewrite(Self.records(10)) }
        #expect(calls.value == 3)   // 寫不進去之後就停了
        #expect(try s.bytes() == before)
        #expect(try s.names() == ["ledger.tsv", "lock"])
    }

    @Test("上次重寫中斷留下的暫存檔不會併進新的帳本")
    func aLeftoverTemporaryIsReplaced() throws {
        let s = try Sandbox()
        try Data("half a line".utf8).write(to: URL(fileURLWithPath: s.store.ledger.path + ".tmp"))
        let records = Self.records(3)
        _ = try s.store.rewrite(records)
        #expect(try s.bytes() == Self.expected(records))
        #expect(try s.names() == ["ledger.tsv", "lock"])
    }

    @Test("追加到一半寫不進去：丟錯；下次只算完整的行，再追加不黏在殘行後面")
    func aFailedAppendLeavesOnlyATornTail() throws {
        let s = try Sandbox()
        let all = Self.records(6)
        let size = try s.store.rewrite(all[..<2])
        s.store.flushSize = 1
        let calls = Locked(0)
        s.store.put = { data, fd in
            guard calls.mutate({ $0 += 1; return $0 }) < 2 else {
                _ = TokenLedgerStore.write(data.prefix(5), to: fd)
                errno = ENOSPC
                return false
            }
            return TokenLedgerStore.write(data, to: fd)
        }
        #expect(throws: TokenStoreError.self) { _ = try s.store.append(all[2..<6], after: size) }

        s.store.put = TokenLedgerStore.write
        let (torn, found) = try s.load(chunkSize: 64)
        #expect(torn.badLines == 0)
        #expect(found == Array(all[..<found.count]))
        #expect(found.count < all.count)
        let end = try s.store.append(all[found.count...], after: torn.validBytes)
        #expect(try s.bytes() == Self.expected(all))
        #expect(end == UInt64(Self.expected(all).count))
    }

    @Test("試寫：真的寫資料進去，寫不進去丟錯；成敗都不留檔")
    func theWriteProbe() throws {
        let s = try Sandbox()
        let written = Locked(0)
        s.store.put = { data, fd in
            written.mutate { $0 += data.count }
            return TokenLedgerStore.write(data, to: fd)
        }
        try s.store.checkWritable()
        #expect(written.value > 0)
        #expect(try s.names() == ["lock"])

        s.store.put = { _, _ in errno = ENOSPC; return false }
        #expect(throws: TokenStoreError.self) { try s.store.checkWritable() }
        #expect(try s.names() == ["lock"])
    }

    // MARK: - 讀

    @Test("不管區塊多大，讀出來的紀錄、行數、有效大小、壞行都一樣",
          arguments: [1, 7, 18, 64, 4096, 1 << 20])
    func chunkSizeDoesNotChangeWhatIsRead(_ chunkSize: Int) throws {
        let s = try Sandbox()
        let records = Self.records(8)
        var file = Self.expected(Array(records[..<4]))
        file.append(Data("not a record\n\n".utf8))
        for record in records[4...] { file.append(TokenLedgerStore.encode(record)) }
        let valid = file.count
        file.append(Data("msg_torn\treq_torn\t12".utf8))
        try file.write(to: s.store.ledger)

        let (loaded, found) = try s.load(chunkSize: chunkSize)
        #expect(found == records)
        #expect(!loaded.missing)
        #expect(loaded.lines == 8)
        #expect(loaded.badLines == 2)
        #expect(loaded.validBytes == UInt64(valid))
        #expect(loaded.setAside == nil)
    }

    @Test("標頭不對或整份沒有換行：改名留著，不算壞行", arguments: [1, 5, 4096], [
        ("", "corrupt"), ("garbage", "corrupt"), ("garbage\nmore\n", "corrupt"),
        ("qm-token-ledger\t1", "corrupt"), ("qm-token-ledger\t2", "newer"),
        ("qm-token-ledger\t7\nfuture\n", "newer"), ("qm-token-ledger\t0\n", "corrupt"),
    ])
    func aBadHeaderIsSetAside(_ chunkSize: Int, _ file: (String, String)) throws {
        let s = try Sandbox()
        try Data(file.0.utf8).write(to: s.store.ledger)
        let (loaded, found) = try s.load(chunkSize: chunkSize)
        #expect(loaded.missing)
        #expect(loaded.setAside == "ledger.tsv.\(file.1)")
        #expect(found.isEmpty)
        #expect(loaded.badLines == 0)
        #expect(try s.names() == ["ledger.tsv.\(file.1)", "lock"])
    }

    @Test("帳本在但打不開：丟錯，不可以當成不在")
    func anUnreadableLedgerThrows() throws {
        let s = try Sandbox()
        _ = try s.store.rewrite(Self.records(2))
        let before = try s.bytes()
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: s.store.ledger.path)
        #expect(throws: TokenStoreError.self) { _ = try s.load(chunkSize: 64) }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: s.store.ledger.path)
        #expect(try s.bytes() == before)
    }

    @Test("打得開但讀不出來（那是個資料夾）：丟錯，不改名")
    func aReadErrorThrows() throws {
        let s = try Sandbox()
        try FileManager.default.createDirectory(at: s.store.ledger, withIntermediateDirectories: false)
        #expect(throws: TokenStoreError.self) { _ = try s.load(chunkSize: 64) }
        #expect(try s.names() == ["ledger.tsv", "lock"])
    }
}

/// 有鎖的盒子：注入的寫入函式是 `@Sendable` 的。
private final class Locked<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T { lock.withLock { stored } }
    @discardableResult
    func mutate<R>(_ change: (inout T) -> R) -> R { lock.withLock { change(&stored) } }
}
