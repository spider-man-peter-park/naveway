import AppKit
import Carbon
import Security

@MainActor
final class ExistingNavewayLaunch: NSObject, NSApplicationDelegate {
    private let destination: URL
    private let activatesDestination: Bool
    private var pendingURLs: [URL] = []

    private init(destination: URL, activatesDestination: Bool) {
        self.destination = destination
        self.activatesDestination = activatesDestination
    }

    static func redirectIfNeeded() -> Bool {
        guard let peer = existingApplication(), let destination = peer.bundleURL else { return false }
        let application = NSApplication.shared
        let redirect = Self(destination: destination, activatesDestination: peer.activationPolicy == .regular)
        _ = application.setActivationPolicy(.prohibited)
        application.delegate = redirect
        withExtendedLifetime(redirect) { application.run() }
        return true
    }

    private static func existingApplication() -> NSRunningApplication? {
        var runningCode: SecCode?
        var staticCode: SecStaticCode?
        var requirement: SecRequirement?
        guard let identifier = Bundle.main.bundleIdentifier,
              SecCodeCopySelf([], &runningCode) == errSecSuccess, let runningCode,
              SecCodeCopyStaticCode(runningCode, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopyDesignatedRequirement(staticCode, [], &requirement) == errSecSuccess, let requirement
        else { return nil }

        let current = NSRunningApplication.current
        let currentOrder = (current.launchDate ?? Date(), current.processIdentifier)
        let candidates = NSRunningApplication.runningApplications(withBundleIdentifier: identifier).filter { candidate in
            guard !candidate.isTerminated, candidate.processIdentifier != current.processIdentifier,
                  candidate.activationPolicy != .prohibited else { return false }
            let started = candidate.launchDate ?? (candidate.isFinishedLaunching ? .distantPast : .distantFuture)
            return (started, candidate.processIdentifier) < currentOrder
        }.sorted {
            ($0.launchDate ?? .distantPast, $0.processIdentifier) < ($1.launchDate ?? .distantPast, $1.processIdentifier)
        }
        for candidate in candidates {
            guard let url = candidate.bundleURL else { continue }
            let attributes = [kSecGuestAttributePid as String: candidate.processIdentifier] as CFDictionary
            var peer: SecCode?
            var bundle: SecStaticCode?
            if SecCodeCopyGuestWithAttributes(nil, attributes, [], &peer) == errSecSuccess, let peer,
               SecCodeCheckValidity(peer, [], requirement) == errSecSuccess,
               SecStaticCodeCreateWithPath(url as CFURL, [], &bundle) == errSecSuccess, let bundle,
               SecStaticCodeCheckValidity(bundle, [], requirement) == errSecSuccess {
                return candidate
            }
        }
        return nil
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(openURL(_:reply:)),
            forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { await forwardLaunch() }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        pendingURLs.append(contentsOf: urls)
    }

    @objc private func openURL(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        if let rawURL = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
           let url = URL(string: rawURL) {
            pendingURLs.append(url)
        }
    }

    private func forwardLaunch() async {
        let workspace = NSWorkspace.shared
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = activatesDestination
        configuration.allowsRunningApplicationSubstitution = false
        configuration.promptsUserIfNeeded = false
        configuration.addsToRecentItems = false
        do {
            if pendingURLs.isEmpty {
                _ = try await workspace.openApplication(at: destination, configuration: configuration)
            }
            while !pendingURLs.isEmpty {
                let urls = pendingURLs
                pendingURLs.removeAll()
                _ = try await workspace.open(urls, withApplicationAt: destination, configuration: configuration)
            }
        } catch {
            FileHandle.standardError.write(Data("Naveway could not forward the launch to its running instance.\n".utf8))
        }
        NSApp.terminate(nil)
    }
}
