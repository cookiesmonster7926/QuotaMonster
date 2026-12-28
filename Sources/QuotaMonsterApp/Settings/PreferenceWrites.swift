import QuotaMonsterCore

/// 偏好的寫入。小視窗與設定頁**走同一支** —— 兩邊各寫一份的話，
/// 夾限與「要一起寫的兩格」會漂開。
extension DataStore {

    private func edit(_ change: (inout Preferences) -> Void) {
        var p = preferences
        change(&p)
        setPreferences(p)
    }

    private func cycled<T: Equatable>(_ all: [T], from current: T, by step: Int) -> T? {
        guard !all.isEmpty else { return nil }
        let i = all.firstIndex(of: current) ?? 0
        return all[((i + step) % all.count + all.count) % all.count]
    }

    func cyclePanelStyle(_ step: Int) {
        if let next = cycled(PanelStyle.allCases, from: panelStyle, by: step) { setPanelStyle(next) }
    }

    func cycleChartStyle(_ step: Int) {
        let next = cycled(ChartStyle.allCases, from: chartStyle, by: step)
        edit { $0.chartStyle = next }
    }

    var alertSoundChoice: AlertSoundChoice {
        preferences.alertSound ?? .named(AlertSound.defaultName)
    }

    /// 「不出聲」排在最後 —— 往右轉不會第一下就把聲音關掉。
    func cycleAlertSound(_ step: Int, among sounds: [String]) {
        let all = sounds.map { AlertSoundChoice.named($0) } + [.silent]
        let next = cycled(all, from: alertSoundChoice, by: step)
        edit { $0.alertSound = next }
    }

    var morningHour: Int { preferences.morningHour ?? MutePolicy.morningHour }

    func setMorningHour(_ hour: Int) { edit { $0.morningHour = hour } }

    func setContextYellow(_ percent: Int) { edit { $0.contextYellow = percent } }

    func setContextRed(_ percent: Int) { edit { $0.contextRed = percent } }

    /// ⚠️ 兩個一起寫 —— `Preferences.sanitised()` 對這一組是「要嘛都有、
    /// 要嘛整組丟掉」，只寫一邊等於把整組清掉。
    func setQuota(critical: Double, tight: Double) {
        let fixed = QuotaThresholds(critical: critical, tight: tight)
        edit {
            $0.quotaCritical = fixed.critical
            $0.quotaTight = fixed.tight
        }
    }

    func cycleProjectGrouping(_ step: Int) {
        let next = cycled(ProjectGroupingMode.allCases, from: preferences.projectGroupingChoice,
                          by: step)
        edit { $0.projectGrouping = next }
    }

    func cycleTokenUnit(_ step: Int) {
        let next = cycled(TokenUnit.allCases, from: preferences.tokenUnitChoice, by: step)
        edit { $0.tokenUnit = next }
    }

    func setShowsPanelUsage(_ on: Bool) { edit { $0.showsPanelUsage = on } }

    func setReadsUsageReport(_ on: Bool) { edit { $0.readsUsageReport = on } }

    /// 空白＝拿掉暱稱（`Preferences.sanitised()`）。
    func setNickname(_ text: String, key: String) {
        edit {
            var names = $0.accountNicknames ?? [:]
            names[key] = text
            $0.accountNicknames = names
        }
    }
}
