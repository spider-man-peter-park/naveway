import CoreGraphics
import Foundation
import ImageIO

enum ProofError: Error {
    case invalidImage(String)
}

func validateTemplate(_ file: URL, size: Int) throws {
    guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
          image.width == size, image.height == size else {
        throw ProofError.invalidImage(file.path)
    }
    // Check the alpha silhouette at the native scale, as macOS uses it for template images.
    var pixels = [UInt8](repeating: 0, count: size * size * 4)
    let drew = pixels.withUnsafeMutableBytes { bytes -> Bool in
        guard let context = CGContext(data: bytes.baseAddress, width: size, height: size,
                                      bitsPerComponent: 8, bytesPerRow: size * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
        return true
    }
    let alpha = stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] }
    guard drew, alpha[0] == 0, alpha[(size / 2) * size + size / 2] == 0 else {
        throw ProofError.invalidImage("Expected clear corner and hub in \(file.lastPathComponent)")
    }
    var ink = Set(alpha.indices.filter { alpha[$0] >= 128 })
    var componentSizes: [Int] = []
    while let seed = ink.popFirst() {
        var component = [seed]
        var index = 0
        while index < component.count {
            let point = component[index], x = point % size, y = point / size
            for (dx, dy) in [(-1, 0), (1, 0), (0, -1), (0, 1)] {
                let nx = x + dx, ny = y + dy
                if (0..<size).contains(nx), (0..<size).contains(ny), ink.remove(ny * size + nx) != nil {
                    component.append(ny * size + nx)
                }
            }
            index += 1
        }
        componentSizes.append(component.count)
    }
    guard componentSizes.count == 3 else {
        throw ProofError.invalidImage("Expected three visible facets, found \(componentSizes.count) at \(size) px")
    }
    print("\(file.lastPathComponent): \(size) × \(size), clear hub, three facets \(componentSizes.sorted())")
}

let exports = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try validateTemplate(exports.appendingPathComponent("MenuBarTemplate.png"), size: 18)
try validateTemplate(exports.appendingPathComponent("MenuBarTemplate@2x.png"), size: 36)
