import Foundation
import ServiceManagement

@MainActor
struct NavewayLoginItem {
    enum Status: String {
        case notRegistered, enabled, requiresApproval, notFound, unknown

        var requested: Bool { self == .enabled || self == .requiresApproval }

        var label: String {
            switch self {
            case .notRegistered: "Not registered"
            case .enabled: "Enabled"
            case .requiresApproval: "Approval required in System Settings"
            case .notFound: "Application unavailable to Login Items"
            case .unknown: "Unknown"
            }
        }
    }

    enum Failure: Error { case unavailable, mismatch }

    var status: @MainActor () -> Status
    var register: @MainActor () throws -> Void
    var unregister: @MainActor () async throws -> Void

    static let system = Self(status: {
        switch SMAppService.mainApp.status {
        case .notRegistered: .notRegistered
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notFound: .notFound
        @unknown default: .unknown
        }
    }, register: { try SMAppService.mainApp.register() },
       unregister: { try await SMAppService.mainApp.unregister() })

    func change(to enabled: Bool) async throws -> Status {
        let current = status()
        guard current != .unknown && current != .notFound else { throw Failure.unavailable }
        if current.requested == enabled { return current }
        if enabled { try register() }
        else { try await unregister() }
        let result = status()
        guard enabled ? result.requested : result == .notRegistered else { throw Failure.mismatch }
        return result
    }
}

enum LoginItemCommand: String {
    case status = "--login-item-status"
    case unregister = "--unregister-login-item"
    case invalid = ""

    static func parse(_ arguments: [String]) -> Self? {
        guard arguments.contains(status.rawValue) || arguments.contains(unregister.rawValue) else { return nil }
        guard arguments.count == 1 else { return .invalid }
        return Self(rawValue: arguments[0])
    }

    @MainActor
    func run(using service: NavewayLoginItem) async throws -> String {
        let state: NavewayLoginItem.Status
        switch self {
        case .status: state = service.status()
        case .unregister: state = try await service.change(to: false)
        case .invalid: throw CocoaError(.executableLoad)
        }
        return try DiagnosticJSON.text(["loginItem": state.rawValue, "launchAtLogin": state == .enabled])
    }
}
