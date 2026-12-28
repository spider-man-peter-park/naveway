import AppKit
import SwiftUI

@MainActor
struct DiskMapWorkspace: View {
    @Environment(\.locale) private var locale
    let scope: DiskMapScope
    private let alerts: TrashReminderControls
    @ViewState private var root: URL?
    @ViewState private var includeMounts = false
    @ViewState private var report: DiskMapReport?
    @ViewState private var current = 0
    @ViewState private var selected: Int?
    @ViewState private var rowLimit = 200
    @ViewState private var showingOtherItems = false
    @ViewState private var progress = DiskScanProgress()
    @ViewState private var status = ""
    @ViewState private var scanning = false
    @ViewState private var request: UUID?

    init(scope: DiskMapScope = .chosenFolder, alerts: TrashReminderControls? = nil) {
        self.scope = scope
        self.alerts = alerts ?? TrashReminderControls(reminders: .shared)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(scope == .chosenFolder ? "Disk Space Map" : "Trash on This Mac").font(.title2.bold())
                Spacer()
                if let trash = scope.trashFolder {
                    if root == nil {
                        Button("Scan Trash") { root = trash; start() }.buttonStyle(.borderedProminent)
                    }
                } else {
                    Button("Choose Folder or Volume…") { choose() }
                }
                if root != nil {
                    if scanning { Button("Cancel scan") { request = nil } }
                    else { Button("Rescan") { start() } }
                }
            }
            if scope.trashFolder != nil { alerts }
            if scope == .chosenFolder {
                Toggle("Include other mounted volumes below this folder", isOn: $includeMounts)
                    .onChange(of: includeMounts) { _, _ in if root != nil { start() } }
            } else if report != nil {
                Text("To restore items, use Put Back in Finder or Review Restore in Storage for moves recorded by Naveway.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let root { Text(root.path).font(.caption).textSelection(.enabled) }
            if scanning {
                HStack {
                    ProgressView().controlSize(.small)
                    if progress.files == 1 {
                        Text("1 file measured · \(size(progress.allocated)) allocated")
                    } else {
                        Text("\(progress.files) files measured · \(size(progress.allocated)) allocated")
                    }
                }
                Spacer()
            } else if let report {
                map(report)
            } else if scope != .chosenFolder {
                ContentUnavailableView("Review space used by Trash", systemImage: "trash",
                    description: Text("Scan files and folders in your home folder’s Trash, including hidden items. Other volumes are excluded. This view cannot move or delete files."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("Choose a folder or volume", systemImage: "internaldrive",
                    description: Text("Inspect directory sizes and open their locations in Finder."))
            }
            if !status.isEmpty { Text(LocalizedStringKey(status)).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
        }
        .padding(18)
        .frame(minWidth: 520, maxWidth: .infinity, minHeight: 400, maxHeight: .infinity, alignment: .topLeading)
        .task(id: request) {
            guard let id = request, let root else {
                if scanning { scanning = false; status = "Scan cancelled." }
                return
            }
            guard scanning else { return }
            let includeMounts = includeMounts, scope = scope
            let task = Task.detached(priority: .utility) {
                try scope.scan(root, includeMountedVolumes: includeMounts) { next in
                    Task { @MainActor in if request == id { progress = next } }
                }
            }
            do {
                let next = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
                guard !Task.isCancelled, request == id else { return }
                report = next
                current = 0; selected = nil; rowLimit = 200; showingOtherItems = false
                scanning = false; status = ""
            } catch {
                guard request == id else { return }
                scanning = false
                status = error is CancellationError ? "Scan cancelled." : error.localizedDescription
            }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = root
        panel.message = NavewayPreferences.shared.text("Choose a folder or mounted volume to measure.")
        guard panel.runModal() == .OK, let chosen = panel.url else { return }
        root = chosen; report = nil
        start()
    }

    private func start() {
        if scope != .chosenFolder { report = nil }
        progress = DiskScanProgress()
        status = ""
        scanning = true
        request = UUID()
    }

    private func open(_ node: DiskMapNode) {
        if node.kind == .folder {
            current = node.id; selected = nil; rowLimit = 200; showingOtherItems = false
        } else {
            selected = node.id
            showingOtherItems = false
        }
    }

    private func map(_ report: DiskMapReport) -> some View {
        let node = report.nodes[current]
        let children = node.children
        let listed = children.dropFirst(showingOtherItems ? DiskMapLayout.tileLimit - 1 : 0)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                if current == 0 && scope != .chosenFolder {
                    Label("View only", systemImage: "eye").foregroundStyle(.secondary)
                } else {
                    Button("Up", systemImage: "arrow.up") {
                        if let parent = node.parent { open(report.nodes[parent]) }
                    }.disabled(node.parent == nil)
                    Text(node.name).font(.headline).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Group {
                    if node.fileCount == 1 {
                        Text("\(size(node.allocated)) allocated · \(size(node.logical)) logical · 1 file")
                    } else {
                        Text("\(size(node.allocated)) allocated · \(size(node.logical)) logical · \(node.fileCount) files")
                    }
                }.font(.callout).monospacedDigit()
            }
            if node.parent != nil { Text(report.url(for: current).path).font(.caption).textSelection(.enabled) }
            if node.allocated > 0 {
                GeometryReader { geometry in
                    let tiles = DiskMapLayout.tiles(children: children.lazy.map { report.nodes[$0] },
                        totalBytes: node.allocated, in: CGRect(origin: .zero, size: geometry.size))
                    ZStack(alignment: .topLeading) {
                        ForEach(tiles) { tile in
                            tileView(tile, report: report)
                                .frame(width: max(0, tile.frame.width - 1), height: max(0, tile.frame.height - 1))
                                .clipped()
                                .position(x: tile.frame.midX, y: tile.frame.midY)
                        }
                    }.frame(width: geometry.size.width, height: geometry.size.height)
                }.frame(minHeight: 75, idealHeight: 135, maxHeight: 185)
            }
            if showingOtherItems {
                HStack { Text("Other items").font(.callout); Button("Show all items") { showingOtherItems = false; rowLimit = 200 } }
            }
            if children.isEmpty {
                if current == 0 && scope != .chosenFolder {
                    Text("No files or folders to display in Trash.").foregroundStyle(.secondary)
                } else {
                    Text("No accessible contents.").foregroundStyle(.secondary)
                }
            }
            else {
                List {
                    ForEach(listed.prefix(rowLimit), id: \.self) { index in
                        let child = report.nodes[index]
                        let reveal = {
                            do {
                                let url = try report.finderSelectionURL(for: index)
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            } catch { status = error.localizedDescription }
                        }
                        HStack {
                            Button { open(child) } label: {
                                Label(child.name, systemImage: icon(child)).lineLimit(1).truncationMode(.middle)
                            }.buttonStyle(.plain)
                            if child.kind == .package { Text("Package").font(.caption).foregroundStyle(.secondary) }
                            if child.kind == .otherHardLink { Text("Already counted").font(.caption).foregroundStyle(.secondary) }
                            Spacer()
                            Text(size(child.allocated)).monospacedDigit()
                            Button("Show in Finder", systemImage: "magnifyingglass", action: reveal)
                                .labelStyle(.iconOnly).buttonStyle(.borderless)
                                .accessibilityLabel(Text("Show \(child.name) in Finder"))
                        }
                        .accessibilityElement(children: .contain)
                        .contextMenu {
                            Button(NavewayPreferences.shared.text("Show in Finder"), action: reveal)
                        }
                        .listRowBackground(selected == index ? Color.accentColor.opacity(0.12) : Color.clear)
                    }
                    if rowLimit < listed.count {
                        Button("Show more (\(listed.count - rowLimit) remaining)") { rowLimit += 200 }
                    }
                }.frame(minHeight: 80)
            }
            DisclosureGroup("Scan details") {
                VStack(alignment: .leading, spacing: 5) {
                    let s = report.progress
                    Text("\(s.files) unique files · \(s.unreadable) unreadable · \(s.symlinks) symbolic links skipped · \(s.hardLinks) additional hard links · \(s.mountedFolders) mounted folders skipped · \(s.repeatedFolders) repeated folders · \(s.specialFiles) special entries")
                    Text("Areas show allocated file blocks. Packages include their contents. APFS clones can share physical blocks; filesystem metadata and snapshots are outside the file totals.")
                    if !report.readErrors.isEmpty { ScrollView { Text(report.readErrors.joined(separator: "\n")).textSelection(.enabled) }.frame(maxHeight: 65) }
                }.font(.caption).foregroundStyle(.secondary)
            }
            if report.progress.unreadable > 0 { Text("Partial scan · \(report.progress.unreadable) paths could not be read.").font(.caption) }
        }
    }

    private func tileView(_ tile: DiskMapTile, report: DiskMapReport) -> some View {
        let colors: [Color] = [.teal, .indigo, .blue, .purple, .brown, .cyan]
        let name = tile.node == nil ? NavewayPreferences.shared.text("Other items") : tile.name
        let label = "\(name), \(size(tile.bytes))"
        return Button {
            if let id = tile.node { open(report.nodes[id]) }
            else { showingOtherItems = true; selected = nil; rowLimit = 200 }
        } label: {
            ZStack(alignment: .topLeading) {
                Rectangle().fill(tile.node == nil ? Color.secondary.opacity(0.25) : colors[abs(tile.id) % colors.count].opacity(0.32))
                if tile.frame.width > 54, tile.frame.height > 24 {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: name).lineLimit(1).font(.caption.weight(.semibold))
                        if tile.frame.height > 41 { Text(size(tile.bytes)).font(.caption2).monospacedDigit() }
                    }.padding(5)
                }
            }
        }.buttonStyle(.plain).contentShape(Rectangle()).help(label).accessibilityLabel(label)
    }

    private func icon(_ node: DiskMapNode) -> String {
        switch node.kind {
        case .folder: "folder"
        case .package: "shippingbox"
        case .file: "doc"
        case .otherHardLink: "link"
        }
    }

    private func size(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file, spellsOutZero: false).locale(locale))
    }
}
