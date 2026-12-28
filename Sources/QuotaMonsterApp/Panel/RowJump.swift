import SwiftUI

/// 按一列要做的事。用類別：同一個實例傳下去，環境值不會每次重畫都算換了。
@MainActor
final class SessionJump {
    let run: (Int32) -> Void
    /// false ＝ 叫不到任何 app，那一列按不了。
    let canReach: (Int32) -> Bool

    init(canReach: @escaping (Int32) -> Bool = { _ in true },
         _ run: @escaping (Int32) -> Void) {
        self.canReach = canReach
        self.run = run
    }
}

extension EnvironmentValues {
    /// nil ＝ 沒接（診斷、測試），列按不了。
    @Entry var sessionJump: SessionJump? = nil
}

/// 本機的列：整列按得到，滑過去底色亮一階。列上原有的按鈕是子視圖，點擊由它們先拿走。
/// 別台電腦的列不掛這個，所以滑過去沒有反應。
struct RowJumpArea: ViewModifier {
    /// nil ＝ 這一列沒有地方可跳。
    let pid: Int32?
    /// 診斷指定「游標停在哪一列」比的那個。
    let rowID: String
    let corner: CGFloat

    @Environment(\.sessionJump) private var jump
    @Environment(\.forcedHoverRow) private var forcedHover
    @State private var hovering = false

    func body(content: Content) -> some View {
        if let pid, let jump, jump.canReach(pid) {
            content
                .background(RoundedRectangle(cornerRadius: corner).fill(.quaternary)
                    .opacity(hovering || forcedHover == rowID ? 1 : 0))
                .contentShape(Rectangle())
                .onTapGesture { jump.run(pid) }
                .onHover { hovering = $0 }
                .accessibilityAction(named: "跳到這個 session") { jump.run(pid) }
        } else {
            content
        }
    }
}
