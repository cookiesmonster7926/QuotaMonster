import Observation
import QuotaMonsterCore

/// 面板用量段的資料，以及「面板這一邊有沒有人在看用量」。
///
/// 摘要只在面板開著時算：打開、帳本更新（跨日也靠它：有人看時一分鐘一輪）、偏好換了。
/// 一樣的摘要不寫回去，所以一拍不重畫。
@Observable @MainActor
final class PanelUsageModel {
    private(set) var summary: UsagePanelSummary?
    private(set) var status = UsagePageStatus.preparing
    /// 面板打開過幾次。版面拿它重排一次（`PanelUsageRoom.opening`）。
    private(set) var openings = 0
    /// 這次打開期間在上限高度放不下、收掉過：那一段從 view 樹拿掉，關掉面板才清。
    private(set) var dropped = false

    @ObservationIgnored private let store: DataStore
    @ObservationIgnored private let feeds: MainFeeds?
    @ObservationIgnored private var isOpen = false
    /// 版面說這一段放得下。還沒排過版＝不知道，不當作放得下。
    @ObservationIgnored private var fits = false
    /// 上一次回報給監看器的值。
    @ObservationIgnored private var watching = false

    /// - Parameter feeds: nil ＝ 沒有資料來源（`--render-panel`，內容由 `seed` 給）。
    init(store: DataStore, feeds: MainFeeds?) {
        self.store = store
        self.feeds = feeds
        feeds?.onUsageChange(by: .panel) { [weak self] in self?.refresh() }
        follow()
    }

    /// 開關開著、而且是完整版面（簡易版面不放這一段）。
    var isOn: Bool { store.preferences.panelUsageOn && store.panelStyle == .full }

    func open() {
        isOpen = true
        openings += 1
        refresh()
        report()
    }

    func close() {
        isOpen = false
        fits = false
        dropped = false
        report()
    }

    /// 版面排完回報：高度放不放得下這一段。
    func placed(fits: Bool) {
        // 收掉之後才輪到的舊回報不可以讓監看器以為還有人在看。
        self.fits = fits && !dropped
        report()
    }

    /// 版面說上限高度放不下這一段。關著時的回報不算。
    func overflowed() {
        guard isOpen, !dropped else { return }
        dropped = true
        fits = false
        report()
    }

    /// 只給 `--render-panel`：合成的內容。
    func seed(summary: UsagePanelSummary?, status: UsagePageStatus) {
        self.summary = summary
        self.status = status
    }

    /// 開關、版面、單位換了就跟上，面板開不開都登記著。
    private func follow() {
        withObservationTracking {
            _ = (isOn, store.preferences.tokenUnitChoice)
        } onChange: { [weak self] in
            // 這裡是「快要換」的時候：排到下一拍才讀得到新的值，也重新登記。
            Task { @MainActor in self?.follow() }
        }
        refresh()
        report()
    }

    private func refresh() {
        guard isOpen, isOn, let feeds else { return }
        let state = feeds.usage.state
        let newSummary = state.value?.panelSummary(now: feeds.now(),
                                                   updatedAt: state.updatedAt,
                                                   unit: store.preferences.tokenUnitChoice)
        let newStatus = UsagePageStatus(state)
        if summary != newSummary { summary = newSummary }
        if status != newStatus { status = newStatus }
    }

    private func report() {
        let now = isOpen && isOn && fits
        guard now != watching else { return }
        watching = now
        feeds?.setUsageWatched(now, by: .panel)
    }
}
