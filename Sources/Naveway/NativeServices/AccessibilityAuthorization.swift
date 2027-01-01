import AppKit
import ApplicationServices

/// Permission to read one editor does not imply permission to control a different app.
/// Re-evaluate the relevant grant before each operation. These queries never prompt.
struct AccessibilityAuthorization {
    let trusted: () -> Bool
    let permitsTarget: (_ bundleID: String?) -> Bool

    var scope: NavewayPermission.Access {
        guard trusted() else { return .requestable }
        return permitsTarget(nil) ? .granted : .limited
    }

    func permits(bundleID: String?) -> Bool {
        guard trusted() else { return false }
        // Only the all-apps grant can cover a process with no bundle identifier.
        return permitsTarget(bundleID?.isEmpty == false ? bundleID : nil)
    }

    func permits(process: pid_t) -> Bool {
        guard process > 0, let application = NSRunningApplication(processIdentifier: process),
              !application.isTerminated else { return false }
        return permits(bundleID: application.bundleIdentifier)
    }

    static var system: Self {
        Self(trusted: AXIsProcessTrusted, permitsTarget: { bundleID in
            // The project's older macOS build toolchain has only the global query.
            #if compiler(>=6.4.4)
            if #available(macOS 27.3, *) {
                let key = kAXTrustedCheckOptionTargetBundleIdentifier as String
                let target = bundleID ?? (kAXTrustedCheckTargetAllApplications as String)
                return AXIsProcessTrustedWithOptions([key: target] as CFDictionary)
            }
            #endif
            return true
        })
    }
}
