import Foundation
import Testing

/// 兩個監看器測試共用的替身。假資料全部是編的。
final class MonitorClock: @unchecked Sendable {
    static let start = Date(timeIntervalSince1970: 1_000_000)
    private let lock = NSLock()
    private var time = MonitorClock.start
    var now: Date { lock.withLock { time } }
    func advance(_ s: TimeInterval) { lock.withLock { time = time.addingTimeInterval(s) } }
}

/// 有鎖的盒子：替身在背景寫、測試在主執行緒讀。
final class Locked<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T { lock.withLock { stored } }
    func mutate<R>(_ change: (inout T) -> R) -> R { lock.withLock { change(&stored) } }
}

/// 上限只是「真的壞了」的保險：成立就立刻往下走。整套平行跑、機器又忙時 20 秒不夠。
@MainActor
func monitorWait(_ limit: TimeInterval = 60, _ done: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(limit)
    while !done() && Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
}

func monitorHome() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("qm-monitor-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
