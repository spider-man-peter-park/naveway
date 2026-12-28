import CoreGraphics
import Foundation

struct DesktopSession {
    let onConsole: Bool
    let screenLocked: Bool

    static var current: Self {
        Self(info: CGSessionCopyCurrentDictionary() as? [String: Any])
    }

    init(info: [String: Any]?) {
        onConsole = info?["kCGSSessionOnConsoleKey"] as? Bool == true
        screenLocked = info?["CGSSessionScreenIsLocked"] as? Bool == true
    }
}
