import QuickLook
import SwiftUI

struct FileGroupingPicker: View {
    @Binding var grouping: LargeFileGrouping

    var body: some View {
        Picker("Group by", selection: $grouping) {
            ForEach(LargeFileGrouping.allCases) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
        }
        .pickerStyle(.segmented).fixedSize()
    }
}

struct FolderScanNotice: View {
    let exclusions: FolderScanExclusions

    var body: some View {
        Group {
            if exclusions.unfinished == 1 {
                Text("Skipped 1 file related to an unfinished download.")
            } else if exclusions.unfinished > 1 {
                Text("Skipped \(exclusions.unfinished) files related to unfinished downloads.")
            }
            if exclusions.cloud == 1 {
                Text("Skipped 1 cloud file with little or no local data.")
            } else if exclusions.cloud > 1 {
                Text("Skipped \(exclusions.cloud) cloud files with little or no local data.")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct StorageScanProgress: View {
    let progress: StorageReport.Progress?
    let largeFiles: Bool

    var body: some View {
        VStack(spacing: 8) {
            ProgressView("Scanning folder…")
            if let progress {
                if largeFiles {
                    Text("\(progress.files) files scanned · \(progress.matches) over 50 MB").monospacedDigit()
                }
                Text(verbatim: progress.folder.path)
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        }
    }
}

struct StorageFileResults: View {
    let report: StorageReport
    let filters: LargeFileFilters?
    let grouping: LargeFileGrouping
    let onChange: () -> Void
    @Environment(\.locale) private var locale
    @ViewState private var showingAccess = false
    @ViewState private var reportSelection = Set<InventoryItem.ID>()
    @ViewState private var fileReviewBatch: LargeFileCleanup?
    @ViewState private var rescanAfterReview = false
    @ViewState private var preview: URL?
    @ViewState private var previewFailure: String?
    private var largeFileMode: Bool { filters != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            results
        }
        .onChange(of: filters) { reportSelection.removeAll() }
        .quickLookPreview($preview)
        .alert("The location could not be opened.", isPresented: Binding(
            get: { previewFailure != nil }, set: { if !$0 { previewFailure = nil } }
        )) { Button("OK") { previewFailure = nil } } message: {
            if let previewFailure { Text(LocalizedStringKey(previewFailure)) }
        }
        .navewaySheet(item: $fileReviewBatch, onDismiss: {
            if rescanAfterReview {
                rescanAfterReview = false
                onChange()
            }
        }) { batch in
            LargeFileConfirmation(review: batch) { rescanAfterReview = true }
        }
    }

    @ViewBuilder private var results: some View {
        let visible = report.files(matching: filters)
        if largeFileMode {
            HStack {
                let size = sizeLabel(visible.reduce(0) { $0 + $1.bytes }, singleFile: visible.count == 1)
                let matches: LocalizedStringKey = visible.count == 1
                    ? "1 matching file · \(size)" : "\(visible.count) matching files · \(size)"
                Text(matches).font(.headline)
                Spacer()
                Text(totalLabel).font(.callout).foregroundStyle(.secondary)
            }
            Text("Hidden files and package contents are skipped.").font(.caption).foregroundStyle(.secondary)
        } else {
            Text("\(sizeLabel(report.bytes)) across \(report.count.formatted()) files").font(.headline)
            Text("Largest files by logical size · up to 100 results. Hidden items and package contents are skipped.")
                .font(.callout).foregroundStyle(.secondary)
        }
        FolderScanNotice(exclusions: report.exclusions)
        if report.unreadable > 0 {
            HStack {
                let skipped: LocalizedStringKey = report.unreadable == 1
                    ? "1 unreadable item skipped." : "\(report.unreadable) unreadable items skipped."
                Text(skipped)
                if let folder = report.firstDeniedPath {
                    Button("Check Folder Access…", systemImage: "lock") { showingAccess = true }
                        .navewayPopover(isPresented: $showingAccess) {
                            StorageAccessNotice(folder: folder, excluded: report.unreadable, showsPathCount: true)
                                .padding().frame(width: 380)
                        }
                }
            }.controlSize(.small)
        }
        if visible.isEmpty {
            if report.unreadable > 0 {
                Text("No matches in the files Naveway could read.").foregroundStyle(.secondary)
            } else {
                let empty: LocalizedStringKey = !largeFileMode ? "No visible files" :
                    (report.largest.isEmpty ? "No files larger than 50 MB found." : "No files match these filters.")
                Label(empty, systemImage: "doc.text.magnifyingglass").foregroundStyle(.secondary)
            }
        } else {
            reviewActions(visible)
            List(selection: $reportSelection) {
                if grouping == .none {
                    ForEach(visible) { fileRow($0) }
                } else {
                    ForEach(grouping.groups(visible, scannedAt: report.scannedAt)) { group in
                        Section {
                            ForEach(group.files) { fileRow($0) }
                        } header: {
                            HStack {
                                Text(LocalizedStringKey(group.title))
                                Spacer()
                                let size = sizeLabel(group.bytes, singleFile: group.files.count == 1)
                                let summary: LocalizedStringKey = group.files.count == 1
                                    ? "1 file · \(size)" : "\(group.files.count) files · \(size)"
                                Text(summary).monospacedDigit()
                            }
                        }
                    }
                }
            }
            .listStyle(.plain)
            // Rebuild the table when the section hierarchy changes, retaining selection by file URL.
            .id(grouping)
        }
    }

    private var totalLabel: LocalizedStringKey {
        let count = report.count.formatted(.number.locale(locale))
        if report.folders.items.count > 1 {
            return report.count == 1
                ? "Total · \(sizeLabel(report.bytes)) in 1 file"
                : "Total · \(sizeLabel(report.bytes)) across \(count) files"
        }
        return report.count == 1
            ? "Folder total · \(sizeLabel(report.bytes)) in 1 file"
            : "Folder total · \(sizeLabel(report.bytes)) across \(count) files"
    }

    private func fileRow(_ item: InventoryItem) -> some View {
        HStack {
            Toggle("Select \(item.url.lastPathComponent)", isOn: Binding(
                get: { reportSelection.contains(item.id) },
                set: { enabled in
                    if enabled { reportSelection.insert(item.id) }
                    else { reportSelection.remove(item.id) }
                }
            )).toggleStyle(.checkbox).labelsHidden()
            VStack(alignment: .leading) {
                Text(verbatim: item.url.lastPathComponent).lineLimit(1)
                if largeFileMode {
                    let date = Date(timeIntervalSince1970: item.lastAccessTime)
                    Text("Last accessed \(date.formatted(.dateTime.year().month().day().locale(locale)))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text(verbatim: item.url.deletingLastPathComponent().path)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Text(sizeLabel(item.bytes, singleFile: true)).monospacedDigit().fixedSize()
            Button("Preview", systemImage: "eye") {
                do {
                    try LargeFileCleanup.verify(item, in: report.folders)
                    preview = item.url
                } catch { previewFailure = error.localizedDescription }
            }
            .buttonStyle(.borderless).labelStyle(.iconOnly).help("Preview")
        }
        .tag(item.id)
        .help(item.url.path)
    }

    @ViewBuilder private func reviewActions(_ visible: [InventoryItem]) -> some View {
        let selected = visible.filter { reportSelection.contains($0.id) }
        HStack {
            Button("Select Visible Files") { reportSelection = Set(visible.map(\.id)) }
                .disabled(selected.count == visible.count)
            Button("Clear Selection") { reportSelection.removeAll() }.disabled(reportSelection.isEmpty)
            Spacer()
            if selected.count == 1, let item = selected.first, let folder = report.folders.containing(item) {
                ItemActions(item: item, root: folder.url, isApp: false, canTrash: false, showsMenu: false) {}
                    .id(item.id)
            }
            Button("Review Selected…") {
                fileReviewBatch = LargeFileCleanup(report: report, filters: filters,
                                                   selection: reportSelection, grouping: grouping)
            }
            .disabled(selected.isEmpty || selected.count != reportSelection.count || preview != nil)
        }
        if selected.isEmpty {
            Text("Select a file to review its actions.").foregroundStyle(.secondary)
        } else {
            let size = sizeLabel(selected.reduce(0) { $0 + $1.bytes }, exact: true)
            Text("\(selected.count) selected · \(size)").monospacedDigit()
        }
    }

    private func sizeLabel(_ bytes: Int64, exact: Bool = false, singleFile: Bool = false) -> String {
        if singleFile && !exact && (largeFileMode || grouping == .size) {
            return LargeFileBand.sizeLabel(bytes, locale: locale)
        }
        return bytes.formatted(ByteCountFormatStyle(style: .file, includesActualByteCount: exact && bytes >= 1_000, locale: locale))
    }
}
