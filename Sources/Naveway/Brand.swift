import AppKit
import SwiftUI

// Keep the SwiftUI property wrapper available on command-line toolchains as well as Xcode.
typealias ViewState<Value> = SwiftUI.State<Value>

enum Brand {
    static let name = "Naveway"
    static let philosophy = "Many capabilities. One harmonious whole."
    static let repository = URL(string: "https://github.com/spider-man-peter-park/naveway")!

    static let palette: [String: String] = {
        guard let path = Bundle.main.url(forResource: "palette", withExtension: "json"),
              let data = try? Data(contentsOf: path),
              let colors = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return colors
    }()

    static let accent: Color = {
        guard let hex = palette["celadon"], hex.count == 7,
              let value = UInt32(hex.dropFirst(), radix: 16) else { return .accentColor }
        return Color(.sRGB, red: Double(value >> 16) / 255,
                     green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
    }()

    static func template(_ name: String, points: CGFloat) -> NSImage {
        let image = Bundle.main.url(forResource: name, withExtension: "png")
            .flatMap { NSImage(contentsOf: $0) } ?? NSImage(systemSymbolName: "circle.hexagongrid", accessibilityDescription: nil)!
        if let retina = Bundle.main.url(forResource: name + "@2x", withExtension: "png"),
           let data = try? Data(contentsOf: retina),
           let representation = NSBitmapImageRep(data: data) {
            representation.size = NSSize(width: points, height: points)
            image.addRepresentation(representation)
        }
        image.size = NSSize(width: points, height: points)
        image.isTemplate = true
        return image
    }

    static func verifyResources() -> Bool {
        let resources = ["en.lproj/Localizable.strings", "zh-Hans.lproj/Localizable.strings", "en.lproj/InfoPlist.strings", "zh-Hans.lproj/InfoPlist.strings",
                         "en.lproj/ServicesMenu.strings", "zh-Hans.lproj/ServicesMenu.strings",
                         "RichMarkdown/index.html", "RichMarkdown/render.js", "RichMarkdown/mermaid.js",
                         "go-smc-LICENSE.txt", "Naveway.sdef", "AppIcon.icns", "Mark.png", "MenuBarTemplate.png", "MenuBarTemplate@2x.png",
                         "palette.json", "CodexMeter-LICENSE.txt", "LICENSE", "CodexMeter_CodexMeterCore.bundle"]
        guard let directory = Bundle.main.resourceURL,
              resources.allSatisfy({ FileManager.default.fileExists(atPath: directory.appendingPathComponent($0).path) }),
              NSImage(contentsOf: directory.appendingPathComponent("AppIcon.icns")) != nil,
              palette.count == 4, FloatingHUDProjectionProfile.loadBundled() != nil,
              let data = try? Data(contentsOf: directory.appendingPathComponent("MenuBarTemplate.png")),
              let menu = NSBitmapImageRep(data: data)
        else { return false }
        return BundledServices.all.allSatisfy { $0.url != nil } && menu.pixelsWide == 18 && menu.pixelsHigh == 18 && template("MenuBarTemplate", points: 18).isTemplate
    }
}
