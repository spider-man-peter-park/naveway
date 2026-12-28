import SwiftUI

private let bundledTitles = Dictionary(uniqueKeysWithValues: BundledServices.all.map { ($0.id, $0.title) })

struct ServiceSearch {
    private let words: [String]
    private let locale: Locale

    init(_ query: String, locale: Locale = .current) {
        words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        self.locale = locale
    }

    func matches(_ fields: String...) -> Bool {
        words.allSatisfy { word in
            fields.contains { field in
                field.range(of: word, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: locale) != nil
            }
        }
    }
}

extension BundledService {
    // Search terms never replace provider names, installed identifiers or network hosts.
    var searchAliases: String {
        let provider = switch suffix {
        case "caiyun.translation": "彩云小译 彩云翻译"
        case "youdao.translation": "网易有道翻译"
        case "youdao.ocr": "网易有道"
        case "baidu.translation": "百度翻译"
        case "baidu.ocr": "百度"
        case "qianfan.translation": "百度千帆"
        case "niutrans.translation": "小牛翻译"
        case "aliyun.translation": "阿里云机器翻译"
        case "amazon.translation": "亚马逊翻译 AWS"
        case "azure.openai.translation", "microsoft.speech": "微软"
        case "microsoft.translation": "微软翻译"
        case "google.translation": "谷歌翻译 谷歌云"
        case "google.vision", "google.speech", "gemini.translation": "谷歌云"
        case "volcengine.translation": "火山引擎翻译"
        case "volcengine.ocr", "volcengine.speech": "火山引擎"
        case "tencent.text.translation": "腾讯云文本翻译 腾讯翻译 旧版"
        case "tencent.image.ocr": "腾讯云图片翻译 旧版"
        case "tencent.image.translation": "腾讯云图片翻译"
        case "tencent.ocr", "tencent.speech": "腾讯云"
        case "tencent.hy.mt3.translation", "tencent.hunyuan.guangzhou.translation": "腾讯混元 广州"
        case "tencent.hunyuan.singapore.translation": "腾讯混元 新加坡"
        case "deepseek.translation": "深度求索"
        case "qwen.beijing.translation", "qwen.mt.beijing.translation": "通义千问 阿里云 北京"
        case "qwen.singapore.translation", "qwen.mt.singapore.translation": "通义千问 阿里云 新加坡"
        case "siliconflow.mainland.translation", "siliconflow.international.translation": "硅基流动"
        case "kimi.mainland.translation", "kimi.international.translation": "月之暗面"
        case "doubao.translation": "豆包 火山方舟 北京"
        case "glm.mainland.translation", "glm.international.translation": "智谱 清言"
        case "modelscope.translation": "魔搭"
        case "bilibili.translation": "哔哩哔哩 B站"
        case "ollama.translation", "lmstudio.translation": "本地模型 本机模型 local"
        default: ""
        }
        let task = switch category {
        case .translate: "文本翻译"
        case .imageTranslate: "原图翻译 图片翻译"
        case .ocr: "文字识别 OCR"
        case .tts: "语音合成 朗读 TTS"
        }
        return provider + " " + task
    }
}

private let bundledSearchAliases = Dictionary(uniqueKeysWithValues: BundledServices.all.map { ($0.id, $0.searchAliases) })

extension Text {
    init(serviceName name: String, pluginID: String) {
        // Only names from Naveway's own catalog are localization keys. Imported names may contain Markdown.
        if bundledTitles[pluginID] == name {
            self.init(LocalizedStringKey(name))
        } else {
            self.init(verbatim: name)
        }
    }
}

extension BobPluginPackage {
    var serviceLabel: Text { Text(serviceName: info.name, pluginID: id) }
}

extension TranslationComparisonService.Identity {
    private var pluginID: String? {
        id.hasPrefix("bob.") ? String(id.dropFirst(4)) : nil
    }

    var searchAliases: String {
        if self == BuiltInComparisonServices.identity(for: .apple) { return "苹果翻译" }
        guard let pluginID, bundledTitles[pluginID] == title else { return "" }
        return bundledSearchAliases[pluginID] ?? ""
    }

    var serviceLabel: Text {
        guard let pluginID else { return Text(verbatim: title) }
        return Text(serviceName: title, pluginID: pluginID)
    }

    // Compare the names as displayed in the current language, without changing selection or pin IDs.
    private static let localizedCatalogs: [String: [String: String]] = {
        var catalogs: [String: [String: String]] = [:]
        for language in Bundle.main.localizations {
            guard let url = Bundle.main.url(forResource: language, withExtension: "lproj"),
                  let bundle = Bundle(url: url) else { continue }
            catalogs[language] = bundledTitles.mapValues { bundle.localizedString(forKey: $0, value: $0, table: nil) }
        }
        return catalogs
    }()

    func displayTitle(in locale: Locale) -> String {
        guard let pluginID, bundledTitles[pluginID] == title else { return title }
        let language = NavewayLanguage.system.identifier(preferred: [locale.identifier])
        return Self.localizedCatalogs[language]?[pluginID] ?? title
    }

    func choiceLabel(among services: [Self], locale: Locale) -> Text {
        guard let pluginID, bundledTitles[pluginID] != title else { return serviceLabel }
        let conflict = services.contains { other in
            other.id != id && other.displayTitle(in: locale) == title
        }
        return conflict ? Text(verbatim: "\(title) · \(pluginID)") : serviceLabel
    }
}

struct TranslationServicePickerItems: View {
    let plugins: [TranslationComparisonService]
    @Environment(\.locale) private var locale

    var body: some View {
        let choices = QuickTranslationPins.builtIns + plugins.map(\.identity)
        ForEach(TranslationProvider.allCases) { provider in
            Text(verbatim: provider.rawValue).tag(provider.rawValue)
        }
        ForEach(plugins, id: \.identity.id) { plugin in
            plugin.identity.choiceLabel(among: choices, locale: locale).tag(plugin.identity.id)
        }
    }
}
