import SwiftUI
import QuotaMonsterCore

// 偏好的控制項。小視窗與設定頁共用同一批。
//
// ⚠️ 全部只用 `Button` 與 `Text` 拼：`Menu`／`Picker`／`Stepper` 是 AppKit 包的控制項，
// 離屏渲染畫不出來（見 `PreferencesView` 檔頭）。
//
// 識別字的格式是 `pref.<Preferences 的欄位名>.<動作>`，測試靠它把「按了哪一顆」
// 對回「寫了哪一格」。

/// 可以按的小色塊（樣張上的值）。
struct PrefChip<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .font(.system(size: 11.5))
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.09)))
    }
}

/// 只有符號的小鍵。到界的那一邊直接不能按（而不是可以按但沒反應）。
struct PrefSymbolButton: View {
    let id: String
    let symbol: String
    let label: String
    var enabled = true
    let act: () -> Void

    var body: some View {
        Button(action: act) {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
                .foregroundStyle(enabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.quaternary))
                .frame(width: 16, height: 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }
}

/// `‹ 值 ›`。
struct PrefCycle: View {
    let field: String
    /// 可及性標籤裡要講得出是哪一項。
    let name: String
    let value: String
    let step: (Int) -> Void

    var body: some View {
        HStack(spacing: 6) {
            PrefSymbolButton(id: "pref.\(field).previous", symbol: "chevron.left",
                             label: "\(name)，上一個") { step(-1) }
                .accessibilityValue(value)
            PrefChip { Text(value).frame(minWidth: 72) }
            PrefSymbolButton(id: "pref.\(field).next", symbol: "chevron.right",
                             label: "\(name)，下一個") { step(1) }
                .accessibilityValue(value)
        }
        .fixedSize()
    }
}

/// `−  值  ＋`。
struct PrefNudge<Value: View>: View {
    let field: String
    /// 可及性標籤裡要講得出是哪一項。
    let name: String
    /// 現值的字，給可及性用。
    let current: String
    let canDecrease: Bool
    let canIncrease: Bool
    let decrease: () -> Void
    let increase: () -> Void
    @ViewBuilder var value: Value

    var body: some View {
        HStack(spacing: 6) {
            PrefSymbolButton(id: "pref.\(field).minus", symbol: "minus", label: "\(name)，調低",
                             enabled: canDecrease, act: decrease)
                .accessibilityValue(current)
            PrefChip { value.monospacedDigit() }
            PrefSymbolButton(id: "pref.\(field).plus", symbol: "plus", label: "\(name)，調高",
                             enabled: canIncrease, act: increase)
                .accessibilityValue(current)
        }
        .fixedSize()
    }
}

/// 開關。自己畫：系統的 `Toggle` 同樣是 AppKit 包的控制項。
struct PrefSwitch: View {
    let id: String
    let label: String
    let isOn: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            Capsule()
                .fill(isOn ? SettingsTheme.accent : Color.primary.opacity(0.16))
                .frame(width: 32, height: 18)
                .overlay(alignment: isOn ? .trailing : .leading) {
                    Circle().fill(.white).frame(width: 14, height: 14).padding(2)
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "開" : "關")
        .accessibilityIdentifier(id)
    }
}

struct PanelStyleControl: View {
    let store: DataStore

    var body: some View {
        PrefCycle(field: "panelStyle", name: "版面", value: store.panelStyle.label) {
            store.cyclePanelStyle($0)
        }
    }
}

/// 循環鍵 + 試聽。
///
/// ⚠️ **試聽不是裝飾，是這一格唯一的回饋。** `AlertSound.play()` 回的 Bool
/// 兩個呼叫點都丟掉，所以名字找不到時是**完全靜默且沒有錯誤** ——
/// 使用者只能靠耳朵確認他選的那個真的存在。
struct SoundControl: View {
    let store: DataStore
    let sounds: [String]
    /// 測試換掉它，才不會真的出聲。
    let play: @MainActor () -> Void

    static let playSound: @MainActor () -> Void = { _ = AlertSound.play() }

