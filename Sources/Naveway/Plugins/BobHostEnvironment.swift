import Darwin
import Foundation

enum BobHostEnvironment {
    static func json(bundle: Bundle = .main) -> String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        var values = ["macOSVersion":"macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"]
        if bundle.object(forInfoDictionaryKey:"CFBundleExecutable") as? String == "Naveway" {
            values["appVersion"] = bundle.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String
            values["appBuild"] = bundle.object(forInfoDictionaryKey:"CFBundleVersion") as? String
        }
        var length = 0
        if sysctlbyname("hw.model",nil,&length,nil,0) == 0, (1...255).contains(length) {
            var bytes = [CChar](repeating:0,count:length)
            if sysctlbyname("hw.model",&bytes,&length,nil,0) == 0 { values["macModel"] = String(cString:bytes) }
        }
        guard let data = try? JSONSerialization.data(withJSONObject:values) else { return "{}" }
        return String(decoding:data,as:UTF8.self)
    }
}
