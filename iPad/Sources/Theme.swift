import Foundation

enum ReaderTheme: String, CaseIterable {
    case system = "System", paper = "Paper", midnight = "Midnight", woodland = "Woodland", plum = "Plum"
    static var selected: ReaderTheme {
        get { ReaderTheme(rawValue: UserDefaults.standard.string(forKey: "readerTheme") ?? "") ?? .system }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "readerTheme") }
    }
    var isDark: Bool { self == .midnight || self == .plum }
}
