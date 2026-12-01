import AppKit
import Photos
import QuickLook
import SwiftUI

struct PhotoLibraryWorkspace: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @ViewState private var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @ViewState private var scan: PhotoLibraryScan?
    @ViewState private var running: UUID?
    @ViewState private var progress = LibraryScanProgress()
    @ViewState private var groups: [LibraryMatchGroup] = []
    @ViewState private var hasNext = false
    @ViewState private var reviewing: LibraryMatchGroup?
    @ViewState private var cursors: [Int64] = [0]
    @ViewState private var note: String?
    @ViewState private var busyAuthorizing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Photos Library").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if status == .authorized || status == .limited {
                if status == .limited { Text("Access is limited to the photos you shared with Naveway.").foregroundStyle(.secondary) }
                HStack {
                    if running != nil {
                        ProgressView(value: Double(progress.examined), total: Double(max(1, progress.total))).frame(maxWidth: 180)
                        Button("Cancel Scan") { running = nil; scan = nil; groups = []; note = "Scan cancelled." }
                    } else {
                        Button(scan == nil ? "Find Similar Photos" : "Scan Again", systemImage: "photo.stack") { begin() }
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
                                Button("Review…") { reviewing = group }
                            }
                        }
                        .sheet(item: $reviewing) { group in
                            PhotoGroupReview(group: group, scan: scan) {
                                reviewing = nil
                                begin()
                            }
                        }
                    }
                    HStack {
                        Button("Previous") { cursors.removeLast() }.disabled(cursors.count == 1)
                        Text("Page \(cursors.count)").monospacedDigit()
                        Button("Next") { if let last = groups.last { cursors.append(last.id) } }.disabled(!hasNext)
                    }
                }
            } else {
                Text("Naveway needs access to your Photos library to compare the images you choose to share.")
                if status == .notDetermined {
                    Button("Allow Photos Access…") {
                        busyAuthorizing = true
                        Task {
                            status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
                            busyAuthorizing = false
                        }
                    }.disabled(busyAuthorizing)
                } else if status == .restricted { Text("Photos access is restricted on this Mac.").foregroundStyle(.secondary) }
                else {
                    Button("Open Photos Privacy Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
            if let note { Text(note).foregroundStyle(.secondary).textSelection(.enabled) }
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
        .task(id: cursors.last) {
            guard let scan, running == nil, let cursor = cursors.last else { return }
            do {
                let page = try await scan.groups(after: cursor)
                if !Task.isCancelled { groups = page.items; hasNext = page.hasNext }
            } catch { if !Task.isCancelled { note = error.localizedDescription } }
        }
        .onChange(of: phase) {
            guard phase == .active else { return }
            let updated = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            if updated != status || updated == .limited {
                running = nil; scan = nil; groups = []; reviewing = nil; progress = .init()
            }
            status = updated
        }
    }

    private func begin() {
        scan = nil; progress = .init(); cursors = [0]; groups = []; note = nil; running = UUID()
    }
}

private func photoLabel(_ photo: LibraryPhoto) -> String {
    let date = photo.created?.formatted(date: .abbreviated, time: .shortened) ?? "Undated"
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
        .task(id: photo.id) {
            let id = photo.id
            let next = await Task.detached(priority: .utility) { PhotoLibraryScan.thumbnail(id: id) }.value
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
    @ViewState private var cursors = [""]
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
            if let note { Text(note).foregroundStyle(.secondary).textSelection(.enabled) }
            HStack {
                Button("Previous") { cursors.removeLast() }.disabled(cursors.count == 1)
                Text("Page \(cursors.count)").monospacedDigit()
                Button("Next") { if let last = photos.last { cursors.append(last.id) } }.disabled(photos.isEmpty || cursors.count * 30 >= group.count - 1)
                Spacer()
                Button("Move \(selected.count) to Recently Deleted…", role: .destructive) {
                    do { pending = try PhotoDeletionPlan(keeper: group.keeper, members: photos, selectedIDs: selected) }
                    catch { note = error.localizedDescription }
                }.disabled(selected.isEmpty)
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
        .task(id: cursors.last) {
            selected = []
            photos = []
            do {
                let result = try await scan.members(group, after: cursors.last ?? "")
                if !Task.isCancelled { photos = result }
            } catch { if !Task.isCancelled { note = error.localizedDescription } }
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
                previewTask?.cancel()
                previewTask = Task {
                    do {
                        let input = try await PhotoLibraryScan.original(photo)
                        guard !Task.isCancelled else { return }
                        preview = input; previewURL = input.fullSizeImageURL
                    } catch { if !Task.isCancelled { note = error.localizedDescription } }
                }
            }
        }
    }
}
