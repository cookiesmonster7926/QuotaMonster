import Foundation

/// 紀錄資料夾「有沒有變」的指紋，給 `UsageLedgerMonitor` 在什麼都沒變時跳過整輪
/// （不然每一輪都要把整本帳本載進記憶體）。
///
/// 看的是每個 `.jsonl` 的路徑、inode、大小 —— 跟 `TokenUsageUpdater` 決定要不要開檔用的
/// 是同一組：指紋沒變，它一個檔都不會開。
enum LogFingerprint {

    /// nil ＝ 沒辦法確定（資料夾列不出來、有東西看不到），呼叫端要照常跑一輪。
    /// 值只在同一次執行裡能比。
    ///
    /// - Parameter zone: 時區。日與小時怎麼切跟它有關，換了時區結果要重做。
    static func of(_ projects: URL, zone: String) -> Int? {
        let root = projects.resolvingSymlinksInPath()
        let fm = FileManager.default
        var unsure = false
        guard (try? fm.contentsOfDirectory(atPath: root.path)) != nil,
              let walker = fm.enumerator(at: root, includingPropertiesForKeys: nil, options: [],
                                         errorHandler: { _, _ in
                                             unsure = true
                                             return true
                                         })
        else { return nil }
        var zoneHash = Hasher()
        zoneHash.combine(zone)
        // 逐檔相加，跟走訪順序無關。
        var sum = zoneHash.finalize()
        while let url = walker.nextObject() as? URL {
            autoreleasepool {
                guard url.pathExtension == "jsonl" else { return }
                var info = stat()
                guard stat(url.path, &info) == 0 else {
                    unsure = true
                    return
                }
                guard info.st_mode & S_IFMT == S_IFREG else { return }
                var file = Hasher()
                file.combine(url.path)
                file.combine(info.st_ino)
                file.combine(info.st_size)
                sum &+= file.finalize()
            }
        }
        return unsure ? nil : sum
    }
}
