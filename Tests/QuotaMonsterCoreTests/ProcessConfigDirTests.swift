import Testing
import Foundation
@testable import QuotaMonsterCore

/// ⚠️ 這個檔的斷言失敗時 swift-testing 會把運算式裡的值印出來。
/// **真實行程的環境與原始 bytes 不可以出現在 `#expect`／`#require` 的運算式裡** ——
/// 先算成 Bool 或只含設定目錄的值再斷言。
@Suite("ProcessConfigDir")
struct ProcessConfigDirTests {

    /// `KERN_PROCARGS2` 的版面：argc、執行檔路徑、補零、argv、環境、一個空字串、補零、
    /// 核心自己附的字串。〔實測 macOS 27.2，用環境完全受控的子行程看的〕
    static func procargs(argv: [String] = ["claude"], env: [String], argc: Int32? = nil,
                         execPath: String = "/opt/acct-a/bin/claude",
                         trailer: [String] = ["ptr_munge=", "main_stack="]) -> [UInt8] {
        var out = withUnsafeBytes(of: (argc ?? Int32(argv.count)).littleEndian) { Array($0) }
        func put(_ s: String) { out += Array(s.utf8); out.append(0) }
        put(execPath)
        out += [0, 0, 0, 0, 0]
        argv.forEach(put)
        env.forEach(put)
        out += [0, 0, 0, 0]
        trailer.forEach(put)
        out += [0, 0, 0]
        return out
    }

    private func parse(_ bytes: [UInt8]) -> ProcessConfigDir {
        ProcessConfigDir.parse(processArguments: bytes)
    }

    @Test("讀到環境、沒有這個變數 → default")
    func absentIsDefault() {
        #expect(parse(Self.procargs(env: ["HOME=/tmp/acct-a", "TERM=xterm"])) == .default)
    }

    @Test("有這個變數 → directory")
    func presentIsDirectory() {
        let bytes = Self.procargs(env: ["TERM=xterm", "CLAUDE_CONFIG_DIR=/tmp/.claude-acct-b", "A=1"])
        #expect(parse(bytes) == .directory("/tmp/.claude-acct-b"))
    }

    @Test("值是空的 → default")
    func emptyValueIsDefault() {
        #expect(parse(Self.procargs(env: ["CLAUDE_CONFIG_DIR=", "TERM=xterm"])) == .default)
    }