    private var label: String {
        switch store.alertSoundChoice {
        case .silent:       return "不出聲"
        case .named(let n): return n == AlertSound.defaultName ? "\(n)（預設）" : n
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            PrefCycle(field: "alertSound", name: "音效", value: label) { step in
                // 掃不到任何音效時不動它。
                guard !sounds.isEmpty else { return }
                store.cycleAlertSound(step, among: sounds)
                // ⚠️ 要在寫完偏好**之後**才播 —— 它才剛把 `AlertSound.choice` 換掉。
                play()
            }
            PrefSymbolButton(id: "sound.replay", symbol: "speaker.wave.2",
                             label: "音效，再聽一次") { play() }
                .help("再聽一次現在選的這個")
        }
    }
}

/// 電腦勾選清單：`MachineBoard` 的 `choices` 與 `missing` 一台一行。
///
/// `detailed` ＝ 設定頁（每台寫出狀態與連不了的原因）；小視窗只留勾選框、名字與標記。
struct MachineChecklist: View {
    let store: DataStore
    var detailed = true

    var body: some View {
        let board = store.machineBoard
        VStack(alignment: .leading, spacing: detailed ? 7 : 4) {
            ForEach(board.choices + board.missing) { row($0) }
        }
    }

    /// 連不了的原因。nil ＝ 連得了。
    private func refusal(_ choice: MachineChoice) -> String? {
        if case .unsupported(let reason) = choice.state { return reason }
        return nil
    }

    private func status(_ choice: MachineChoice) -> String {
        switch choice.state {
        case .local:                   return choice.isShown ? "本機，讀檔案" : "沒勾，不列也不通知"
        case .off:                     return "沒勾，不連"
        case .unsupported(let reason): return reason
        case .loading:                 return "讀取中"
        case .notListed:               return "清單裡沒有"
        case .noList(let why):         return why
        case .ok, .unreachable, .neverRead:
            return choice.source == .herdr ? "經 herdr 連線" : "經 Rex 連線"
        }
    }

    private func warning(_ choice: MachineChoice) -> String? {
        switch choice.state {
        case .unreachable, .neverRead: return "連不上"
        case .notListed, .noList:      return "看不到"
        // 小視窗沒有原因那一欄，灰掉的勾選框要有一個字說為什麼。
        case .unsupported:             return detailed ? nil : "不支援"
        default:                       return nil
        }
    }

    private func row(_ choice: MachineChoice) -> some View {
        let refused = refusal(choice) != nil
        // 只有「沒勾而且連不了」才停用：勾著的一定要取消得掉。
        let locked = refused && !choice.isShown
        let name = choice.isThisMac ? "這台 Mac" : choice.name ?? choice.id
        return HStack(spacing: 8) {
            Button { store.setMachine(choice, shown: !choice.isShown) } label: {
                Image(systemName: choice.isShown ? "checkmark.square" : "square")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(locked ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.primary))
            }
            .buttonStyle(.plain)
            .disabled(locked)
            .accessibilityLabel(name)
            .accessibilityValue(choice.isShown ? "勾" : "沒勾")
            .accessibilityIdentifier("pref.shownMachines.\(choice.id)")
            Text(name)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(refused ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
                .lineLimit(1).truncationMode(.middle)
                .frame(width: detailed ? 180 : 210, alignment: .leading)
            if detailed {
                Text(status(choice))
                    .font(.system(size: 10.5)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if let warning = warning(choice) {
                Text(warning).font(.system(size: detailed ? 10.5 : 9.5))
                    .foregroundStyle(refused ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.orange))
                    .fixedSize()
            }
        }
    }
}

/// 一格暱稱。⚠️ 打字中的字串留在自己手上：存進偏好的那一份會去頭尾空白，
/// 直接綁上去的話「工作 帳號」中間那個空格打不出來。
struct NicknameField: View {
    let placeholder: String
    let label: String
    let commit: (String) -> Void
    @State private var draft: String

    init(initial: String, placeholder: String, label: String,
         commit: @escaping (String) -> Void) {
        self.placeholder = placeholder
        self.label = label
        self.commit = commit
        _draft = State(initialValue: initial)
    }

    var body: some View {
        TextField(placeholder, text: $draft)
            .textFieldStyle(.roundedBorder)
            .font(.system(size: 11.5))
            .accessibilityLabel(label)
            // 邊打邊存：直接關掉視窗也不會掉字。
            .onChange(of: draft) { _, text in
                if text.count > AccountUsageName.nicknameLimit {
                    draft = String(text.prefix(AccountUsageName.nicknameLimit))
                } else {
                    commit(text)
                }
            }
    }
}
