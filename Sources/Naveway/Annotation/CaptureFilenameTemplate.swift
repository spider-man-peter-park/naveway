import Foundation

enum CaptureFilenameTemplate {
    static let key = "capture.export.filenameTemplate"

    static func filename(_ template: String, format: CaptureFormat, date: Date = .now,
                         identifier: UUID = UUID(), timeZone: TimeZone = .current) -> String? {
        var name = template.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name.utf8.count <= 200 else { return nil }

        if name.contains("{date}") || name.contains("{time}") {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = timeZone
            formatter.dateFormat = "yyyy-MM-dd"
            name = name.replacingOccurrences(of: "{date}", with: formatter.string(from: date))
            formatter.dateFormat = "HH-mm-ss"
            name = name.replacingOccurrences(of: "{time}", with: formatter.string(from: date))
        }
        name = name.replacingOccurrences(of: "{id}", with: identifier.uuidString)
        let disallowed = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:{}"))
        guard !name.hasPrefix("."), !name.hasSuffix("."), name.utf8.count <= 200,
              name.rangeOfCharacter(from: disallowed) == nil else { return nil }

        return "\(name).\(format.filenameExtension)"
    }
}
