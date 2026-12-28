import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SettingsBackupControls: View {
    @ViewState private var operation: SettingsBackupSheet.Operation?
    @ViewState private var selectionError: LocalizedStringResource?

    var body: some View {
        Button("Export Settings…") { operation = .export }
        Button("Import Settings…") {
            do {
                if let selection = try SettingsBackupSheet.chooseBackup() { operation = .restore(selection) }
            } catch { selectionError = LocalizedStringResource(translationError: error) }
        }
        .alert("Open Settings Backup", isPresented: Binding(
            get: { selectionError != nil }, set: { if !$0 { selectionError = nil } }
        )) { Button("OK", role: .cancel) {} } message: {
            if let selectionError { Text(selectionError) }
        }
        .navewaySheet(item: $operation) { SettingsBackupSheet(operation: $0) }
    }
}

private struct SettingsBackupSheet: View {
    enum Operation: Identifiable {
        case export
        case restore(SettingsBackupFile.Selection)

        var id: String {
            switch self {
            case .export: "export"
            case .restore(let selection): selection.url.path
            }
        }
    }

    private struct Review {
        let backup: NavewaySettingsBackup
        let services: SettingsServiceRestoreReview
    }

    static let fileType = UTType(filenameExtension: SettingsBackupFile.fileExtension, conformingTo: .data) ?? .data

    static func chooseBackup() throws -> SettingsBackupFile.Selection? {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [fileType]
        guard picker.runModal() == .OK, let url = picker.url else { return nil }
        return try SettingsBackupFile.Selection(url)
    }

