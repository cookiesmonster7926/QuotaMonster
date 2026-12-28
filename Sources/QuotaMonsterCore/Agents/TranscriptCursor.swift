import Foundation

/// 一個 append-only 檔案「讀到哪裡了」。每次只把**新增的完整行**交出來。
///
/// ### 為什麼要有這個東西
/// 〔實測 2026-09-22〕`AgentTreeBuilder.toolUseIds` 用 `String(contentsOf:)` 把整份母
/// transcript 讀進來，**每 3 秒一次、在 main actor 上**。這台機器最大的 transcript
/// 22.4MB、還活著的最大 16.1MB。整份重讀一次的成本拆開來：
///
/// | | 22.4MB / 1,535 行 | 16.1MB / 4,971 行 |
/// |---|---|---|
/// | 讀檔（`String(contentsOf:)`） | 21.6 ms | 11.0 ms |
/// | **切行（`String.split`）** | **278.5 ms（78%）** | **222.8 ms（68%）** |
/// | JSON 解析 | 57.0 ms | 94.0 ms |
/// | 合計 | 357 ms | 328 ms |
///
/// ⚠️ **最貴的是切行，不是 JSON** —— 在一個好幾 MB 的 Swift `String` 上做
/// `split(separator: "\n")` 要走 Unicode 的字素邊界。
/// （同一份檔案改用 `Data` 切只要 72.5 / 51.8 ms。）
///
/// ⚠️ 這裡原本寫「I/O 只有 0.014 秒，**97% 是 JSON 解析**」——**那個歸因是錯的**，
/// 而且它是一個我沒有自己驗過、卻寫成〔實測〕的數字（code review 2026-09-22 實測推翻）。
/// 結論方向沒變（要省的是**逐行的工作**，不是 bytes），但理由換了：
/// 省掉的是切行**加上** JSON，而切行才是大頭。
/// 一個**看起來很精確**的數字最不會被人再去驗 —— 那正是規矩 5 最貴的違反方式。
///
/// ### ⚠️ 這不是 `WaitingContextReader.tail` 的另一種寫法
/// 那一支從尾端往回抓 64KB，並且**丟掉第一個換行之前的東西**——因為它切在半行上。
/// 從記住的 offset 往前讀時，第一個 byte **就是**某一行的開頭；
/// 照抄那個行為會每讀一次就靜靜地吃掉一筆記錄。
///
/// ### ⚠️ 只有路徑與大小不夠
/// transcript 會在 compact / fork / `--resume` 時被**整個重寫**。它可能變短，
/// 也可能**大小一樣而內容整個換掉**（寫新檔再 rename 上去）。後者 size 與 mtime
/// 都測不出來，只有 inode 測得到。認錯了就是從一個錯的位移往下讀，交出半行垃圾。
/// 這個 repo 已經為「拿 mtime 當內容的年紀」付過兩次代價（`~/CLAUDE.md`）。
///
/// ### ⚠️ inode 與 size 也不夠：就地重寫成更長的檔案
/// workflow 的 `journal.jsonl` 也走這個游標（`WorkflowJournalWatcher`）。
/// 〔讀碼 Claude Code 2.1.302〕journal 平常只用 `appendFile` 追加，但有一條重寫的路：
/// run 被還原、而 journal 不在或上一次只還原到一半時（`writeRestored`），整份寫成
/// `{"type":"restoring"}` + 記錄 + `{"type":"restored"}`。「只還原到一半」的判斷是
/// 第一行是 `restoring` 而且沒有 `restored`；以 `launched` 開頭的 journal 算還原完成，**不會**被重寫。
/// 所以讀碼看到的兩種觸發：
/// - **journal 不在**：沒有舊檔可比；檔案重建之後 inode 多半不同，上一節的 inode 就抓到了。
/// - **半還原 → 全還原**：這是讀碼裡**唯一**的就地重寫候選。舊檔與新檔都以 `restoring`
///   開頭、接著同一批記錄，所以開頭多半一樣 —— 下面的指紋**不保證抓得到**。
///   〔推論〕舊檔恰好是新檔的 byte 前綴時，增量讀的結果剛好是對的（被當成追加）；
///   不是前綴的話（例如半還原之後又被追加過）會從錯的位移往下讀。真實的半還原檔是不是前綴
///   〔未驗證〕；那一次寫是不是 rename 上去的也**沒有量到**（寫檔函式在壓縮過的程式碼裡，名字對不上）。
///
/// 指紋擋的是**通用的最壞情況**：同一個 inode、變長了、**開頭不同** —— inode 與 size
/// 都測不出來。另外記住檔案**開頭** `headLength` 個 byte，每次讀之前比一次；開頭變了就是重寫。
/// 〔推論〕一般的追加不會動到開頭，所以它不會誤判。⚠️ 它**不是**為上面那條讀碼路徑量身做的 ——
/// 那條路徑反而落在它抓不到的那一種（開頭沒變、後面改掉）。
public struct TranscriptCursor: Equatable, Sendable {

