import AppKit
import Photos
import QuickLook
import SwiftUI

// Keep showing the current page until the requested rows have actually arrived.
// SwiftUI may dispatch a second button action before it starts the first task.
struct PhotoPageCursor<ID: Hashable> {
    struct Request: Equatable {
        let after: ID
        private let token = UUID()
        init(after: ID) { self.after = after }
    }

    private var starts: [ID]
    private(set) var request: Request?
    var number: Int { starts.count }
    var loading: Bool { request != nil }
    var canGoBack: Bool { !loading && number > 1 }

    init(first: ID, loadFirst: Bool = false) {
        starts = [first]
        if loadFirst { request = Request(after: first) }
    }

    mutating func next(after last: ID?) {
        guard !loading, let last, last != starts.last else { return }
        request = Request(after: last)
    }

    mutating func previous() {
        guard canGoBack else { return }
        request = Request(after: starts[number - 2])
    }

    mutating func finish(_ load: Request, success: Bool) -> Bool {
        guard request == load else { return false }
        request = nil
        if success, load.after != starts.last {
            if number > 1, starts[number - 2] == load.after { starts.removeLast() }
            else { starts.append(load.after) }
        }
        return true
    }
}

struct PhotoLibraryWorkspace: View {
    @Environment(\.dismiss) private var dismiss
    private let permission: NavewayPermissionState
    @ViewState private var scan: PhotoLibraryScan?
    @ViewState private var running: UUID?
    @ViewState private var progress = LibraryScanProgress()
    @ViewState private var groups: [LibraryMatchGroup] = []
    @ViewState private var hasNext = false
    @ViewState private var reviewing: LibraryMatchGroup?
    @ViewState private var pages = PhotoPageCursor(first: Int64(0))
    @ViewState private var note: String?

    init(permission: NavewayPermissionState? = nil) {
        self.permission = permission ?? NavewayPermission.photos.state
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Photos Library").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            NavewayPermissionNotice(state: permission)
            if permission.access == nil { ProgressView("Checking…").controlSize(.small) }
            if permission.access == .granted || permission.access == .limited {
                HStack {
                    if running != nil {
                        ProgressView(value: Double(progress.examined), total: Double(max(1, progress.total))).frame(maxWidth: 180)
                        Button("Cancel Scan") { running = nil; scan = nil; groups = []; note = "Scan cancelled." }
                    } else {
                        Button(LocalizedStringKey(scan == nil ? "Find Similar Photos" : "Scan Again"), systemImage: "photo.stack") { begin() }
                    }
                    if progress.total > 0 {
                        Text("\(progress.examined.formatted()) of \(progress.total.formatted()) · \(progress.indexed.formatted()) compared · \(progress.skipped.formatted()) skipped")
                            .font(.caption).monospacedDigit()
                    }
                }
                Text("Compares local still-image thumbnails. Missing thumbnails, bursts, animations and Live Photos are skipped.")
                    .font(.callout).foregroundStyle(.secondary)
                if let scan, running == nil {
                    if groups.isEmpty {
                        ContentUnavailableView("No similar photos on this page", systemImage: "photo.on.rectangle")
                    } else {
                        List(groups) { group in
                            HStack {
                                LibraryPhotoThumbnail(photo: group.keeper)
                                VStack(alignment: .leading) {
                                    Text("\(group.count.formatted()) similar photos")
                                    Text(photoLabel(group.keeper)).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Review…") { reviewing = group }.disabled(pages.loading)
                            }
                        }
                        .navewaySheet(item: $reviewing) { group in
                            PhotoGroupReview(group: group, scan: scan) {
                                reviewing = nil
                                begin()
                            }
                        }
                    }
                    HStack {
                        Button("Previous") { pages.previous() }.disabled(!pages.canGoBack)
                        Text("Page \(pages.number)").monospacedDigit()
                        Button("Next") { pages.next(after: groups.last?.id) }.disabled(!hasNext || pages.loading)
                    }
                }
            }
            if let note { Text(LocalizedStringKey(note)).foregroundStyle(.secondary).textSelection(.enabled) }
            Spacer(minLength: 0)
        }
        .padding(20)
        .frame(minWidth: 585, minHeight: 400)
        .task(id: running) {
            guard let token = running else { return }
            let session = PhotoLibraryScan()
            do {
                let result = try await session.run { current in
                    await MainActor.run { if running == token { progress = current } }
                }
                let first = try await session.groups(after: 0)
                guard !Task.isCancelled, running == token else { return }
                scan = session
                groups = first.items
                hasNext = first.hasNext
                progress = result
                running = nil
            } catch {
                if !Task.isCancelled, running == token { note = error.localizedDescription; running = nil }
            }
        }
        .task(id: pages.request) {
            guard let scan, running == nil, let load = pages.request else { return }
            do {
                let page = try await scan.groups(after: load.after)
                guard !Task.isCancelled, self.scan === scan, pages.finish(load, success: true) else { return }
                groups = page.items
                hasNext = page.hasNext
                note = nil
            } catch {
                if !Task.isCancelled, self.scan === scan, pages.finish(load, success: false) { note = error.localizedDescription }
            }
        }
        .onChange(of: permission.access) { _, _ in resetReview() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // The allowed selection can change without a change in authorization status.
            if permission.access == .limited { resetReview() }
        }
    }

