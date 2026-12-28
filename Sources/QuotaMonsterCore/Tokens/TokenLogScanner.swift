import Foundation

/// 掃到的一個紀錄檔。
struct TokenLogFile: Sendable {
    let path: String
    /// 它在一個叫 `subagents` 的資料夾底下。
    let isSubagent: Bool
}

struct TokenLogScan: Sendable {
    var files: [TokenLogFile] = []
    /// 根資料夾不在、或列不出來。與「裡面沒有檔」是兩件事。
    var rootMissing = false
    var foldersUnreadable = 0
}

enum TokenLogScanner {

    /// 遞迴找 `root` 底下的 `.jsonl`。`root` 本身可以是符號連結；裡面的資料夾連結不跟（會繞圈）。
    /// 照路徑排序。
    static func scan(_ root: URL) -> TokenLogScan {
        let real = root.resolvingSymlinksInPath()
        let fm = FileManager.default
        var scan = TokenLogScan()
        guard (try? fm.contentsOfDirectory(atPath: real.path)) != nil,
              let walker = fm.enumerator(at: real, includingPropertiesForKeys: [.isDirectoryKey],
                                         options: [], errorHandler: { _, _ in
                                             scan.foldersUnreadable += 1
                                             return true
                                         })
        else {
            scan.rootMissing = true
            return scan
        }
        while let url = walker.nextObject() as? URL {
            autoreleasepool {
                guard url.pathExtension == "jsonl",
                      (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory != true
                else { return }
                // 只看根資料夾**以下**的部分。
                let inside = url.pathComponents.suffix(walker.level)
                scan.files.append(TokenLogFile(
                    path: url.path, isSubagent: inside.dropLast().contains("subagents")))
            }
        }
        scan.files.sort { $0.path < $1.path }
        return scan
    }
}

/// 一個紀錄檔讀到哪裡了。會存到磁碟上。
struct TokenFileState: Codable, Equatable, Sendable {
    /// 最後一個完整行的結尾；下一次從這裡讀。
    var offset: UInt64
    /// 讀完時的檔案大小。與 `inode` 都沒變就不開檔；沒讀完時記 `offset`，下一次才會再開。
    var size: UInt64
    var inode: UInt64
    /// 開頭指紋：前 `headLength` 個 byte 的雜湊（不存原文，那是對話內容）。
    var headLength: Int
    var headHash: UInt64
}

struct TokenFileRead: Sendable {
    var unchanged = false
    var unreadable = false
    var rewritten = false
    var cancelled = false
    var bytes = 0
}

/// 直接跟系統要的一段位元組，放掉就還回去。讀寫用的大緩衝走 `malloc`（`Data`、陣列）的話，
/// 放掉的區塊會留在配置器的快取裡，仍然算在這個程式的記憶體上。
/// `@unchecked Sendable`：掃描與讀帳本的緩衝只在一輪裡用；`PageArray` 寫之前會先確認只有自己拿著。
final class PageBuffer: @unchecked Sendable {
    private(set) var base: UnsafeMutableRawPointer
    private(set) var capacity: Int
    /// `append` 累積了多少。直接往 `base` 讀的用法不看它。
    private(set) var count = 0

    init(capacity: Int) {
        self.capacity = max(capacity, 1)
        base = Self.map(self.capacity)
    }

    deinit { munmap(base, capacity) }

    var bytes: UnsafeRawBufferPointer { UnsafeRawBufferPointer(start: base, count: count) }

    func removeAll() { count = 0 }

    func append(_ more: UnsafeRawBufferPointer) {
        guard let source = more.baseAddress else { return }
        if count + more.count > capacity {
            var larger = capacity
            while larger < count + more.count { larger *= 2 }
            let next = Self.map(larger)
            next.copyMemory(from: base, byteCount: count)
            munmap(base, capacity)
            base = next
            capacity = larger
        }
        (base + count).copyMemory(from: source, byteCount: more.count)
        count += more.count
    }

    /// 不複製的 `Data`。只在這個緩衝還在、內容還沒改的時候有效。
    static func view(_ start: UnsafeMutableRawPointer, count: Int) -> Data {
        Data(bytesNoCopy: start, count: count, deallocator: .none)
    }

    private static func map(_ size: Int) -> UnsafeMutableRawPointer {
        let got = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0)
        guard let got, got != MAP_FAILED else { fatalError("mmap \(size)") }
        return got
    }
}

/// 讀紀錄檔用的緩衝，整輪掃描共用一份。
struct TokenReadBuffer {
    fileprivate let chunk: PageBuffer
    /// 跨區塊的那一行。
    fileprivate let carry: PageBuffer

