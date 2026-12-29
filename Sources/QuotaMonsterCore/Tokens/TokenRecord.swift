import Foundation

/// 四種 token 的數量。
public struct TokenCounts: Equatable, Sendable {
    public var input: Int
    public var cacheCreation: Int
    public var cacheRead: Int
    public var output: Int

    public init(input: Int = 0, cacheCreation: Int = 0, cacheRead: Int = 0, output: Int = 0) {
        self.input = input
        self.cacheCreation = cacheCreation
        self.cacheRead = cacheRead
        self.output = output
    }

    public var total: Int { input + cacheCreation + cacheRead + output }

    public static func += (lhs: inout TokenCounts, rhs: TokenCounts) {
        lhs.input += rhs.input
        lhs.cacheCreation += rhs.cacheCreation
        lhs.cacheRead += rhs.cacheRead
        lhs.output += rhs.output
    }

    /// 四個數字**各自**取大的那一個。同一則訊息在 transcript 裡會出現好幾次，
    /// 數字不一定一樣，只取第一次看到的會少算。
    mutating func formMaximum(_ other: TokenCounts) {
        input = max(input, other.input)
        cacheCreation = max(cacheCreation, other.cacheCreation)
        cacheRead = max(cacheRead, other.cacheRead)
        output = max(output, other.output)
    }
}

/// 一則訊息的用量。不含任何對話內容；`cwd` 是專案路徑，所以只存在本機。
public struct TokenRecord: Equatable, Sendable {
    public var messageID: String
    public var requestID: String
    /// Unix epoch 毫秒。
    public var timestampMillis: Int64
    /// nil ＝ 那一行沒寫，不知道。
    public var cwd: String?
    public var model: String?
    public var isSubagent: Bool
    public var counts: TokenCounts
    /// 哪個帳號。transcript 的行裡沒有，目前一律 nil（不知道）；欄位先留著。
    public var account: String?

    public init(messageID: String, requestID: String, timestampMillis: Int64, cwd: String?,
                model: String?, isSubagent: Bool, counts: TokenCounts, account: String? = nil) {
        self.messageID = messageID
        self.requestID = requestID
        self.timestampMillis = timestampMillis
        self.cwd = cwd
        self.model = model
        self.isSubagent = isSubagent
        self.counts = counts
        self.account = account
    }
}

/// 彙總時把模型歸成幾類。
public enum TokenModelFamily: Int, CaseIterable, Hashable, Sendable {
    case opus, sonnet, haiku, fable
    /// 認不得、或那一行沒寫模型。
    case other

    public init(model: String?) {
        let name = model?.lowercased() ?? ""
        self = name.contains("opus") ? .opus
            : name.contains("sonnet") ? .sonnet
            : name.contains("haiku") ? .haiku
            : name.contains("fable") ? .fable : .other
    }
}
