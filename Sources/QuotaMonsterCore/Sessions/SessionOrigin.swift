/// session 是從哪裡開的。這裡只有型別與短標；怎麼判定來源不在這個檔。
public enum SessionOrigin: Equatable, Sendable {
    case rex
    case herdr
    case desktopApp
    case terminal
    case unknown

    /// 列上要畫的短標。空字串 ＝ 不畫：一般終端機是預設情況，不知道就不標。
    public var shortLabel: String {
        switch self {
        case .rex:        return "Rex"
        case .herdr:      return "herdr"
        case .desktopApp: return "App"
        case .terminal, .unknown: return ""
        }
    }
}