    /// 讀一次的結果。
    ///
    /// ⚠️ **「沒有新東西」與「讀不到」是兩件事**，不可以塌縮成同一個值。
    /// 前者是正面證據（我們看了，沒有新的完成）；後者不是證據（我們沒看到）。
    /// 這就是 `~/CLAUDE.md` 那條兩層規矩在這裡的落點，
    /// 反面教材是 `WaitingContextReader.tail` —— 它把三種失敗塌縮成一個 nil，
    /// 而 `TurnCompletionReader` 的檔頭已經把它點名了。
    public enum Read: Equatable, Sendable {
        /// 我們讀到了。`lines` 可能是空的（沒有新記錄）。
        ///
        /// - Parameter fromStart: 這一批是**從檔案的第 0 個 byte 開始**的 ——
        ///   第一次看到這個檔案，或它被整個重寫了。
        ///   ⚠️ 呼叫端必須把這一批當成「補課」而不是「剛發生」：
        ///   app 剛開機時整份 transcript 都是新的，但那些完成**不是我們見證的**。
        ///   （同一個原則寫在 `--trace-finishes` 的開場白裡。）
        case advanced(lines: [String], fromStart: Bool)
        /// 整個讀不到：檔案不見了、沒有權限、seek 失敗。
        case unreadable
    }

    /// 已經從檔案裡**拿走**到第幾個 byte。
    ///
    /// ⚠️ 它不一定停在某一行的開頭 —— 如果最後一次讀到的結尾是半行，
    /// 那半行已經被拿走了（offset 算進去了），暫存在 `partial` 裡。
    /// 第一版讓 offset 停在行首、半行留在檔案裡下次重讀，結果是**半行被讀兩次**：
    /// 「bb」+「bb\n」變成「bbbbbb」而不是「bbbb」。〔測試 aPartialLineIsNeither… 抓到〕
    public private(set) var offset: UInt64 = 0
    /// 上一次讀到的 inode。nil ＝ 還沒讀過。
    public private(set) var inode: UInt64?
    /// 檔案開頭記多少 byte 當指紋。
    ///
    /// 〔推論〕256 是為了蓋住 journal 整個第一行：`launched` 那一行今天只有 19 byte
    /// （〔實測 2026-10-19〕117/117 只有 `type` 一個 key），但 Claude Code 的程式碼裡它可以帶一個
    /// 64 字元的 `hiddenScriptSha256`〔讀碼 2.1.302〕。成本是每份檔案每拍多讀這麼多 byte。
    public static let headLength = 256
    /// 這一份檔案開頭的前 `headLength` 個 byte（讀過多少就記多少）。
    private var head: Data = Data()
    /// 上一次讀到、但還沒有換行的那半行。下一次讀要接在它前面。
    private var partial: Data = Data()

    public init() {}

    /// `stream` 一次讀多少 byte。
    ///
    /// 〔代理量測，合成 150 MB、`swiftc -O`〕1 MB／256 KB／128 KB 耗時分不出差別（1.4–1.8 秒，
    /// 機器忙的時候量的），行程尖峰是 20／16／16 MB（沒有超長行的檔：14／8／7 MB）。
    public static let defaultChunkSize = 256 * 1024

