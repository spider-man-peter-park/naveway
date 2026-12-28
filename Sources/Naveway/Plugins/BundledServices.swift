import Foundation

struct BundledService: Identifiable {
    let title: String
    let suffix: String
    let host: String?
    var category: BobPluginKind = .translate
    var configuredHost: (@Sendable ([String: String]) -> String?)? = nil
    var id: String { "io.github.naveway." + suffix }
    var url: URL? { Bundle.main.url(forResource: id, withExtension: "bobplugin", subdirectory: "ServicePlugins") }

    func networkHost(options: [String: String]) -> String? {
        if let configuredHost { return configuredHost(options) }
        return host
    }
}

enum BundledServices {
    static let youdaoOCR = BundledService(title: "Youdao OCR", suffix: "youdao.ocr", host: "openapi.youdao.com", category: .ocr)
    static let volcengineOCR = BundledService(title: "Volcengine OCR", suffix: "volcengine.ocr", host: "visual.volcengineapi.com", category: .ocr)
    static let tencentImageOCR = BundledService(title: "Tencent Cloud Image Translation OCR (Legacy)",
                                                suffix: "tencent.image.ocr", host: "tmt.tencentcloudapi.com", category: .ocr)
    static let tencentText = BundledService(title: "Tencent Cloud Text Translation (Legacy)",
                                            suffix: "tencent.text.translation", host: "tmt.tencentcloudapi.com")
    static let azureSpeech = BundledService(title: "Microsoft Azure Speech", suffix: "microsoft.speech",
                                            host: "eastasia.tts.speech.microsoft.com", category: .tts) { options in
        let region = options["region"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        guard !region.isEmpty else { return "eastasia.tts.speech.microsoft.com" }
        guard region.range(of: #"\A[a-z][a-z0-9]{0,31}\z"#, options: .regularExpression) != nil else { return nil }
        return region + ".tts.speech.microsoft.com"
    }

    static let azureOpenAI = BundledService(title: "Azure OpenAI", suffix: "azure.openai.translation", host: nil) { options in
        var name = options["resource"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if name.hasPrefix("https://") { name.removeFirst(8) }
        if name.hasSuffix("/") { name.removeLast() }
        let pattern = #"\A[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.(?:openai|services\.ai)\.azure\.com\z"#
        return name.range(of: pattern, options: .regularExpression) != nil ? name : nil
    }

    static let amazon = BundledService(title: "Amazon Translate", suffix: "amazon.translation", host: "translate.us-east-1.amazonaws.com") { options in
        let region = options["region"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        guard !region.isEmpty else { return "translate.us-east-1.amazonaws.com" }
        guard region.range(of: #"\A[a-z]{2}(?:-[a-z]+){1,2}-[0-9]\z"#, options: .regularExpression) != nil else { return nil }
        return "translate.\(region).amazonaws.com"
    }

    static let aliyun = BundledService(title: "Alibaba Cloud Machine Translation", suffix: "aliyun.translation",
                                       host: "mt.cn-hangzhou.aliyuncs.com") { options in
        let region = options["region"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        switch region {
        case "", "cn-hangzhou": return "mt.cn-hangzhou.aliyuncs.com"
        case "ap-southeast-1": return "mt.ap-southeast-1.aliyuncs.com"
        default: return nil
        }
    }

    static let all = [
        BundledService(title: "Google Cloud Translation", suffix: "google.translation", host: "translation.googleapis.com"),
        BundledService(title: "Microsoft Translator", suffix: "microsoft.translation", host: "api.cognitive.microsofttranslator.com"),
        BundledService(title: "Baidu Translate", suffix: "baidu.translation", host: "fanyi-api.baidu.com"),
        BundledService(title: "Youdao Translate", suffix: "youdao.translation", host: "openapi.youdao.com"),
        BundledService(title: "Caiyun Translate", suffix: "caiyun.translation", host: "api.interpreter.caiyunai.com"),
        BundledService(title: "NiuTrans", suffix: "niutrans.translation", host: "api.niutrans.com"),
        aliyun,
        amazon,
        BundledService(title: "Volcengine Translate", suffix: "volcengine.translation", host: "translate.volcengineapi.com"),
        tencentText,
        BundledService(title: "OpenAI", suffix: "openai.translation", host: "api.openai.com"),
        azureOpenAI,
        BundledService(title: "Anthropic Claude", suffix: "anthropic.translation", host: "api.anthropic.com"),
        BundledService(title: "Google Gemini", suffix: "gemini.translation", host: "generativelanguage.googleapis.com"),
        BundledService(title: "DeepSeek", suffix: "deepseek.translation", host: "api.deepseek.com"),
        BundledService(title: "OpenRouter", suffix: "openrouter.translation", host: "openrouter.ai"),
        BundledService(title: "Ollama", suffix: "ollama.translation", host: BobLocalModelAccess.host),
        BundledService(title: "LM Studio", suffix: "lmstudio.translation", host: BobLocalModelAccess.host),
        BundledService(title: "Kimi (Mainland China)", suffix: "kimi.mainland.translation", host: "api.moonshot.cn"),
        BundledService(title: "Kimi (International)", suffix: "kimi.international.translation", host: "api.moonshot.ai"),
        BundledService(title: "Qwen Chat (Beijing)", suffix: "qwen.beijing.translation", host: "dashscope.aliyuncs.com"),
        BundledService(title: "Qwen Chat (Singapore)", suffix: "qwen.singapore.translation", host: "dashscope-intl.aliyuncs.com"),
        BundledService(title: "Qwen-MT (Beijing)", suffix: "qwen.mt.beijing.translation", host: "dashscope.aliyuncs.com"),
        BundledService(title: "Qwen-MT (Singapore)", suffix: "qwen.mt.singapore.translation", host: "dashscope-intl.aliyuncs.com"),
        BundledService(title: "Tencent HY-MT3 (Guangzhou)", suffix: "tencent.hy.mt3.translation", host: "tokenhub.tencentmaas.com"),
        BundledService(title: "Tencent Hunyuan (Guangzhou)", suffix: "tencent.hunyuan.guangzhou.translation", host: "tokenhub.tencentmaas.com"),
        BundledService(title: "Tencent Hunyuan (Singapore)", suffix: "tencent.hunyuan.singapore.translation", host: "tokenhub-intl.tencentmaas.com"),
        BundledService(title: "xAI Grok", suffix: "grok.translation", host: "api.x.ai"),
        BundledService(title: "Groq", suffix: "groq.translation", host: "api.groq.com"),
        BundledService(title: "Zhipu GLM (Mainland China)", suffix: "glm.mainland.translation", host: "open.bigmodel.cn"),
        BundledService(title: "Z.ai GLM (International)", suffix: "glm.international.translation", host: "api.z.ai"),
        BundledService(title: "SiliconFlow (Mainland China)", suffix: "siliconflow.mainland.translation", host: "api.siliconflow.cn"),
        BundledService(title: "SiliconFlow (International)", suffix: "siliconflow.international.translation", host: "api.siliconflow.com"),
        BundledService(title: "AIHubMix", suffix: "aihubmix.translation", host: "aihubmix.com"),
        BundledService(title: "SophNet", suffix: "sophnet.translation", host: "api.sophnet.com"),
        BundledService(title: "302.AI (Mainland China)", suffix: "302ai.mainland.translation", host: "api.302ai.cn"),
        BundledService(title: "302.AI (International)", suffix: "302ai.international.translation", host: "api.302.ai"),
        BundledService(title: "ModelScope", suffix: "modelscope.translation", host: "api-inference.modelscope.cn"),
        BundledService(title: "MoArk (Gitee AI)", suffix: "moark.translation", host: "api.moark.com"),
        BundledService(title: "Doubao (Beijing)", suffix: "doubao.translation", host: "ark.cn-beijing.volces.com"),
        BundledService(title: "BytePlus ModelArk (Singapore)", suffix: "byteplus.translation", host: "ark.ap-southeast.bytepluses.com"),
        BundledService(title: "Baidu Qianfan", suffix: "qianfan.translation", host: "qianfan.baidubce.com"),
        BundledService(title: "bilibili Index-Translate", suffix: "bilibili.translation", host: "index-translate.bilibili.com"),
        BundledService(title: "Google Cloud Vision", suffix: "google.vision", host: "vision.googleapis.com", category: .ocr),
        BundledService(title: "Baidu OCR (Standard with Positions)", suffix: "baidu.ocr", host: "aip.baidubce.com", category: .ocr),
        BundledService(title: "Tencent Cloud OCR (High Accuracy)", suffix: "tencent.ocr", host: "ocr.tencentcloudapi.com", category: .ocr),
        tencentImageOCR,
        BundledService(title: "Tencent Cloud Image Translation", suffix: "tencent.image.translation", host: "tmt.tencentcloudapi.com", category: .imageTranslate),
        volcengineOCR,
        youdaoOCR,
        azureSpeech,
        BundledService(title: "Volcengine Speech", suffix: "volcengine.speech", host: "openspeech.bytedance.com", category: .tts),
        BundledService(title: "Tencent Cloud Text-to-Speech", suffix: "tencent.speech", host: "tts.tencentcloudapi.com", category: .tts),
        BundledService(title: "Google Cloud Text-to-Speech", suffix: "google.speech", host: "texttospeech.googleapis.com", category: .tts)
    ]
}