    @Test("argv 裡的同名字串不是環境變數")
    func argvIsNotEnvironment() {
        let argv = ["claude", "-p", "CLAUDE_CONFIG_DIR=/tmp/argv-trap"]
        #expect(parse(Self.procargs(argv: argv, env: ["TERM=xterm"])) == .default)
        #expect(parse(Self.procargs(argv: argv, env: ["CLAUDE_CONFIG_DIR=/tmp/real"]))
                == .directory("/tmp/real"))
    }

    @Test("argv 裡有空字串參數，不影響環境的起點")
    func emptyArgumentStillCounts() {
        let argv = ["claude", "--setting-sources", "", "CLAUDE_CONFIG_DIR=/tmp/argv-trap"]
        #expect(parse(Self.procargs(argv: argv, env: ["TERM=xterm"])) == .default)
    }

    @Test("核心附在環境後面的字串不算環境")
    func trailerIsNotEnvironment() {
        let bytes = Self.procargs(env: ["TERM=xterm"], trailer: ["CLAUDE_CONFIG_DIR=/tmp/trailer-trap"])
        #expect(parse(bytes) == .default)
    }

    @Test("名字只是相似的變數不算")
    func similarNamesDoNotMatch() {
        let bytes = Self.procargs(env: ["CLAUDE_CONFIG_DIR_OLD=/tmp/x", "XCLAUDE_CONFIG_DIR=/tmp/y",
                                        "CLAUDE_CONFIG_DIR"])
        #expect(parse(bytes) == .default)
    }

    @Test("重複出現時取第一個（getenv 的行為）")
    func firstOccurrenceWins() {
        let bytes = Self.procargs(env: ["CLAUDE_CONFIG_DIR=/tmp/first", "CLAUDE_CONFIG_DIR=/tmp/second"])
        #expect(parse(bytes) == .directory("/tmp/first"))
    }

    @Test("環境區是空的 → unknown（SIP 保護的行程，核心不給環境）")
    func emptyEnvironmentIsUnknown() {
        #expect(parse(Self.procargs(env: [])) == .unknown)
        // 〔實測 macOS 27.2，/bin/sleep〕buffer 停在 argv 最後一個字串的結尾。
        var stripped: [UInt8] = [1, 0, 0, 0]
        stripped += Array("/bin/x".utf8) + [0, 0] + Array("x".utf8) + [0]
        #expect(parse(stripped) == .unknown)
    }

    @Test("在環境區結束之前任何一處截斷 → unknown")
    func truncationIsUnknown() {
        for env in [["TERM=xterm", "A=1"], ["CLAUDE_CONFIG_DIR=/tmp/acct-a", "A=1"]] {
            let full = Self.procargs(env: env, trailer: [])
            // trailer 是空的：最後 7 個 byte 是 4 個補零加 3 個補零，第一個就是環境區的結束字串。
            let terminator = full.count - 7
            #expect(parse(Array(full[0...terminator])) != .unknown)
            for length in 0...terminator {
                #expect(parse(Array(full[0..<length])) == .unknown, "前 \(length) 個 byte")
            }
        }
    }

    @Test("格式不對 → unknown")
    func malformedIsUnknown() {
        let env = ["CLAUDE_CONFIG_DIR=/tmp/acct-a"]
        #expect(parse([]) == .unknown)
        #expect(parse([1, 0, 0]) == .unknown)
        #expect(parse(Self.procargs(env: env, argc: 0)) == .unknown)
        #expect(parse(Self.procargs(env: env, argc: -1)) == .unknown)
        #expect(parse(Self.procargs(env: env, argc: 500)) == .unknown)
        #expect(parse([1, 0, 0, 0] + Array("/no/terminator".utf8)) == .unknown)
    }

    @Test("值不是 UTF-8 → unknown；別的變數不是 UTF-8 不影響")
    func nonUTF8() {
        var bad = Self.procargs(env: ["CLAUDE_CONFIG_DIR=/tmp/Z"], trailer: [])
        bad[bad.lastIndex(of: UInt8(ascii: "Z"))!] = 0xFF
        #expect(parse(bad) == .unknown)
        var other = Self.procargs(env: ["OTHER=Z", "TERM=xterm"], trailer: [])
        other[other.lastIndex(of: UInt8(ascii: "Z"))!] = 0xFF
        #expect(parse(other) == .default)
    }

    @Test("尾端斜線拿掉，根目錄保留；明寫預設目錄仍是 directory")
    func normalizesTrailingSlash() {
        func dir(_ v: String) -> ProcessConfigDir {
            parse(Self.procargs(env: ["CLAUDE_CONFIG_DIR=" + v]))
        }
        #expect(dir("/tmp/acct-a/") == .directory("/tmp/acct-a"))
        #expect(dir("/tmp/acct-a///") == .directory("/tmp/acct-a"))
        #expect(dir("/") == .directory("/"))
        #expect(dir("/tmp/acct-a/.claude") == .directory("/tmp/acct-a/.claude"))
    }
}

@Suite("ProcessConfigDirReader")
struct ProcessConfigDirReaderTests {

    @Test("讀不到 bytes → unknown，不是 default")
    func unreadableIsUnknown() {
        let reader = ProcessConfigDirReader(argumentsOf: { _ in nil })
        #expect(reader.configDir(of: 90001) == .unknown)
    }

    @Test("用要問的那個 pid 去讀，結果交給解析")
    func passesPidThrough() {
        let reader = ProcessConfigDirReader(argumentsOf: { pid in
            ProcessConfigDirTests.procargs(env: ["CLAUDE_CONFIG_DIR=/tmp/pid-\(pid)"])
        })
        #expect(reader.configDir(of: 90001) == .directory("/tmp/pid-90001"))
    }

    @Test("讀得到測試行程自己的真實環境")
    func readsOwnEnvironment() {
        // ⚠️ 整塊環境不可以進 `#expect` 的運算式（失敗時會被印出來）。
        let own = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"] ?? ""
        var trimmed = own
        while trimmed.count > 1, trimmed.hasSuffix("/") { trimmed.removeLast() }
        let expected: ProcessConfigDir = own.isEmpty ? .default : .directory(trimmed)
        let matches = ProcessConfigDirReader().configDir(of: getpid()) == expected
        #expect(matches, "自己行程讀到的設定目錄與 ProcessInfo 不一致")
    }

    @Test("不存在或不合法的 pid 讀不到")
    func missingPidIsNil() {
        for pid: Int32 in [999_999, 0, -1] {
            let isNil = ProcessConfigDirReader.systemArguments(pid) == nil
            #expect(isNil, "pid \(pid)")
        }
    }
}
