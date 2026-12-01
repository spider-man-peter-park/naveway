import Foundation

public enum BobBuiltinResources {
    public static let crypto: String? = {
        let name = "Naveway_BobPluginBuiltins"
        let bundle = Bundle.main.url(forResource: name, withExtension: "bundle").flatMap(Bundle.init(url:)) ?? Bundle.module
        guard let url = bundle.url(forResource: "crypto-js", withExtension: "js") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }()
}
