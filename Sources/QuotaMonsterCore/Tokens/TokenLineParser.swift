import Foundation

/// 一行不計的原因。呼叫端自己累計，供診斷。
public enum TokenSkip: Hashable, Sendable, CaseIterable {
    /// 不是用量的行：沒有 `usage`、不是 `assistant`、沒有 `message.usage` 物件。
    case notUsage
    /// 有 `usage` 字樣但整行解不開（例如寫到一半）。
    case malformed
    /// 模型是 `<synthetic>`：不是真的打了 API。
    case synthetic
    /// 缺 `message.id` 或 `requestId`，沒辦法去重。
    case missingKey
    /// 沒有可解析的 `timestamp`。
    case badTimestamp
    /// 某個 token 數是負數、非整數、超大值或不是數字。
    case badNumber
}

public enum TokenLineResult: Equatable, Sendable {
    case record(TokenRecord)
    case skipped(TokenSkip)

    public var record: TokenRecord? {
        if case .record(let r) = self { return r }
        return nil
    }
}

/// transcript 的一行 → 一筆用量紀錄。
///
/// ⚠️ 用 `JSONSerialization` ＋ `as?`，不用 Codable（這個 repo 讀所有外部資料都是這樣）。
public enum TokenLineParser {

    /// 單一欄位的上限。一次請求不可能有十億個 token；超過就是壞資料。
    public static let maxTokens = 1_000_000_000

    /// 時間（epoch 毫秒）的上限，不含；大約西元 5138 年。帳本讀回時用同一個，
    /// 解析放得比它寬的話，寫進去的那一行永遠讀不回來。
    static let maxMillis: Int64 = 100_000_000_000_000

    /// `line` 可以是切片，結尾有沒有換行都行。
    public static func parse(_ line: Data, isSubagent: Bool) -> TokenLineResult {
        // 絕大多數的行不是用量。先用 bytes 比對排除，不要每一行都解 JSON。
        guard mentionsUsage(line) else { return .skipped(.notUsage) }
        guard let root = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
        else { return .skipped(.malformed) }
        guard root["type"] as? String == "assistant",
              let message = root["message"] as? [String: Any],
              let usage = message["usage"] as? [String: Any]
        else { return .skipped(.notUsage) }

        let model = nonEmpty(message["model"])
        // 排在查鍵之前：這種行可能同時缺 requestId，要算在它自己那一類。
        guard model != "<synthetic>" else { return .skipped(.synthetic) }
        guard let messageID = nonEmpty(message["id"]), let requestID = nonEmpty(root["requestId"])
        else { return .skipped(.missingKey) }
        guard let millis = (root["timestamp"] as? String).flatMap(epochMillis),
              millis.magnitude < maxMillis
        else { return .skipped(.badTimestamp) }
        guard let input = tokenCount(usage["input_tokens"]),
              let cacheCreation = tokenCount(usage["cache_creation_input_tokens"]),
              let cacheRead = tokenCount(usage["cache_read_input_tokens"]),
              let output = tokenCount(usage["output_tokens"])
        else { return .skipped(.badNumber) }

        return .record(TokenRecord(
            messageID: messageID, requestID: requestID, timestampMillis: millis,
            cwd: nonEmpty(root["cwd"]), model: model, isSubagent: isSubagent,
            counts: TokenCounts(input: input, cacheCreation: cacheCreation,
                                cacheRead: cacheRead, output: output)))
    }

    private static func mentionsUsage(_ line: Data) -> Bool {
        line.withUnsafeBytes { bytes in
            "\"usage\"".withCString { needle in
                guard let base = bytes.baseAddress else { return false }
                return memmem(base, bytes.count, needle, strlen(needle)) != nil
            }
        }
    }

    private static func nonEmpty(_ value: Any?) -> String? {
        guard let s = value as? String, !s.isEmpty else { return nil }
        return s
    }

    /// 缺席或 null ＝ 那一種 token 就是沒有（0）。回 nil ＝ 壞資料。
    private static func tokenCount(_ value: Any?) -> Int? {
        guard let value, !(value is NSNull) else { return 0 }
        // JSON 的 true 橋接出來也是 NSNumber，要另外擋。
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID()
        else { return nil }
        let d = number.doubleValue
        guard d.isFinite, d >= 0, d <= Double(maxTokens), d == d.rounded() else { return nil }
        return Int(d)
    }

    /// `YYYY-MM-DDTHH:MM:SS[.fff…]Z` → epoch 毫秒（多的小數位捨去）。
    ///
    /// 自己解而不用 `ResetTimestamp`：那一支每次建一個 `ISO8601DateFormatter`，
    /// 這裡一次全掃要呼叫幾十萬次。
    private static func epochMillis(_ text: String) -> Int64? {
        let b = Array(text.utf8)
        guard b.count >= 20, b.last == UInt8(ascii: "Z"),
              b[4] == UInt8(ascii: "-"), b[7] == UInt8(ascii: "-"), b[10] == UInt8(ascii: "T"),
              b[13] == UInt8(ascii: ":"), b[16] == UInt8(ascii: ":") else { return nil }

        func number(_ range: Range<Int>) -> Int? {
            var value = 0
            for i in range {
                let digit = Int(b[i]) - 48
                guard (0...9).contains(digit) else { return nil }
                value = value * 10 + digit
            }
            return value
        }
        guard let year = number(0..<4), let month = number(5..<7), let day = number(8..<10),
              let hour = number(11..<13), let minute = number(14..<16),
              let second = number(17..<19),
              (1...12).contains(month), hour < 24, minute < 60, second < 60 else { return nil }
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let length = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][month - 1]
        guard (1...length).contains(day) else { return nil }

        var millis = 0
        if b.count > 20 {
            // 小數部分在第 20 個 byte 起、到 Z 之前，至少一位。
            let end = b.count - 1
            guard b[19] == UInt8(ascii: "."), end > 20,
                  b[20..<end].allSatisfy({ (48...57).contains($0) }) else { return nil }
            var scale = 100
            for i in 20..<min(end, 23) {
                millis += (Int(b[i]) - 48) * scale
                scale /= 10
            }
        }

        // 公曆日期 → 1970-01-01 起的天數。把一年當成從三月開始，閏日就落在年尾。
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yearOfEra = y - era * 400
        let dayOfYear = (153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        let days = era * 146_097 + dayOfEra - 719_468
        let seconds = days * 86_400 + hour * 3_600 + minute * 60 + second
        return Int64(seconds) * 1_000 + Int64(millis)
    }
}
