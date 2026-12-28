import AppKit

/// `--render-usage <png> [情境] [--size 寬x高]`：用量頁離屏渲染（合成資料，一律深色、2x）。
///
/// 畫的是跟 app 一樣的 `UsagePageView`＋`UsagePageModel`，不開視窗、不讀任何使用者的檔。
@MainActor
enum RenderUsage {
    static func run(arguments: [String]) {
        guard let i = arguments.firstIndex(of: "--render-usage") else { return }
        var positional: [String] = []
        var size = SettingsWindow.size
        var rest = arguments[(i + 1)...].makeIterator()
        while let argument = rest.next() {
            if argument == "--size" {
                let parts = (rest.next() ?? "").split(separator: "x").compactMap { Double($0) }
                guard parts.count == 2 else { print("--size 要寫成 寬x高"); exit(2) }
                size = NSSize(width: parts[0], height: parts[1])
            } else {
                positional.append(argument)
            }
        }
        let path = positional.first ?? "./usage.png"
        let scenario = positional.count > 1 ? positional[1] : "all"
        guard let model = UsageDemo.model(scenario) else {
            print("認得的情境：\(UsageDemo.scenarios.joined(separator: "|"))"); exit(2)
        }
        guard RenderPreferences.snapshot(UsagePageView(model: model), size: size, dark: true,
                                         path: path) != nil else { exit(1) }
        print("用量頁（\(scenario)，合成資料）已渲染 → \(path)  (\(Int(size.width))×\(Int(size.height))pt)")
    }
}