    @ViewState var operation: Operation
    @Environment(\.dismiss) private var dismiss
    @ViewState private var passphrase = ""
    @ViewState private var confirmation = ""
    @ViewState private var includesCredentials = false
    @ViewState private var review: Review?
    @ViewState private var work: Task<Void, Never>?
    private var working: Bool { work != nil }
    @ViewState private var error: LocalizedStringResource?
    @ViewState private var completed = false
    @ViewState private var keptCapacity = false
    @ViewState private var keyFailures = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.title2.bold())
            if case .restore(let selection) = operation, !completed {
                HStack {
                    Label {
                        Text(verbatim: selection.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    } icon: {
                        Image(systemName: "lock.doc")
                    }
                    .foregroundStyle(.secondary)
                    if review == nil {
                        Spacer()
                        Button("Choose Another Backup…", action: reselect).disabled(working)
                    }
                }
            }
            if completed {
                completion
            } else if let review {
                preview(review)
            } else {
                passwordForm
            }
            if let error {
                Text(error).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            HStack {
                if working { ProgressView().controlSize(.small) }
                Spacer()
                if completed {
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                } else {
                    if case .export = operation, let work {
                        Button("Cancel Save") { work.cancel() }.keyboardShortcut(.cancelAction)
                    } else {
                        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(working)
                    }
                    primaryAction.disabled(working).keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 490, alignment: .leading)
        .interactiveDismissDisabled(working)
    }

    private var title: LocalizedStringKey {
        switch operation {
        case .export: "Export Settings"
        case .restore: review == nil ? "Open Settings Backup" : "Review Settings Backup"
        }
    }

    private var passwordForm: some View {
        Form {
            SecureField("Backup Passphrase", text: $passphrase)
            if case .export = operation {
                SecureField("Confirm Passphrase", text: $confirmation)
                Text("Use a backup passphrase of at least 12 characters.").font(.callout).foregroundStyle(.secondary)
                Toggle("Include service credentials", isOn: $includesCredentials)
            }
        }
        .formStyle(.columns)
        .disabled(working)
    }

    private func preview(_ review: Review) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Preferences")
                Text(verbatim: String(review.backup.preferences.values.count)).foregroundStyle(.secondary)
                Spacer()
                Text("Service Plugins")
                Text(verbatim: String(review.services.rows.count)).foregroundStyle(.secondary)
            }
            .font(.callout.weight(.medium))
            if !review.services.rows.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(review.services.rows) { row in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(serviceName: row.name, pluginID: row.id).lineLimit(2)
                                    Text(verbatim: row.version).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(LocalizedStringKey(row.action.rawValue))
                                    .foregroundStyle(.secondary).fixedSize()
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .frame(height: min(190, 42 * CGFloat(review.services.rows.count) + 6))
                Text("New services start disabled. Review their network access in Service Plugins.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if !review.backup.deepLKeys.isEmpty || review.backup.services.contains(where: { !$0.credentials.isEmpty }) {
                Toggle("Restore service credentials", isOn: $includesCredentials).disabled(working)
                if includesCredentials {
                    Text("Services without credentials can use the keys in this backup.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private var primaryAction: some View {
        switch operation {
        case .export:
            Button("Save Backup…", action: export).disabled(passphrase.count < 12 || passphrase != confirmation)
        case .restore(let selection):
            if let review { Button("Restore Settings") { restore(review) } }
            else { Button("Open Backup") { open(selection) }.disabled(passphrase.isEmpty) }
        }
    }

    @ViewBuilder private var completion: some View {
        switch operation {
        case .export: Text("Encrypted settings backup saved.")
        case .restore: Text("Settings restored.")
        }
        if keptCapacity { Text("The current history capacity was kept to preserve saved translations.") }
        if keyFailures > 0 { Text("Some DeepL keys could not be saved to Keychain.") }
    }

    private func export() {
        let picker = NSSavePanel()
        picker.allowedContentTypes = [Self.fileType]
        picker.nameFieldStringValue = "Naveway Settings." + SettingsBackupFile.fileExtension
        guard picker.runModal() == .OK, let url = picker.url else { return }
        let destination: CaptureExport.Destination
        do { destination = try CaptureExport.Destination(url) }
        catch {
            self.error = LocalizedStringResource(translationError: error)
            return
        }
        let password = passphrase
        let includeKeys = includesCredentials
        let preferences = TranslationSettingsProfile.capture()
        begin {
            let services = try await BobPluginStore.shared.backupServices(includingCredentials: includeKeys)
            try Task.checkCancellation()
            let keys = try await Task.detached(priority: .userInitiated) {
                includeKeys ? try TranslationKeychain.backupKeys() : [:]
            }.value
            let backup = NavewaySettingsBackup(preferences: preferences, services: services, deepLKeys: keys)
            try await SettingsBackupFile.save(backup, passphrase: password, to: destination)
            passphrase = ""
            confirmation = ""
            completed = true
        }
    }

    private func reselect() {
        do {
            guard let selection = try Self.chooseBackup() else { return }
            operation = .restore(selection)
            passphrase = ""
            error = nil
        } catch { self.error = LocalizedStringResource(translationError: error) }
    }

    private func open(_ selection: SettingsBackupFile.Selection) {
        let password = passphrase
        begin {
            let backup = try await Task.detached(priority: .userInitiated) {
                try selection.read(passphrase: password)
            }.value
            let services = try await BobPluginStore.shared.reviewBackup(backup.services)
            review = Review(backup: backup, services: services)
            includesCredentials = false
            passphrase = ""
        }
    }

    private func restore(_ review: Review) {
        let includeKeys = includesCredentials
        begin {
            do {
                try await BobPluginStore.shared.restoreBackup(review.backup.services, reviewed: review.services,
                                                              includingCredentials: includeKeys)
            } catch SettingsBackupError.changed {
                let current = try await BobPluginStore.shared.reviewBackup(review.backup.services)
                includesCredentials = false
                self.review = Review(backup: review.backup, services: current)
                throw SettingsBackupError.changed
            }
            let keys = review.backup.deepLKeys
            if includeKeys, !keys.isEmpty {
                keyFailures = await Task.detached(priority: .userInitiated) { TranslationKeychain.restoreMissingKeys(keys) }.value
            }
            keptCapacity = try review.backup.preferences.apply()
            NavewayPreferences.shared.reloadInterface()
            self.review = nil
            completed = true
        }
    }

    private func begin(_ action: @escaping @MainActor () async throws -> Void) {
        guard !working else { return }
        error = nil
        work = Task {
            defer { work = nil }
            do {
                try Task.checkCancellation()
                try await action()
            } catch is CancellationError where Task.isCancelled {
                self.error = "Export cancelled."
            } catch { self.error = LocalizedStringResource(translationError: error) }
        }
    }
}
