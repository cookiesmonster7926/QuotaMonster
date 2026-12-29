import Darwin

/// pid → `ProcessConfigDir`。取 bytes 的那一段可以換成替身。
///
/// 原始 bytes 是那個行程的整個環境：解析完就丟，不存、不記錄。
public struct ProcessConfigDirReader: Sendable {

    private let argumentsOf: @Sendable (Int32) -> [UInt8]?

    public init(argumentsOf: @escaping @Sendable (Int32) -> [UInt8]?
                    = ProcessConfigDirReader.systemArguments) {
        self.argumentsOf = argumentsOf
    }

    public func configDir(of pid: Int32) -> ProcessConfigDir {
        guard let bytes = argumentsOf(pid) else { return .unknown }
        return ProcessConfigDir.parse(processArguments: bytes)
    }

    /// `sysctl(KERN_PROCARGS2)`。行程不在、不是同一個使用者的、pid 不合法都回 nil。
    ///
    /// ⚠️ buffer 一定要給到 `KERN_ARGMAX`：給小了核心回的是**尾段**，解出來是錯的。
    public static func systemArguments(_ pid: Int32) -> [UInt8]? {
        guard pid > 0 else { return nil }
        var argmax: Int32 = 0
        var size = MemoryLayout<Int32>.stride
        var limit: [Int32] = [CTL_KERN, KERN_ARGMAX]
        guard sysctl(&limit, u_int(limit.count), &argmax, &size, nil, 0) == 0, argmax > 0
        else { return nil }

        var buffer = [UInt8](repeating: 0, count: Int(argmax))
        var length = buffer.count
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        guard sysctl(&mib, u_int(mib.count), &buffer, &length, nil, 0) == 0, length > 0
        else { return nil }
        return Array(buffer[0..<length])
    }
}