    /// 上一次讀到、還沒有換行的那半行。只給「一次讀完」的呼叫端（`WorkflowJournalReader`）用。
    var unterminatedTail: Data { partial }

    /// 讀走 `url` 從 `offset` 之後新增的完整行，一次收成陣列。
    ///
    /// ⚠️ 整批 `String` 同時活著 —— 大檔不要走這一支。app 走的是 `stream`
    /// （這一支只剩測試在用）。
    public mutating func read(_ url: URL) -> Read {
        var lines: [String] = []
        var fromStart = false
        guard stream(url, begin: { fromStart = $0 },
                     line: { lines.append(String(decoding: $0, as: UTF8.self)) })
        else { return .unreadable }
        return .advanced(lines: lines, fromStart: fromStart)
    }

    /// 讀走 `url` 從 `offset` 之後新增的完整行，**一段一段讀、一行一行交出去**。
    ///
    /// 〔實測，合成 150 MB、`swiftc -O`〕舊寫法整份 `readToEnd`、再接一份 buffer、
    /// 再把每一行變成 `String` 一起交出去，行程尖峰 785 MB。這裡同一時間只留一段
    /// 加上跨段的那半行。
    ///
    /// 讀不到時**不動 offset** —— 檔案暫時消失（rename 的空窗）之後回來，
    /// 不應該整份重播。真的被換掉的話 inode 會不一樣，下一句自己會抓到。
    /// 讀到一半才失敗的話，已經交出去的那幾段算數（offset 只跟著它們走），下一次接著讀。
    ///
    /// - Parameter begin: 讀得到時，在任何一行之前呼叫**恰好一次**。`fromStart` 的意思
    ///   同 `Read.advanced`。
    /// - Parameter line: 一行的 bytes，不含換行，不會是空的。
    /// - Returns: false ＝ 整個讀不到（`begin` 沒被呼叫）。
    public mutating func stream(_ url: URL, chunkSize: Int = Self.defaultChunkSize,
                                begin: (_ fromStart: Bool) -> Void,
                                line: (Data) -> Void) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attrs[.size] as? NSNumber)?.uint64Value,
              let ino = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value,
              let handle = try? FileHandle(forReadingFrom: url)
        else { return false }
        defer { try? handle.close() }

        // 換了一個檔案、或它變短了 → 這一份是新的，從頭讀。
        var rewritten = (inode != nil && inode != ino) || size < offset
        // 同一個 inode、沒有變短 —— 還可能是就地整份重寫成更長的。比開頭。
        if !rewritten, inode != nil, !head.isEmpty {
            guard (try? handle.seek(toOffset: 0)) != nil,
                  let now = try? handle.read(upToCount: head.count)
            else { return false }
            rewritten = now != head
        }
        let first = inode == nil
        if rewritten || first {
            offset = 0
            partial = Data()
            head = Data()
        }
        inode = ino

        guard (try? handle.seek(toOffset: offset)) != nil else { return false }
        begin(rewritten || first)
        // 半行長到 `longLineOver` 之後改接在這裡；只活在這一次呼叫裡。
        var long: LongLine?
        // 每一段自己一個 pool：`read` 回來的緩衝區與解 JSON 的暫時物件
        // 不可以堆到整份讀完才放（app 的一拍是一個 runloop 回合，外層的 pool 那時才排乾）。
        var more = true
        while more {
            more = autoreleasepool {
                // ⚠️ 已經在檔尾時 `read` 回 nil。那是「沒有新東西」，不是讀取失敗。
                guard let chunk = try? handle.read(upToCount: chunkSize), !chunk.isEmpty
                else { return false }
                take(chunk, long: &long, line: line)
                return true
            }
        }
        // 檔尾還是半行：複製回 `partial`，下一次接上去。
        if let long { partial = Data([UInt8](long.data)) }
        return true
    }

    /// 超過這麼長的行不用 `Data` 接。
    static let longLineOver = 512 * 1024

    /// 收下一段：offset、指紋、半行一起往前，完整的行交出去。
    private mutating func take(_ chunk: Data, long: inout LongLine?, line: (Data) -> Void) {
        // 指紋跟著長，直到 `headLength`。這一段是從 `offset` 開始的，
        // 而 head 永遠是「從第 0 個 byte 起、已經拿走的那一段」的前綴。
        if head.count < Self.headLength, UInt64(head.count) == offset {
            head.append(contentsOf: [UInt8](chunk.prefix(Self.headLength - head.count)))
        }
        // bytes 一旦拿走就算數，不管它是不是完整的行。
        offset += UInt64(chunk.count)

        var start = 0
        while let end = Self.newline(in: chunk, from: start) {
            let piece = chunk[(chunk.startIndex + start)..<(chunk.startIndex + end)]
            if long == nil, partial.isEmpty {
                // 整行都在這一段裡（絕大多數）—— 不複製。
                if !piece.isEmpty { line(piece) }
            } else {
                keep(piece, long: &long)
                if let whole = long {
                    long = nil
                    line(whole.data)
                } else {
                    line(partial)
                    partial = Data()
                }
            }
            start = end + 1
        }
        // 後面沒有換行的那截留到下一段（或下一次讀）。
        if start < chunk.count {
            keep(chunk[(chunk.startIndex + start)...], long: &long)
        }
    }

    /// 把一截還沒結束的行接起來：短的放 `partial`，長了就整條搬到 `long`。
    /// ⚠️ 兩邊都是**複製**，不留著切片 —— 那會把整段緩衝區一起留住。
    private mutating func keep(_ piece: Data, long: inout LongLine?) {
        if long == nil, partial.count + piece.count > Self.longLineOver {
            long = LongLine(starting: partial)
            partial = Data()
        }
        if let long {
            long.append(piece)
        } else {
            partial.append(contentsOf: [UInt8](piece))
        }
    }

    /// 下一個換行離 `chunk` 開頭幾個 byte。
    private static func newline(in chunk: Data, from start: Int) -> Int? {
        chunk.withUnsafeBytes { raw in
            guard start < raw.count, let base = raw.baseAddress,
                  let hit = memchr(base + start, 0x0A, raw.count - start)
            else { return nil }
            return base.distance(to: UnsafeRawPointer(hit))
        }
    }
}

