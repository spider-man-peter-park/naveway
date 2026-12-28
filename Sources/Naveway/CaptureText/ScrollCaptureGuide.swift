import SwiftUI

// Crop a local sample page into three overlapping views. The live capture stitcher
// handles the sample too, including a return to an already visited view.
@MainActor
struct ScrollGuideSample {
    private let source: CGImage
    private(set) var current: CGImage
    private(set) var result: ScrollComposite
    private(set) var position = 0
    private var rowHeight: Int { source.height / 5 }
    var rows: Int { result.image.height / rowHeight }

    init() throws {
        let colors: [Color] = [.teal, .indigo, .orange, .blue, .pink]
        let page = VStack(spacing: 0) {
            ForEach(colors.indices, id: \.self) { index in
                HStack(spacing: 8) {
                    Text(verbatim: String(index + 1))
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                        .frame(width: 17, height: 17)
                        .background(colors[index].gradient, in: Circle())
                    VStack(alignment: .leading, spacing: 4) {
                        Capsule().fill(colors[index].opacity(0.7)).frame(width: CGFloat(40 + index * 5), height: 4)
                        Capsule().fill(.gray.opacity(0.3)).frame(width: CGFloat(64 - index * 6), height: 3)
                    }
                }
                .padding(.horizontal, 9)
                .frame(width: 112, height: 26, alignment: .leading)
                .background(colors[index].opacity(0.08))
            }
        }
        .background(Color.white)
        .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: page)
        renderer.scale = 2
        guard let image = renderer.cgImage,
              let first = image.cropping(to: CGRect(x: 0, y: 0, width: image.width, height: 3 * image.height / 5))
        else { throw ScrollStitch.StitchError.render }
        source = image
        current = first
        result = try ScrollComposite(first, direction: .down)
    }

    mutating func step(_ delta: Int) throws {
        guard delta == 1 || delta == -1, (0...2).contains(position + delta) else { return }
        let next = position + delta
        let rect = CGRect(x: 0, y: next * rowHeight, width: source.width, height: current.height)
        guard let cropped = source.cropping(to: rect) else { throw ScrollStitch.StitchError.render }
        _ = try result.append(cropped)
        current = cropped
        position = next
    }
}

struct ScrollCaptureGuide: View {
    private enum Topic: String, CaseIterable {
        case region = "Region", window = "Window", panorama = "Panorama"

        var instruction: LocalizedStringKey {
            switch self {
            case .region: "Choose Scroll a Region… and drag around the moving content. Leave fixed headers and sidebars outside."
            case .window: "Choose Scroll a Window… and select a window. Mark the part that scrolls. Naveway keeps the surrounding frame once."
            case .panorama: "Choose Scroll a Region… and set Scroll to Panorama. Move in small steps along either axis. Automatic scrolling is unavailable in this mode."
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    @ViewState private var topic = Topic.region
    @ViewState private var sample = try? ScrollGuideSample()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Scrolling Screenshot Guide").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    Picker("Choose what to capture", selection: $topic) {
                        ForEach(Topic.allCases, id: \.self) { topic in
                            Text(LocalizedStringKey(topic.rawValue)).tag(topic)
                        }
                    }
                    .pickerStyle(.segmented).labelsHidden().accessibilityLabel("Choose what to capture")
                    Text(topic.instruction)
                    if let sample { practice(sample) }
                    Label("After a region or single-window screenshot, choose Scroll This Selection in the screenshot toolbar.",
                          systemImage: "rectangle.stack")
                    Label("Keep part of the last view visible. If stitching stalls, scroll back to the last match and try a smaller step.",
                          systemImage: "rectangle.on.rectangle")
                    if topic == .region {
                        Label("Keep the source window in front for arrow keys or automatic scrolling. Automatic scrolling needs Accessibility. You can always switch to manual scrolling.",
                              systemImage: "keyboard")
                    }
                    Label("Finish runs your After Capture actions. Copy PNG and Save PNG… finish directly and skip those actions.",
                          systemImage: "checkmark.circle")
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(20)
            }
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(14)
        }
        .frame(width: 574, height: 520)
    }

    private func practice(_ sample: ScrollGuideSample) -> some View {
        GroupBox {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Try stitching without screen access").font(.headline)
                    Text("Scroll the sample one row at a time. Overlapping rows stay in the result only once.")
                        .font(.callout).foregroundStyle(.secondary)
                    HStack {
                        Button("Scroll up one row", systemImage: "arrow.up") { step(-1) }
                            .disabled(sample.position == 0).help("Scroll up one row")
                        Button("Scroll down one row", systemImage: "arrow.down") { step(1) }
                            .disabled(sample.position == 2).help("Scroll down one row")
                        Button("Restart example", systemImage: "arrow.counterclockwise") { self.sample = try? ScrollGuideSample() }
                            .disabled(sample.rows == 3).help("Restart example")
                    }
                    .labelStyle(.iconOnly)
                }
                Spacer(minLength: 0)
                preview("Current view", image: sample.current, first: sample.position + 1, last: sample.position + 3)
                Image(systemName: "arrow.right").foregroundStyle(.secondary).accessibilityHidden(true)
                preview("Stitched result", image: sample.result.image, first: 1, last: sample.rows)
            }.padding(8)
        }
    }

    private func preview(_ title: LocalizedStringKey, image: CGImage, first: Int, last: Int) -> some View {
        VStack(spacing: 5) {
            Text(title).font(.caption.weight(.medium))
            Image(decorative: image, scale: 2).clipShape(RoundedRectangle(cornerRadius: 6))
                .frame(height: 130)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text("Rows \(first) to \(last)"))
    }

    private func step(_ delta: Int) {
        do { try sample?.step(delta) }
        catch { sample = nil }
    }
}
