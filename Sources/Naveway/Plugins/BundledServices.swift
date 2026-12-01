import Foundation

struct BundledService: Identifiable {
    let title: String
    let suffix: String
    let host: String
    var id: String { "io.github.naveway." + suffix }
    var url: URL? { Bundle.main.url(forResource: id, withExtension: "bobplugin", subdirectory: "ServicePlugins") }
}

enum BundledServices {
    static let all = [
        BundledService(title: "Google Cloud Translation", suffix: "google.translation", host: "translation.googleapis.com"),
        BundledService(title: "Microsoft Translator", suffix: "microsoft.translation", host: "api.cognitive.microsofttranslator.com"),
        BundledService(title: "Baidu Translate", suffix: "baidu.translation", host: "fanyi-api.baidu.com"),
        BundledService(title: "Youdao Translate", suffix: "youdao.translation", host: "openapi.youdao.com"),
        BundledService(title: "OpenAI", suffix: "openai.translation", host: "api.openai.com"),
        BundledService(title: "Anthropic Claude", suffix: "anthropic.translation", host: "api.anthropic.com"),
        BundledService(title: "Google Gemini", suffix: "gemini.translation", host: "generativelanguage.googleapis.com"),
        BundledService(title: "Google Cloud Vision", suffix: "google.vision", host: "vision.googleapis.com"),
        BundledService(title: "Google Cloud Text-to-Speech", suffix: "google.speech", host: "texttospeech.googleapis.com")
    ]
}