    private func resetReview() {
        running = nil
        scan = nil
        groups = []
        reviewing = nil
        progress = .init()
        hasNext = false
        pages = PhotoPageCursor(first: 0)
        note = nil
    }

    private func begin() {
        resetReview()
        running = UUID()
    }
}

@MainActor private func photoLabel(_ photo: LibraryPhoto) -> String {
    let date = photo.created?.formatted(date: .abbreviated, time: .shortened) ?? NavewayPreferences.shared.text("Undated")
    return "\(date) · \(photo.width) × \(photo.height) px"
}

private struct LibraryPhotoThumbnail: View {
    let photo: LibraryPhoto
    @ViewState private var image: CGImage?
    var body: some View {
        Group {
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFit() }
            else { Image(systemName: "photo").foregroundStyle(.secondary) }
        }
        .frame(width: 54, height: 48)
        .task(id: photo) {
            image = nil
            let next = await PhotoLibraryScan.thumbnail(for: photo)
            if !Task.isCancelled { image = next }
        }
    }
}

private struct PhotoGroupReview: View {
    let group: LibraryMatchGroup
    let scan: PhotoLibraryScan
    let didChange: () -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var photos: [LibraryPhoto] = []
    @ViewState private var selected: Set<String> = []
    @ViewState private var pages = PhotoPageCursor(first: "", loadFirst: true)
    @ViewState private var pending: PhotoDeletionPlan?
    @ViewState private var applying = false
    @ViewState private var preview: PHContentEditingInput?
    @ViewState private var previewURL: URL?
    @ViewState private var previewTask: Task<Void,Never>?
    @ViewState private var note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Review Similar Photos").font(.title2.bold())
            Text("Keep this reference photo").font(.headline)
            photoRow(group.keeper)
            Text("Select individual photos after comparing their full-size previews.").foregroundStyle(.secondary)
            List(photos) { photo in
                HStack {
                    Toggle("Select photo", isOn: Binding(
                        get: { selected.contains(photo.id) }, set: { value in
                            if value { selected.insert(photo.id) } else { selected.remove(photo.id) }
                        }
                    )).toggleStyle(.checkbox).labelsHidden().disabled(photo.modified == nil || group.keeper.modified == nil)
                    photoRow(photo)
                }
            }
            .disabled(pages.loading)
            if let note { Text(LocalizedStringKey(note)).foregroundStyle(.secondary).textSelection(.enabled) }
            HStack {
                Button("Previous") { pages.previous() }.disabled(!pages.canGoBack)
                Text("Page \(pages.number)").monospacedDigit()
                Button("Next") { pages.next(after: photos.last?.id) }
                    .disabled(pages.loading || photos.isEmpty || pages.number * 30 >= group.count - 1)
                Spacer()
                Button("Move \(selected.count) to Recently Deleted…", role: .destructive) {
                    do { pending = try PhotoDeletionPlan(keeper: group.keeper, members: photos, selectedIDs: selected) }
                    catch { note = error.localizedDescription }
                }.disabled(selected.isEmpty || pages.loading)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(minWidth: 650, minHeight: 440)
        .disabled(applying)
        .interactiveDismissDisabled(applying)
        .quickLookPreview($previewURL)
        .onChange(of: previewURL) { if previewURL == nil { preview = nil } }
        .onDisappear { previewTask?.cancel() }
        .task(id: pages.request) {
            guard let load = pages.request else { return }
            previewTask?.cancel()
            previewURL = nil
            preview = nil
            pending = nil
            selected = []
            do {
                let result = try await scan.members(group, after: load.after)
                guard !Task.isCancelled, pages.finish(load, success: true) else { return }
                photos = result
                note = nil
            } catch {
                if !Task.isCancelled, pages.finish(load, success: false) { note = error.localizedDescription }
            }
        }
        .confirmationDialog("Move \(pending?.selected.count ?? 0) photos to Recently Deleted?",
                            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            presenting: pending) { plan in
            Button("Move \(plan.selected.count) Photos", role: .destructive) {
                applying = true
                Task {
                    do { try await PhotoLibraryScan.remove(plan); applying = false; didChange() }
                    catch { applying = false; note = error.localizedDescription }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Photos applies this to your library and syncs the change to other devices using iCloud Photos. Recover these items from Recently Deleted in Photos for up to 30 days.")
        }
    }

    private func photoRow(_ photo: LibraryPhoto) -> some View {
        HStack {
            LibraryPhotoThumbnail(photo: photo)
            Text(photoLabel(photo)).font(.callout)
            Spacer()
            Button("Preview Original") {
                guard !pages.loading else { return }
                previewTask?.cancel()
                previewTask = Task {
                    do {
                        let input = try await PhotoLibraryScan.original(photo)
                        guard !Task.isCancelled else { return }
                        preview = input; previewURL = input.fullSizeImageURL
                    } catch { if !Task.isCancelled { note = error.localizedDescription } }
                }
            }.disabled(pages.loading)
        }
    }
}