    /// `chunkSize` 是一次讀多少 byte。
    init(chunkSize: Int) {
        chunk = PageBuffer(capacity: chunkSize)
        carry = PageBuffer(capacity: chunkSize)
    }
}

/// 分塊讀新增的完整行。判斷「被整個重寫」的規則照 `TranscriptCursor`：
/// 換了 inode、變短、或開頭不一樣。`TranscriptCursor` 本身把新增的部分一次讀進來轉成
/// `String`，第一次全掃單檔可達數百 MB，不適合。
enum TokenFileReader {

    static let headLength = 256

    /// `line` 拿到的 `Data` 不是複本，只在那一次呼叫裡有效：要留下來的東西自己複製。
    static func read(_ path: String, state: inout TokenFileState?, buffer: TokenReadBuffer,
                     isCancelled: () -> Bool, line: (Data) -> Void) -> TokenFileRead {
        var result = TokenFileRead()
        var info = stat()
        guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            result.unreadable = true
            return result
        }
        if let known = state, known.inode == UInt64(info.st_ino), known.size == UInt64(info.st_size) {
            result.unchanged = true
            return result
        }
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else {
            result.unreadable = true
            return result
        }
        defer { close(fd) }
        // 以開著的那一個為準；只讀到這一刻的大小，之後長出來的下一次再讀。
        guard fstat(fd, &info) == 0 else {
            result.unreadable = true
            return result
        }
        let size = UInt64(info.st_size)
        let inode = UInt64(info.st_ino)

        var start: UInt64 = 0
        if let known = state {
            var rewritten = known.inode != inode || size < known.size
            if !rewritten, known.headLength > 0 {
                guard let hash = headHash(fd, length: known.headLength) else {
                    result.unreadable = true
                    return result
                }
                rewritten = hash != known.headHash
            }
            // 上次停在行尾。那裡現在不是換行 ＝ 內容換過（例如截短後又長得更長）。
            if !rewritten, known.offset > 0 {
                var last: UInt8 = 0
                guard pread(fd, &last, 1, off_t(known.offset) - 1) == 1 else {
                    result.unreadable = true
                    return result
                }
                rewritten = last != 0x0A
            }
            result.rewritten = rewritten
            start = rewritten ? 0 : known.offset
        }

        var position = start
        var consumed = start
        let chunk = buffer.chunk, carry = buffer.carry
        carry.removeAll()
        while position < size {
            if isCancelled() {
                result.cancelled = true
                break
            }
            let wanted = Int(min(UInt64(chunk.capacity), size - position))
            // JSON 解析會留下 autorelease 物件；不逐塊清掉的話整份掃描的記憶體只增不減。
            let got: Int = autoreleasepool {
                let got = pread(fd, chunk.base, wanted, off_t(position))
                guard got > 0 else { return 0 }
                var from = 0
                // 只看這次讀進來的 `got` 個：後面是上一塊留下的東西。
                while from < got, let hit = memchr(chunk.base + from, 0x0A, got - from) {
                    let end = chunk.base.distance(to: hit)
                    if carry.count == 0 {
                        if end > from { line(PageBuffer.view(chunk.base + from, count: end - from)) }
                    } else {
                        carry.append(UnsafeRawBufferPointer(start: chunk.base + from, count: end - from))
                        line(PageBuffer.view(carry.base, count: carry.count))
                        carry.removeAll()
                    }
                    from = end + 1
                    consumed = position + UInt64(from)
                }
                if from < got {
                    carry.append(UnsafeRawBufferPointer(start: chunk.base + from, count: got - from))
                }
                return got
            }
            guard got > 0 else {
                result.unreadable = true
                break
            }
            position += UInt64(got)
            result.bytes += got
        }

        let complete = !result.cancelled && !result.unreadable
        let length = Int(min(UInt64(headLength), consumed))
        let hash = headHash(fd, length: length)
        state = TokenFileState(offset: consumed, size: complete ? size : consumed, inode: inode,
                               headLength: hash == nil ? 0 : length, headHash: hash ?? 0)
        return result
    }

    /// 前 `length` 個 byte 的 FNV-1a。讀不滿回 nil。
    private static func headHash(_ fd: Int32, length: Int) -> UInt64? {
        var bytes = [UInt8](repeating: 0, count: length)
        let got = bytes.withUnsafeMutableBytes { pread(fd, $0.baseAddress, length, 0) }
        guard got == length else { return nil }
        return bytes.reduce(0xcbf2_9ce4_8422_2325 as UInt64) {
            ($0 ^ UInt64($1)) &* 0x0000_0100_0000_01b3
        }
    }
}
