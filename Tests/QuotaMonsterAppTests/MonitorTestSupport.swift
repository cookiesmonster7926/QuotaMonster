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

/// 等背景工作的上限，只是「真的壞了」的保險。
///
/// ⚠️ 不可以只看牆上的時鐘：整套一起跑時，畫面測試佔住主執行緒四十秒以上〔實測〕，
/// 這段時間一次都檢查不到，機器一忙就變成假的逾時。所以時間到了、而且真的檢查過
/// 五百次，才算等不到。
struct Patience {
    private let deadline: Date
    private var checks = 0
    init(_ limit: TimeInterval = 60) { deadline = Date().addingTimeInterval(limit) }
    /// 每檢查一次叫一次。false ＝ 不等了。
    mutating func left() -> Bool {
        checks += 1
        return Date() < deadline || checks <= 500
    }
}

/// 閘門自己打開的上限：只求行程不會永遠卡住，比 `scripts/test_ci.sh` 的上限長。
///
/// ⚠️ 不可以縮回一兩分鐘：慢的機器上，畫面測試佔住主執行緒七十幾秒〔實測，GitHub 的機器〕，
/// 「取消」還沒輪到，閘門就先開了，測試假紅。
func gateLimit() -> DispatchTime { .now() + gateSeconds }
let gateSeconds: TimeInterval = 900

/// 成立就立刻往下走，上限見 `Patience`。
@MainActor
func monitorWait(_ limit: TimeInterval = 60, _ done: () -> Bool) async throws {
    var patience = Patience(limit)
    while !done() && patience.left() { try await Task.sleep(for: .milliseconds(5)) }
}

func monitorHome() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("qm-monitor-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