/// 接超長行用的匿名記憶體：放掉時整塊 `munmap`，直接還給系統。
///
/// 〔代理量測，`swiftc -O`〕重複用 `Data.append` 接約 6 MB 的行，行程的 footprint 每條多 6 MB、
/// 20 條到 127 MB（釋放掉的大區塊留在 libmalloc 的快取裡）；同樣的事用 `mmap` 停在 2 MB。
/// 放在整條讀取路徑上量（合成 150 MB、各含兩條 6 MB 行的檔連讀 10 份）是 133 MB 對 9 MB。
/// ⚠️ 這只解掉「接行」那一半；解 JSON 那一半靠 `TranscriptFacts.slimmed`。
///
/// `@unchecked Sendable`：只活在一次 `stream` 呼叫裡，交出去之後不再寫。
private final class LongLine: @unchecked Sendable {
    private var base: UnsafeMutableRawPointer
    private var capacity: Int
    private var count = 0

    init(starting head: Data) {
        capacity = 2 * TranscriptCursor.longLineOver
        base = Self.map(capacity)
        append(head)
    }

    deinit { munmap(base, capacity) }

    func append(_ piece: Data) {
        if count + piece.count > capacity {
            var bigger = capacity
            while count + piece.count > bigger { bigger *= 2 }
            let moved = Self.map(bigger)
            memcpy(moved, base, count)
            munmap(base, capacity)
            (base, capacity) = (moved, bigger)
        }
        piece.withUnsafeBytes { raw in
            if let from = raw.baseAddress { memcpy(base + count, from, raw.count) }
        }
        count += piece.count
    }

    /// 目前接到的內容，**不複製**。回傳的 `Data` 活多久，這塊記憶體就留多久。
    var data: Data {
        Data(bytesNoCopy: base, count: count, deallocator: .custom { _, _ in _ = self })
    }

    private static func map(_ size: Int) -> UnsafeMutableRawPointer {
        guard let p = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0),
              p != MAP_FAILED
        else { fatalError("mmap \(size) bytes") }
        return p
    }
}
