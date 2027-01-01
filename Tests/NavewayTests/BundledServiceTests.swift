import AVFoundation
import CryptoKit
import Foundation
import ImageIO
import JavaScriptCore
import Testing
@testable import Naveway

struct BundledServiceTests {
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Integrations/ServicePlugins")
    private let chatProviders: [(folder: String, endpoint: String, model: String, wrongHost: String)] = [
        ("deepseek-translation", "https://api.deepseek.com/chat/completions", "deepseek-flash", "openrouter.ai"),
        ("openrouter-translation", "https://openrouter.ai/api/v1/chat/completions", "deepseek/deepseek-r1:free", "api.deepseek.com"),
        ("kimi-mainland-translation", "https://api.moonshot.cn/v1/chat/completions", "kimi-k3.1-pro", "api.moonshot.ai"),
        ("kimi-international-translation", "https://api.moonshot.ai/v1/chat/completions", "kimi-k3.1-pro", "api.moonshot.cn"),
        ("qwen-beijing-translation", "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions", "qwen3.7-plus", "dashscope-intl.aliyuncs.com"),
        ("qwen-singapore-translation", "https://dashscope-intl.aliyuncs.com/compatible-mode/v1/chat/completions", "qwen3.7-plus", "dashscope.aliyuncs.com"),
        ("grok-translation", "https://api.x.ai/v1/chat/completions", "grok-4.7", "api.moonshot.ai"),
        ("groq-translation", "https://api.groq.com/openai/v1/chat/completions", "openai/gpt-oss-20b", "api.openai.com"),
        ("glm-mainland-translation", "https://open.bigmodel.cn/api/paas/v4/chat/completions", "glm-4.7", "api.z.ai"),
        ("glm-international-translation", "https://api.z.ai/api/paas/v4/chat/completions", "glm-4.7", "open.bigmodel.cn"),
        ("siliconflow-mainland-translation", "https://api.siliconflow.cn/v1/chat/completions", "Qwen/Qwen3-32B", "api.siliconflow.com"),
        ("siliconflow-international-translation", "https://api.siliconflow.com/v1/chat/completions", "deepseek-ai/DeepSeek-V3.2", "api.siliconflow.cn"),
        ("aihubmix-translation", "https://aihubmix.com/v1/chat/completions", "gpt-4o-mini", "api.openai.com"),
        ("sophnet-translation", "https://api.sophnet.com/v1/chat/completions", "DeepSeek-V3.2", "api.deepseek.com"),
        ("302ai-mainland-translation", "https://api.302ai.cn/v1/chat/completions", "gemini-3-flash-preview", "api.302.ai"),
        ("302ai-international-translation", "https://api.302.ai/v1/chat/completions", "gpt-4o-mini", "api.302ai.cn"),
        ("modelscope-translation", "https://api-inference.modelscope.cn/v1/chat/completions", "Qwen/Qwen3.5-27B", "api.siliconflow.cn"),
        ("moark-translation", "https://api.moark.com/v1/chat/completions", "Qwen2.5-72B-Instruct", "api-inference.modelscope.cn"),
        ("tencent-hunyuan-guangzhou-translation", "https://tokenhub.tencentmaas.com/v1/chat/completions", "hy3", "tokenhub-intl.tencentmaas.com"),
        ("tencent-hunyuan-singapore-translation", "https://tokenhub-intl.tencentmaas.com/v1/chat/completions", "hy3", "tokenhub.tencentmaas.com"),
        ("doubao-translation", "https://ark.cn-beijing.volces.com/api/v3/chat/completions", "doubao-seed-1-6-250615", "ark.ap-southeast.bytepluses.com"),
        ("byteplus-translation", "https://ark.ap-southeast.bytepluses.com/api/v3/chat/completions", "ep-20261120110845-fixture", "ark.cn-beijing.volces.com"),
        ("qianfan-translation", "https://qianfan.baidubce.com/v2/chat/completions", "ernie-4.5-turbo-128k", "fanyi-api.baidu.com")
    ]
    private let mtProviders: [(folder: String, host: String, wrongHost: String)] = [
        ("qwen-mt-beijing-translation", "dashscope.aliyuncs.com", "dashscope-intl.aliyuncs.com"),
        ("qwen-mt-singapore-translation", "dashscope-intl.aliyuncs.com", "dashscope.aliyuncs.com")
    ]

    @Test func providerFailuresKeepTheWorkerMessageAndLocalizeOnlyAtPresentation() throws {
        let examples = [
            (try exercise("baidu-translation", response: ["error_code": "54003"]),
             "Baidu translation error 54003.", "Baidu translation error %@."),
            (try exercise("youdao-translation", response: ["errorCode": "00401"]),
             "Youdao translation error 00401.", "Youdao translation error %@."),
            (try exercise("google-vision", category: "ocr", response: ["responses": [["error": ["code": 7]]]]),
             "Cloud Vision could not recognize the image (7).", "Cloud Vision could not recognize the image (%@)."),
            (try exercise("google-translation", response: [:], status: 429),
             "The provider returned HTTP 429.", "The provider returned HTTP %@.")
        ]
        for (reply, raw, key) in examples {
            let message = try #require(reply["error"] as? String)
            #expect(message == raw)
            let error = BobPluginFailure(message)
            let resource = LocalizedStringResource(translationError: error)
            #expect(resource.key == key)
            #expect(String(localized: resource) == raw)
            #expect(error.localizedDescription == raw)
        }
    }

    @Test func allBundledCredentialPromptsHaveChineseTranslations() throws {
        let path = root.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Packaging/Localization/zh-Hans.lproj/Localizable.strings")
        let data = try Data(contentsOf: path)
        let catalog = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
        let folders = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        var prompts = Set<String>()
        for folder in folders {
            let script = folder.appendingPathComponent("main.js")
            guard FileManager.default.fileExists(atPath: script.path) else { continue }
            let source = try String(contentsOf: script, encoding: .utf8)
            for match in source.matches(of: #/required\(\s*"[^"]+"\s*,\s*"([^"]+)"\s*\)/#) {
                prompts.insert("Enter \(match.1) in the service settings.")
            }
        }
        #expect(prompts.contains("Enter a Gemini API key in the service settings."))
        for key in prompts {
            let value = try #require(catalog[key], "Missing credential prompt \(key)")
            #expect(value.contains("服务设置"))
        }
    }

    private func exercise(_ folder: String, category: String = "translate", response: Any,
                          key: String = "FAKE_TEST_KEY", model: String = "fixture-model",
                          queryOptions: [String: Any] = [:], status: Int = 200,
                          responseMode: String = "complete", chunks: [String]? = nil,
                          secret: String = "secret", imageBase64: String = "aW1n",
                          replies: [[String: Any]] = [], timestamp: Int = 0,
                          rawData: String? = nil, mimeType: String? = nil,
                          options: [String: String] = [:]) throws -> [String: Any] {
        let js = try #require(JSContext())
        let files = ["./service": root.appendingPathComponent("shared/service.js"),
                     "./model-prompt": root.appendingPathComponent("shared/model-prompt.js"),
                     "./model-generation": root.appendingPathComponent("shared/model-generation.js"),
                     "./model-response": root.appendingPathComponent("shared/model-response.js"),
                     "./thinking": root.appendingPathComponent("shared/thinking.js"),
                     "./chat-completion": root.appendingPathComponent("shared/chat-completion.js"),
                     "./qwen-mt": root.appendingPathComponent("shared/qwen-mt.js"),
                     "./tencent-cloud": root.appendingPathComponent("shared/tencent-cloud.js"),
                     "./tencent-image": root.appendingPathComponent("shared/tencent-image.js"),
                     "./volcengine": root.appendingPathComponent("shared/volcengine.js"),
                     "./local-model": root.appendingPathComponent("shared/local-model.js"),
                     "./crypto-js": root.appendingPathComponent("vendor/crypto-js.js"),
                     "main": root.appendingPathComponent(folder + "/main.js")]
        let scripts = try files.mapValues { try String(contentsOf: $0, encoding: .utf8) }
        js.setObject(scripts, forKeyedSubscript: "scripts" as NSString)
        let manifest = try Data(contentsOf: root.appendingPathComponent(folder + "/info.json"))
        js.setObject(try JSONSerialization.jsonObject(with: manifest), forKeyedSubscript: "$info" as NSString)
        let utf8Size: @convention(block) (String) -> Int = { $0.utf8.count }
        js.setObject(utf8Size, forKeyedSubscript: "utf8Size" as NSString)
        let defaults = ["key":key, "model":model, "appID":"sample", "secret":secret, "region":"eastasia", "responseMode":responseMode]
        js.setObject(defaults.merging(options) { _, newValue in newValue }, forKeyedSubscript: "$option" as NSString)
        js.setObject(response, forKeyedSubscript: "reply" as NSString)
        js.setObject(replies, forKeyedSubscript: "replies" as NSString)
        js.setObject(imageBase64, forKeyedSubscript: "imageBase64" as NSString)
        js.setObject(timestamp, forKeyedSubscript: "timestamp" as NSString)
        js.setObject(category, forKeyedSubscript: "category" as NSString)
        js.setObject(queryOptions, forKeyedSubscript: "queryOptions" as NSString)
        js.setObject(status, forKeyedSubscript: "status" as NSString)
        js.setObject(chunks ?? [], forKeyedSubscript: "chunks" as NSString)
        js.setObject(chunks != nil, forKeyedSubscript: "hasStream" as NSString)
        js.setObject(rawData ?? "", forKeyedSubscript: "rawDataBase64" as NSString)
        js.setObject(mimeType ?? "", forKeyedSubscript: "mimeType" as NSString)
        js.evaluateScript(#"""
        const result = {requestCount:0, requests:[], previews:[], reasoningPreviews:[]}, cache = {};
        const cancelSignal = {};
        globalThis.$data = {fromUTF8: text => ({length: utf8Size(text)})};
        let entropy = 0x01020300;
        globalThis.crypto = {getRandomValues: values => {
          for (let index = 0; index < values.length; index++) values[index] = ++entropy;
          return values;
        }};
        if (timestamp) Date.now = () => timestamp * 1000;
        const $http = {request: async args => {
          result.request = args;
          result.cancelSignalPassed = args.cancelSignal === cancelSignal;
          const next = replies[result.requestCount];
          result.requests.push(args);
          result.requestCount++;
          if (replies.length) {
            if (!next) throw Error("Unexpected request to the fixture.");
            return {response:{statusCode:next.status ?? 200}, data:next.data};
          }
          const data = reply?.Response?.SessionId === "$echo" && typeof args.body === "string"
            ? {Response:{...reply.Response, SessionId:JSON.parse(args.body).SessionId}} : reply;
          const rawData = rawDataBase64 ? {toBase64: () => rawDataBase64} : undefined;
          return {response:{statusCode:status, MIMEType:mimeType}, data, rawData};
        }};
        if (hasStream) $http.streamRequest = async args => {
          result.request = args;
          result.requestCount++;
          result.cancelSignalPassed = args.cancelSignal === cancelSignal;
          for (const text of chunks) args.streamHandler({text});
          return {response:{statusCode:status, MIMEType:mimeType}};
        };
        function load(name) {
          if (!(name in scripts)) throw Error("Unknown module");
          if (cache[name]) return cache[name];
          const module = {exports:{}};
          new Function("module","exports","require",scripts[name])(module,module.exports,load);
          return cache[name] = module.exports;
        }
        const query = {text:"A & 好", from:"auto", to:"zh-Hans", lang:"en", image:{toBase64:()=>imageBase64},
          cancelSignal, onStream:value => {
            result.previews.push(value.content.text);
            result.reasoningPreviews.push(value.thinkInfo?.content ?? null);
          }, ...queryOptions};
        const plugin = load("main");
        result.supportsBoundingBox = plugin.supportBoundingBox?.() === true;
        result.languages = plugin.supportLanguages();
        plugin[category](query, value => result.value = value).catch(error => result.error = error.message);
        """#)
        #expect(js.exception == nil)
        let value = try #require(js.evaluateScript("JSON.stringify(result)")?.toString())
        return try #require(JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any])
    }

    @Test func humanReadableSourcesMatchAllPackagedServiceIdentities() throws {
        let catalogFolders = BundledServices.all.map { $0.suffix.replacingOccurrences(of: ".", with: "-") }
        let folders = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        let manifestFolders = folders.filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("info.json").path) }
        #expect(Set(catalogFolders) == Set(manifestFolders.map(\.lastPathComponent)))
        #expect(Set(catalogFolders).count == catalogFolders.count)
        for item in BundledServices.all {
            let url = root.appendingPathComponent(item.suffix.replacingOccurrences(of: ".", with: "-")).appendingPathComponent("info.json")
            let data = try Data(contentsOf: url)
            let manifest = try JSONDecoder().decode(BobPluginManifest.self, from: data)
            let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(manifest.identifier == item.id)
            #expect(manifest.category == item.category)
            #expect(manifest.name == item.title)
            #expect(json["navewayHost"] as? String == item.host)
        }
    }

    @Test func ocrServiceManagerLimitsCategoriesAndNeverSelectsAnUnrelatedService() {
        let ocr = BobServiceScope.ocr
        #expect(BobPluginKind.allCases.filter(ocr.includes) == [.ocr])
        #expect(BobPluginKind.allCases.allSatisfy(BobServiceScope.all.includes))
        let ids = BundledServices.all.filter { ocr.includes($0.category) }.map(\.id)
        #expect(ids.count == 6)
        #expect(ocr.selection(BundledServices.youdaoOCR.id, ids: ids) == BundledServices.youdaoOCR.id)
        #expect(ocr.selection("", ids: ids) == nil)
        #expect(ocr.selection("removed", ids: ids) == nil)
        #expect(BobServiceScope.all.selection(nil, ids: ids) == ids.first)
    }

    @Test func serviceCatalogAcceptsLocalizedNamesEnglishIDsAndExactProviderHosts() {
        let catalog = BundledServiceCatalog(scope: .all, installed: [:])
        func results(_ term: String, kind: BobPluginKind? = nil) -> [String] {
            catalog.matches(term, category: kind, installedOnly: false) {
                $0 == BundledServices.tencentImageOCR.title ? "Tencent Cloud 图片翻译 OCR（旧版）" : $0
            }.map(\.id)
        }
        #expect(results(" \n") == BundledServices.all.map(\.id))
        #expect(results("  图片翻译 OCR ") == [BundledServices.tencentImageOCR.id])
        #expect(results("IMAGE TRANSLATION OCR") == [BundledServices.tencentImageOCR.id])
        #expect(results("io.github.naveway.tencent.text.translation") == [BundledServices.tencentText.id])
        #expect(results("tmt.tencentcloudapi.com").count == 3)
        #expect(results("tmt.tencentcloudapi.com", kind: .ocr) == [BundledServices.tencentImageOCR.id])
        #expect(results("tmt.tencentcloudapi.com", kind: .tts).isEmpty)
        #expect(results("127.0.0.1", kind: .translate).count == 2)
    }

    @Test func chineseNamesAndMixedTermsKeepTheCatalogOrderAndScope() {
        let catalog = BundledServiceCatalog(scope: .all, installed: [BundledServices.tencentImageOCR.id: false])
        func results(_ term: String, installedOnly: Bool = false) -> [String] {
            catalog.matches(term, category: nil, installedOnly: installedOnly) { $0 }.map(\.suffix)
        }
        #expect(results("彩云小译") == ["caiyun.translation"])
        #expect(results("  有道 ") == ["youdao.translation", "youdao.ocr"])
        #expect(results("腾讯云　ocr") == ["tencent.ocr", "tencent.image.ocr"])
        #expect(results("腾讯云 文字识别", installedOnly: true) == ["tencent.image.ocr"])
        #expect(results("图片翻译 OCR") == ["tencent.image.ocr"])
        #expect(results("新加坡 通义千问 MT") == ["qwen.mt.singapore.translation"])
        #expect(results("本地模型 127.0.0.1") == ["ollama.translation", "lmstudio.translation"])
        #expect(results("腾讯 百度").isEmpty)
    }

    @Test func searchByTaskUsesEachServiceCategoryEvenWithoutTheAcronymInItsTitle() {
        let catalog = BundledServiceCatalog(scope: .all, installed: [:])
        for (term, category) in [("文字识别", BobPluginKind.ocr), ("语音合成", .tts)] {
            let result = catalog.matches(term, category: nil, installedOnly: false) { $0 }
            #expect(result.map(\.id) == catalog.entries.filter { $0.category == category }.map(\.id))
        }
        let ocr = BundledServiceCatalog(scope: .ocr, installed: [:])
        #expect(ocr.matches("谷歌", category: nil, installedOnly: false) { $0 }.map(\.suffix) == ["google.vision"])
        #expect(ocr.matches("谷歌 语音", category: nil, installedOnly: false) { $0 }.isEmpty)
    }

    @Test func installedServicesIncludeDisabledOnesWithoutCrossingTheOCRScope() {
        let installed = [BundledServices.tencentImageOCR.id: false, BundledServices.tencentText.id: true,
                         "third.party": true]
        let ocr = BundledServiceCatalog(scope: .ocr, installed: installed)
        #expect(ocr.entries.count == 6 && ocr.entries.allSatisfy { $0.category == .ocr })
        let shown = ocr.matches("", category: nil, installedOnly: true) { $0 }
        #expect(shown.map(\.id) == [BundledServices.tencentImageOCR.id])
        #expect(ocr.matches("", category: .translate, installedOnly: false) { $0 }.isEmpty)
        let all = BundledServiceCatalog(scope: .all, installed: installed)
        #expect(all.matches("", category: nil, installedOnly: true) { $0 }.count == 2)
        #expect(all.matches("Azure", category: nil, installedOnly: true) { $0 }.isEmpty)
    }

    @Test func retirementNoticesOnlyApplyToTheTwoSpecificLegacyAPIs() throws {
        let warnings = BundledServices.all.compactMap { LegacyTranslationNotice(serviceID: $0.id) }
        #expect(warnings.count == 2)
        let image = try #require(LegacyTranslationNotice(serviceID: BundledServices.tencentImageOCR.id))
        let text = try #require(LegacyTranslationNotice(serviceID: BundledServices.tencentText.id))
        #expect(image == .imageOCR && image.url.lastPathComponent == "2274")
        #expect(text == .text && text.url.lastPathComponent == "2482")
        #expect(LegacyTranslationNotice(serviceID: "io.github.naveway.tencent.image.translation") == nil)
        #expect(LegacyTranslationNotice(serviceID: "io.github.naveway.tencent.ocr") == nil)
        #expect(LegacyTranslationNotice(serviceID: "third.party") == nil)
    }

    @Test func googleAndMicrosoftAdaptersUseHeadersAndLanguagePairs() throws {
        let google = try exercise("google-translation", response: ["data":["translations":[["translatedText":"A &amp; B", "detectedSourceLanguage":"en"]]]])
        let request = try #require(google["request"] as? [String: Any])
        #expect((request["header"] as? [String:String])?["X-Goog-Api-Key"] == "FAKE_TEST_KEY")
        #expect((request["body"] as? [String:String])?["target"] == "zh-CN")
        let envelope = try #require(google["value"] as? [String: Any])
        let value = try #require(envelope["result"] as? [String: Any])
        #expect((value["content"] as? [String:String])?["text"] == "A & B")
        let azure = try exercise("microsoft-translation", response: [["detectedLanguage":["language":"en"],"translations":[["text":"甲","to":"zh-Hans"]]]])
        let second = try #require(azure["request"] as? [String: Any])
        #expect((second["header"] as? [String:String])?["Ocp-Apim-Subscription-Region"] == "eastasia")
        #expect((second["url"] as? String)?.contains("from=") == false)
        let missing = try exercise("google-translation", response: [:], key: "")
        #expect(missing["error"] != nil && missing["request"] == nil)
    }

    @Test func cloudTranslationRequestsUseNativePortugueseRegionsAndExactScriptCodes() throws {
        let googleFixture = ["data": ["translations": [["translatedText": "fixture"]]]]
        for (from, to) in [("pt-BR", "pt-PT"), ("pt-PT", "pt-BR"), ("bs", "sa")] {
            let value = try exercise("google-translation", response: googleFixture, queryOptions: ["from": from, "to": to])
            let request = try #require(value["request"] as? [String: Any])
            let body = try #require(request["body"] as? [String: String])
            #expect(body["source"] == from && body["target"] == to)
            let languages = try #require(value["languages"] as? [String])
            #expect(languages.contains(from) && languages.contains(to) && !languages.contains("sr-Latn"))
        }
        for (from, to, source, target) in [("pt-BR", "pt-PT", "pt", "pt-pt"), ("pt-PT", "pt-BR", "pt-pt", "pt"),
                                           ("sr-Latn", "sr-Cyrl", "sr-Latn", "sr-Cyrl")] {
            let reply = try exercise("microsoft-translation", response: [["translations": [["text": "fixture", "to": target]]]],
                                     queryOptions: ["from": from, "to": to])
            let request = try #require(reply["request"] as? [String: Any])
            #expect((request["url"] as? String)?.hasSuffix("&to=\(target)&from=\(source)") == true)
            let result = try #require((reply["value"] as? [String: Any])?["result"] as? [String: Any])
            #expect(result["from"] as? String == from && result["to"] as? String == to)
            let languages = try #require(reply["languages"] as? [String])
            #expect(languages.contains(from) && languages.contains(to) && !languages.contains("sa"))
        }
    }

    @Test func signedAndFormTranslatorsKeepProviderSpecificPortugueseCodes() throws {
        for (folder, brazil, response) in [
            ("baidu-translation", "pot", ["from": "pot", "trans_result": [["dst": "fixture"]]] as [String: Any]),
            ("niutrans-translation", "pt-BR", ["tgt_text": "fixture", "from": "pt-BR"])
        ] {
            for (from, to, source, target) in [("pt-BR", "en", brazil, "en"), ("en", "pt-BR", "en", brazil)] {
                let reply = try exercise(folder, response: response, queryOptions: ["from": from, "to": to])
                let request = try #require(reply["request"] as? [String: Any])
                let body = try #require(request["body"] as? [String: String])
                #expect(body["from"] == source && body["to"] == target)
                let choices = try #require(reply["languages"] as? [String])
                #expect(choices.contains("pt-BR") && choices.contains("pt") && !choices.contains("pt-PT"))
            }
        }
        let reply = try exercise("amazon-translation", response: ["TranslatedText": "fixture"], key: "ASIAFIXTURE012345678",
                                 queryOptions: ["from": "pt-BR", "to": "pt-PT"], options: ["region": "ap-southeast-1"])
        let request = try #require(reply["request"] as? [String: Any])
        #expect(request["body"] as? String == #"{"SourceLanguageCode":"pt","TargetLanguageCode":"pt-PT","Text":"A & 好"}"#)
        let result = try #require((reply["value"] as? [String: Any])?["result"] as? [String: Any])
        #expect(result["from"] as? String == "pt-BR" && result["to"] as? String == "pt-PT")
        #expect(TranslationLanguage(rawValue: "pt-BR")?.deepLCode == "PT-BR")
        #expect(TranslationLanguage(rawValue: "pt-PT")?.deepLCode == "PT-PT")
        #expect(TranslationLanguage(rawValue: "pt-PT")?.deepLSourceCode == "PT")
    }

    @Test func azureOpenAIUsesOnlyItsConfiguredResourceAndDeployment() throws {
        let fixture = ["choices": [["finish_reason": "stop", "message": ["content": "译文"]]]]
        let options = ["resource": " https://Translation-Fixture.services.ai.azure.com/ "]
        let result = try exercise("azure-openai-translation", response: fixture, model: "deployment_1", options: options)
        let request = try #require(result["request"] as? [String: Any])
        #expect(request["url"] as? String == "https://translation-fixture.services.ai.azure.com/openai/v1/chat/completions")
        #expect((request["header"] as? [String: String])?["Authorization"] == "Bearer FAKE_TEST_KEY")
        #expect((request["body"] as? [String: Any])?["model"] as? String == "deployment_1")
        #expect(try chatResult(result) == ["format": "markdown", "text": "译文"])
        #expect(BundledServices.azureOpenAI.networkHost(options: options) == "translation-fixture.services.ai.azure.com")
        #expect(BundledServices.azureOpenAI.networkHost(options: ["resource": "example.openai.azure.com"]) == "example.openai.azure.com")

        for resource in ["", "custom.example", "user@demo.openai.azure.com", "demo.openai.azure.com:443",
                         "demo.openai.azure.com.example", "demo.openai.azure.com/openai/v1", "-demo.openai.azure.com"] {
            let invalid = ["resource": resource]
            #expect(BundledServices.azureOpenAI.networkHost(options: invalid) == nil)
            let blocked = try exercise("azure-openai-translation", response: fixture, options: invalid)
            #expect(blocked["requestCount"] as? Int == 0)
        }
    }

    @Test func bilibiliUsesItsPublicModelWithReasoningDisabledAndNoCredential() throws {
        let fixture = ["choices": [["finish_reason": "stop", "message": ["content": "你好", "reasoning_content": "private reasoning"]]]]
        let model = "Index-Translate-35B-A3B"
        let result = try exercise("bilibili-translation", response: fixture, model: model, queryOptions: ["from": "en"])
        let request = try #require(result["request"] as? [String: Any])
        #expect(request["url"] as? String == "https://index-translate.bilibili.com/v1/chat/completions")
        #expect((request["header"] as? [String: String])?["Authorization"] == nil)
        let body = try #require(request["body"] as? [String: Any])
        #expect(body["model"] as? String == model)
        #expect((body["chat_template_kwargs"] as? [String: Bool])?["enable_thinking"] == false)
        let messages = try #require(body["messages"] as? [[String: String]])
        let prompt = try #require(messages.first)
        #expect(messages.count == 1 && prompt["role"] == "user")
        #expect(prompt["content"]?.contains("英语") == true)
        #expect(prompt["content"]?.hasSuffix("\n\nA & 好") == true)
        #expect(try chatResult(result) == ["format": "plain", "text": "你好"])
        let final = try #require((result["value"] as? [String: Any])?["result"] as? [String: Any])
        #expect(final["thinkInfo"] == nil)

        let stream = try exercise("bilibili-translation", response: [:], key: "", model: model, responseMode: "stream", chunks: [
            "data: {\"choices\":[{\"delta\":{\"content\":\"你\"}}]}\n\n",
            "data: {\"choices\":[{\"delta\":{\"content\":\"好\"},\"finish_reason\":\"stop\"}]}\n\n",
            "data: [DONE]\n\n"
        ])
        #expect(stream["previews"] as? [String] == ["你", "你好"])
        #expect(stream["cancelSignalPassed"] as? Bool == true)
        #expect(try chatResult(stream) == ["format": "plain", "text": "你好"])
    }

    @Test func caiyunKeepsWholeTextAndValidatesItsLanguageDirections() throws {
        let fixture = ["target": ["第一行\n第二行"]]
        let result = try exercise("caiyun-translation", response: fixture, queryOptions: ["text": "Line one\nLine two"])
        let request = try #require(result["request"] as? [String: Any])
        #expect(request["url"] as? String == "https://api.interpreter.caiyunai.com/v1/translator")
        #expect((request["header"] as? [String: String])?["X-Authorization"] == "token FAKE_TEST_KEY")
        let body = try #require(request["body"] as? [String: Any])
        #expect(body["source"] as? [String] == ["Line one\nLine two"])
        #expect(body["trans_type"] as? String == "auto2zh")
        #expect(body["media"] as? String == "text")
        #expect(result["cancelSignalPassed"] as? Bool == true)
        #expect(try chatResult(result) == ["format": "plain", "text": "第一行\n第二行"])

        let unsupported = try exercise("caiyun-translation", response: fixture, queryOptions: ["from": "en", "to": "ja"])
        #expect(unsupported["requestCount"] as? Int == 0)
        let malformed = try exercise("caiyun-translation", response: ["target": ["one", "two"]])
        #expect(malformed["value"] == nil && malformed["error"] != nil)
    }

    @Test func caiyunMatchesTheDocumentedDirectionsInThePickerAndRequest() throws {
        let chinese = ["zh-Hans", "zh-Hant"]
        let bothWays = ["en", "ja", "ko"]
        let intoChinese = bothWays + ["de", "es", "fr", "it", "pt", "ru", "tr", "vi"]
        let data = try Data(contentsOf: root.appendingPathComponent("caiyun-translation/info.json"))
        let manifest = try JSONDecoder().decode(BobPluginManifest.self, from: data)
        let codes = ["auto"] + chinese + intoChinese
        let choices = BobServiceLanguages(codes, manifest: manifest)
        #expect(choices.sources == codes)
        func wire(_ code: String) -> String { code == "zh-Hans" ? "zh" : code }
        for from in codes {
            let targets: [String]
            if from == "auto" { targets = chinese + bothWays }
            else if chinese.contains(from) { targets = bothWays + chinese.filter { $0 != from } }
            else { targets = chinese }
            #expect(choices.targets(from: from) == targets)
            for to in targets {
                let result = try exercise("caiyun-translation", response: ["target": ["sample"]],
                                          queryOptions: ["from": from, "to": to])
                let request = try #require(result["request"] as? [String: Any])
                let body = try #require(request["body"] as? [String: Any])
                #expect(Set(result["languages"] as? [String] ?? []) == Set(codes))
                #expect(body["trans_type"] as? String == wire(from) + "2" + wire(to))
                #expect(body["detect"] as? Bool == (from == "auto"))
                #expect(result["requestCount"] as? Int == 1 && result["error"] == nil)
            }
        }
    }

    @Test func caiyunRejectsUnsupportedTargetsBeforeSendingText() throws {
        for (source, target) in [("zh-Hans", "fr"), ("en", "ko"), ("auto", "de"), ("it", "tr"),
                                 ("ko", "ko"), ("ru", "auto"), ("zh-Hant", "zh-Hant"), ("__proto__", "en")] {
            let result = try exercise("caiyun-translation", response: ["target": ["unreachable"]],
                                      queryOptions: ["from": source, "to": target])
            #expect(result["requestCount"] as? Int == 0)
            #expect(result["error"] as? String == "Select a translation direction supported by Caiyun.")
        }
    }

    @Test func pluginLanguageControlsKeepSupportedSelectionsAndDiscardUnavailableDirections() throws {
        let data = try Data(contentsOf: root.appendingPathComponent("caiyun-translation/info.json"))
        let manifest = try JSONDecoder().decode(BobPluginManifest.self, from: data)
        let choices = BobServiceLanguages(["en", "zh-Hans", "zh-Hant", "ko", "de", "en", "other"], manifest: manifest)
        #expect(choices.sources == ["en", "zh-Hans", "zh-Hant", "ko", "de"])
        #expect(choices.targets(from: "zh-Hans") == ["en", "ko", "zh-Hant"])
        #expect(choices.preferredTarget(from: "de", keeping: "zh-Hant") == "zh-Hant")
        #expect(choices.preferredTarget(from: "ko", keeping: "en") == "zh-Hans")
        let chinese = Locale(identifier: "zh-Hans")
        #expect(BobServiceLanguages.label("ko", locale: chinese).contains("韩"))
        #expect(BobServiceLanguages.label("X_custom", locale: chinese) == "X_custom")
        let normal = BobPluginManifest(identifier: "example.test", name: "Example", version: "1.0.0",
                                       category: .translate, options: nil, minBobVersion: nil)
        let fallback = BobServiceLanguages(["auto", "en", "X_custom"], manifest: normal)
        #expect(fallback.sources == ["auto", "en", "X_custom"] && fallback.targets(from: "auto") == ["en", "X_custom"])
        let speech = BobPluginManifest(identifier: "example.voice", name: "Example", version: "1.0.0",
                                       category: .tts, options: nil, minBobVersion: nil)
        #expect(BobServiceLanguages(["auto", "en"], manifest: speech).sources == ["en"])
    }

    @Test func niuTransFormEncodesTextAndPreservesDetectedLanguage() throws {
        let result = try exercise("niutrans-translation", response: ["tgt_text": "Hello", "from": "cht"], queryOptions: ["to": "en"])
        let request = try #require(result["request"] as? [String: Any])
        #expect(request["url"] as? String == "https://api.niutrans.com/NiuTransServer/translation")
        let form = try BobHTTPRequest.make(request, hosts: ["api.niutrans.com"])
        let bytes = try #require(form.httpBody)
        #expect(String(decoding: bytes, as: UTF8.self) == "apikey=FAKE_TEST_KEY&from=auto&src_text=A%20%26%20%E5%A5%BD&to=en")
        #expect(result["cancelSignalPassed"] as? Bool == true)
        let value = try #require((result["value"] as? [String: Any])?["result"] as? [String: Any])
        #expect(value["from"] as? String == "zh-Hant")
        #expect(try chatResult(result) == ["format": "plain", "text": "Hello"])
        let error = try exercise("niutrans-translation", response: ["error_code": 130001, "error_msg": "untrusted provider detail"])
        #expect(error["value"] == nil && error["error"] as? String == "The provider did not complete the translation.")
    }

    @Test func amazonTranslateSignsTheExactUTF8BodyAndOptionalSessionToken() throws {
        let result = try exercise("amazon-translation", response: ["TranslatedText": "译文", "SourceLanguageCode": "en"],
                                  key: "ASIAFIXTURE012345678", secret: "fixture-secret-key", timestamp: 1_767_225_600,
                                  options: ["region": "ap-southeast-1", "token": "fixture-session"])
        let request = try #require(result["request"] as? [String: Any])
        #expect(request["url"] as? String == "https://translate.ap-southeast-1.amazonaws.com/")
        let body = #"{"SourceLanguageCode":"auto","TargetLanguageCode":"zh","Text":"A & 好"}"#
        #expect(request["body"] as? String == body)
        let headers = try #require(request["header"] as? [String: String])
        #expect(headers["x-amz-target"] == "AWSShineFrontendService_20170701.TranslateText")
        #expect(headers["x-amz-date"] == "20260101T000000Z")
        #expect(headers["x-amz-security-token"] == "fixture-session")
        // Computed independently using Python hashlib and hmac.
        #expect(headers["Authorization"] == "AWS4-HMAC-SHA256 Credential=ASIAFIXTURE012345678/20260101/ap-southeast-1/translate/aws4_request, " +
                "SignedHeaders=content-type;host;x-amz-date;x-amz-security-token;x-amz-target, " +
                "Signature=0707b21e397cc7e1b65a06d6a9cabe547a935094e75610e514ff2bc11a908167")
        let transport = try BobHTTPRequest.make(request, hosts: ["translate.ap-southeast-1.amazonaws.com"])
        #expect(transport.httpBody == Data(body.utf8))
        #expect(try chatResult(result) == ["format": "plain", "text": "译文"])

        let oversized = try exercise("amazon-translation", response: [:], key: "ASIAFIXTURE012345678",
                                     queryOptions: ["text": String(repeating: "字", count: 3_334)])
        #expect(oversized["requestCount"] as? Int == 0)
        let invalidRegion = try exercise("amazon-translation", response: [:], key: "ASIAFIXTURE012345678",
                                         options: ["region": "us-wrong-1"])
        #expect(invalidRegion["requestCount"] as? Int == 0)
    }

    @Test func alibabaSignsPercentEncodedRPCFormAndTemporaryCredentials() throws {
        let result = try exercise("aliyun-translation", response: ["Code": 200, "Data": ["Translated": "譯文", "DetectedLanguage": "en"]],
                                  key: "LTAI_FIXTURE", queryOptions: ["to": "zh-Hant"], secret: "fixture-secret-key",
                                  timestamp: 1_767_225_600, options: ["region": "ap-southeast-1", "token": "fixture-sts"])
        let request = try #require(result["request"] as? [String: Any])
        #expect(request["url"] as? String == "https://mt.ap-southeast-1.aliyuncs.com/")
        let body = "FormatType=text&Scene=general&SourceLanguage=auto&SourceText=A%20%26%20%E5%A5%BD&TargetLanguage=zh-tw"
        #expect(request["body"] as? String == body)
        let headers = try #require(request["header"] as? [String: String])
        #expect(headers["x-acs-date"] == "2026-01-01T00:00:00Z")
        #expect(headers["x-acs-action"] == "TranslateGeneral")
        #expect(headers["x-acs-signature-nonce"] == "0102030405060708090a0b0c0d0e0f10")
        #expect(headers["x-acs-security-token"] == "fixture-sts")
        // Computed independently using Python hashlib and hmac.
        #expect(headers["Authorization"] == "ACS3-HMAC-SHA256 Credential=LTAI_FIXTURE," +
                "SignedHeaders=content-type;host;x-acs-action;x-acs-content-sha256;x-acs-date;x-acs-security-token;x-acs-signature-nonce;x-acs-version," +
                "Signature=56c7f6698bd12d5e00d7f534ebc0c4136590a0fca552902b81bb1165c6852089")
        let transport = try BobHTTPRequest.make(request, hosts: ["mt.ap-southeast-1.aliyuncs.com"])
        #expect(transport.httpBody == Data(body.utf8))
        #expect(try chatResult(result) == ["format": "plain", "text": "譯文"])
        #expect(BundledServices.aliyun.networkHost(options: ["region": "ap-southeast-1"]) == "mt.ap-southeast-1.aliyuncs.com")
    }

    @Test func regionalAndPublicAdaptersRequireTheirExactNetworkGrant() throws {
        let cases: [(String, [String], [String: String], String)] = [
            ("azure-openai-translation", ["chat-completion.js"], ["resource": "one.openai.azure.com", "model": "fixture"], "two.openai.azure.com"),
            ("bilibili-translation", ["chat-completion.js"], ["model": "Index-Translate-2B"], "www.bilibili.com"),
            ("caiyun-translation", [], [:], "fanyi.caiyunapp.com"),
            ("niutrans-translation", [], [:], "niutrans.com"),
            ("amazon-translation", ["crypto-js.js"], ["region": "ap-southeast-1"], "translate.us-east-1.amazonaws.com"),
            ("aliyun-translation", ["crypto-js.js"], ["region": "ap-southeast-1"], "mt.cn-hangzhou.aliyuncs.com")
        ]
        for (folder, helpers, options, wrongHost) in cases {
            let adapter = try package(in: folder, helpers: ["service.js"] + helpers)
            let service = BobService(package: adapter, enabled: true, options: options, hosts: [wrongHost])
            var job = BobJob(service: service, inspect: false)
            job.text = "Synthetic only"
            job.to = "zh-Hans"
            job.sessionOptions = ["key": "AKIDEXAMPLE", "secret": "fixture-secret-key"]
            let denied = try BobPluginWorker.evaluate(job, protocols: [BobFixtureURLProtocol.self])
            #expect(denied.error?.contains("HTTPS permission") == true)
            #expect(denied.text == nil)
        }
    }

    @Test func volcengineSignsTheExactUTF8BodyAndDecodesTheResponse() throws {
        let response = ["TranslationList": [["Translation": "译文\n第二行", "DetectedSourceLanguage": "en"]]]
        let reply = try exercise("volcengine-translation", response: response,
                                 secret: "fixture-volcengine-secret", timestamp: 1_735_689_600)
        let request = try #require(reply["request"] as? [String: Any])
        let header = try #require(request["header"] as? [String: String])
        #expect(request["url"] as? String == "https://translate.volcengineapi.com/?Action=TranslateText&Version=2020-06-01")
        #expect(request["body"] as? String == #"{"TargetLanguage":"zh","TextList":["A & 好"]}"#)
        #expect(header["X-Date"] == "20250101T000000Z")
        #expect(header["X-Content-Sha256"] == "9ec634913260236c2347d0c708a5fccd3f48a9e1a0bafa24b76f3398cc4f110b")
        // Computed independently with Python's hashlib and hmac on the literal UTF-8 body.
        let signature = "cedbfa455cdef6e9d50d31e1c8266f1428c4b746b66e49152d91dbe94de975e1"
        #expect(header["Authorization"] == "HMAC-SHA256 Credential=FAKE_TEST_KEY/20250101/cn-north-1/translate/request, SignedHeaders=content-type;host;x-content-sha256;x-date, Signature=" + signature)
        #expect(reply["cancelSignalPassed"] as? Bool == true)
        let value = try #require((reply["value"] as? [String: Any])?["result"] as? [String: Any])
        #expect(value["from"] as? String == "en" && value["to"] as? String == "zh-Hans")
        #expect(value["toParagraphs"] as? [String] == ["译文", "第二行"])

        let explicit = try exercise("volcengine-translation", response: response, queryOptions: ["from": "fil", "to": "zh-Hant"])
        let explicitRequest = try #require(explicit["request"] as? [String: Any])
        #expect(explicitRequest["body"] as? String == #"{"TargetLanguage":"zh-Hant","TextList":["A & 好"],"SourceLanguage":"tl"}"#)
        let explicitResult = try #require((explicit["value"] as? [String: Any])?["result"] as? [String: Any])
        #expect(explicitResult["from"] as? String == "fil")
    }

    @Test func volcengineRejectsInvalidInputAndProviderErrors() throws {
        let tooLong = try exercise("volcengine-translation", response: [:],
                                   queryOptions: ["text": String(repeating: "好", count: 5001)])
        let missing = try exercise("volcengine-translation", response: [:], secret: "")
        let invalidDirection = try exercise("volcengine-translation", response: [:], queryOptions: ["to": "auto"])
        for result in [tooLong, missing, invalidDirection] {
            #expect(result["error"] != nil && result["requestCount"] as? Int == 0)
        }

        let denied = try exercise("volcengine-translation", response: [:], status: 403)
        #expect((denied["error"] as? String)?.contains("Check the access keys") == true)
        let rateLimited = try exercise("volcengine-translation", response: ["ResponseMetadata": ["Error": ["Code": "-429"]]])
        #expect((rateLimited["error"] as? String)?.contains("rate-limited") == true)
        let malformed = try exercise("volcengine-translation", response: ["TranslationList": [["Other": "fixture"]]])
        #expect(malformed["error"] != nil && malformed["value"] == nil)
    }

    @Test func volcengineOCRSignsTheEncodedImageAndPreservesLinePositions() throws {
        let rows: [[String: Any]] = [
            ["text": "First", "lang": "en", "rect": [[0, 0], [256, 0], [256, 64], [0, 64]]],
            ["text": "次の行", "lang": "ja", "rect": [[0, 0], [513, 0], [513, 64], [0, 64]]],
            ["text": "Crossed outline", "rect": [[0, 0], [200, 90], [200, 0], [0, 90]]],
            ["text": "   "]
        ]
        let response: [String: Any] = ["code": 10000, "data": ["ocr_infos": rows]]
        let options: [String: Any] = ["pixelWidth": 512, "pixelHeight": 256, "wantsOCRLayout": true]
        let reply = try exercise("volcengine-ocr", category: "ocr", response: response, queryOptions: options,
                                 secret: "fixture-volcengine-secret", imageBase64: "+/8=", timestamp: 1_735_689_600)
        let request = try #require(reply["request"] as? [String: Any])
        let header = try #require(request["header"] as? [String: String])
        #expect(request["url"] as? String == "https://visual.volcengineapi.com/?Action=MultiLanguageOCR&Version=2022-08-31")
        #expect(request["body"] as? String == "image_base64=%2B%2F8%3D")
        #expect(header["Content-Type"] == "application/x-www-form-urlencoded")
        #expect(header["X-Content-Sha256"] == "a602011fab27884f632f6e6dee64528be6f673b14ec488c0693154f4df87ef98")
        // This signature comes from a separate Python HMAC calculation on the encoded body.
        let signature = "05e969f77314beecd90c10a6851de802708e6dd8b56d8d5598f6b1b007f937aa"
        #expect(header["Authorization"] == "HMAC-SHA256 Credential=FAKE_TEST_KEY/20250101/cn-north-1/cv/request, SignedHeaders=content-type;host;x-content-sha256;x-date, Signature=" + signature)
        #expect(reply["cancelSignalPassed"] as? Bool == true)
        #expect(reply["supportsBoundingBox"] as? Bool == true)
        let texts = try #require(try ocrResult(reply)["texts"] as? [[String: Any]])
        #expect(texts.compactMap { $0["text"] as? String } == ["First", "次の行", "Crossed outline"])
        #expect(ocrPoints(in: texts[0]) == [["x": 0, "y": 0], ["x": 0.5, "y": 0], ["x": 0.5, "y": 0.25], ["x": 0, "y": 0.25]])
        #expect(ocrPoints(in: texts[1]) == nil && ocrPoints(in: texts[2]) == nil)
    }

    @Test func volcengineOCRRejectsInvalidImagesAndProviderErrors() throws {
        let small = try exercise("volcengine-ocr", category: "ocr", response: [:],
                                 queryOptions: ["pixelWidth": 512, "pixelHeight": 255])
        let oversized = try exercise("volcengine-ocr", category: "ocr", response: [:],
                                     imageBase64: String(repeating: "+", count: 2_800_000))
        let missing = try exercise("volcengine-ocr", category: "ocr", response: [:], secret: "")
        for response in [small, oversized, missing] {
            #expect(response["error"] != nil && response["requestCount"] as? Int == 0)
        }
        let denied = try exercise("volcengine-ocr", category: "ocr", response: ["message": "private upstream data"], status: 403)
        let error = try #require(denied["error"] as? String)
        #expect(error.contains("OCR permissions") && !error.contains("private upstream data"))
        let empty = try exercise("volcengine-ocr", category: "ocr", response: ["code": 10000, "data": ["ocr_infos": []]])
        #expect(empty["error"] as? String == "No text was detected.")
    }

    @Test func volcengineOCRWorkerEnforcesTheVisionHostGrantAndExportsLayout() throws {
        let package = try package(in: "volcengine-ocr", helpers: ["service.js", "volcengine.js", "crypto-js.js"])
        let wrong = BobService(package: package, enabled: true, hosts: ["translate.volcengineapi.com"])
        let inspection = try BobPluginWorker.evaluate(BobJob(service: wrong, inspect: true), protocols: [VolcengineFixture.self])
        #expect(inspection.supportsOCRBounds == true && inspection.languages == ["auto"])

        func job(_ service: BobService) -> BobJob {
            var job = BobJob(service: service, inspect: false)
            job.image = Data([0xfb, 0xff])
            job.pixelWidth = 512
            job.pixelHeight = 256
            job.wantsOCRLayout = true
            job.sessionOptions = ["key": "FAKE_TEST_KEY", "secret": "FAKE_TEST_SECRET"]
            return job
        }
        let denied = try BobPluginWorker.evaluate(job(wrong), protocols: [VolcengineFixture.self])
        #expect(denied.error?.contains("HTTPS permission") == true)
        let allowed = BobService(package: package, enabled: true, hosts: ["visual.volcengineapi.com"])
        let output = try BobPluginWorker.evaluate(job(allowed), protocols: [VolcengineFixture.self])
        let line = try #require(output.ocrLayout?.lines?.first)
        #expect(line.text == "Fixture text")
        #expect(line.bounds?.minX == 0.25 && line.bounds?.maxY == 0.5)
        var plain = job(allowed)
        plain.wantsOCRLayout = false
        #expect(try BobPluginWorker.evaluate(plain, protocols: [VolcengineFixture.self]).text == "Fixture text")
    }

    @Test func volcengineSpeechReassemblesSeparatelyEncodedPacketsAndChoosesTheConfiguredCredentials() throws {
        let events = VolcengineFixture.speechEvents
        let parts = [String(events[0].prefix(43)), String(events[0].dropFirst(43))] + Array(events.dropFirst())
        let result = try exercise("volcengine-speech", category: "tts", response: [:],
                                  queryOptions: ["lang": "ja"], chunks: parts, mimeType: "text/event-stream",
                                  options: ["appID": "12345", "accessToken": "do-not-send-this-fixture"])
        let request = try #require(result["request"] as? [String: Any])
        let headers = try #require(request["header"] as? [String: String])
        let payload = try #require((request["body"] as? [String: Any])?["req_params"] as? [String: Any])
        #expect(request["url"] as? String == VolcengineFixture.speechURL)
        #expect(result["cancelSignalPassed"] as? Bool == true)
        #expect(headers["X-Api-Key"] == "FAKE_TEST_KEY" && headers["X-Api-Access-Key"] == nil && headers["X-Api-App-Id"] == nil)
        #expect(headers["X-Api-Resource-Id"] == "seed-tts-2.0" && headers["Accept"] == "text/event-stream")
        #expect(payload["text"] as? String == "A & 好" && payload["speaker"] as? String == "zh_female_vv_uranus_bigtts")
        #expect(payload["additions"] as? String == #"{"explicit_language":"ja"}"#)
        let audioParams = try #require(payload["audio_params"] as? [String: Any])
        #expect(audioParams["format"] as? String == "mp3" && audioParams["sample_rate"] as? Int == 24000)
        let output = try #require((result["value"] as? [String: Any])?["result"] as? [String: String])
        #expect(output["type"] == "base64" && output["value"] == VolcengineFixture.speechAudio.base64EncodedString())

        let legacy = try exercise("volcengine-speech", category: "tts", response: [:], key: "", chunks: events,
                                  mimeType: "text/event-stream", options: ["appID": "12345", "accessToken": "legacy-fixture-token",
                                                                           "resource": "seed-tts-1.0", "voice": "fixture_voice"])
        let legacyRequest = try #require(legacy["request"] as? [String: Any])
        let oldHeaders = try #require(legacyRequest["header"] as? [String: String])
        #expect(oldHeaders["X-Api-Key"] == nil && oldHeaders["X-Api-App-Id"] == "12345")
        #expect(oldHeaders["X-Api-Access-Key"] == "legacy-fixture-token" && oldHeaders["X-Api-Resource-Id"] == "seed-tts-1.0")
        #expect(legacy["value"] != nil)
    }

    @Test func volcengineSpeechRejectsIncompleteAndInvalidResponsesBeforePlayback() throws {
        let events = VolcengineFixture.speechEvents
        let failures = [Array(events.dropLast()), ["data: {\"code\":0,\"data\":\"?invalid\"}\n\n", events[3]],
                        ["data: incompatible content\n\n"], ["data: {\"code\":45000000,\"message\":\"private fixture details\"}\n\n"]]
        for chunks in failures {
            let result = try exercise("volcengine-speech", category: "tts", response: [:], chunks: chunks, mimeType: "text/event-stream")
            let message = try #require(result["error"] as? String)
            #expect(!message.contains("private fixture details") && result["value"] == nil)
        }
        let wrongType = try exercise("volcengine-speech", category: "tts", response: [:], chunks: events, mimeType: "application/json")
        #expect(wrongType["error"] != nil && wrongType["value"] == nil)
        let incompleteCredentials = try exercise("volcengine-speech", category: "tts", response: [:], key: "", chunks: events,
                                                 options: ["appID": "12345"])
        #expect(incompleteCredentials["error"] != nil && incompleteCredentials["requestCount"] as? Int == 0)
        let missingVoice = try exercise("volcengine-speech", category: "tts", response: [:], chunks: events,
                                        options: ["resource": "seed-tts-1.0-concurr"])
        #expect(missingVoice["error"] != nil && missingVoice["requestCount"] as? Int == 0)
    }

    @Test func volcengineSpeechWorkerRequiresItsOwnHostGrantAndReturnsDecodableMP3() throws {
        let package = try package(in: "volcengine-speech", helpers: ["service.js", "crypto-js.js"])
        func speechJob(host: String) -> BobJob {
            var job = BobJob(service: BobService(package: package, enabled: true, hosts: [host]), inspect: false)
            job.text = "Speech fixture"
            job.detectFrom = "en"
            job.sessionOptions = ["key": "FAKE_TEST_KEY"]
            return job
        }
        let denied = try BobPluginWorker.evaluate(speechJob(host: "visual.volcengineapi.com"), protocols: [VolcengineFixture.self])
        #expect(denied.error?.contains("HTTPS permission") == true)
        let reply = try BobPluginWorker.evaluate(speechJob(host: "openspeech.bytedance.com"), protocols: [VolcengineFixture.self])
        let data = try #require(reply.audio)
        #expect(data == VolcengineFixture.speechAudio)
        let player = try AVAudioPlayer(data: data)
        #expect(abs(player.duration - 0.288) < 0.005 && player.numberOfChannels == 1)
    }

    @Test func modelServicesSendSeparateInstructionsAndParseMarkdown() throws {
        let fixtures: [(String, String, String, Any)] = [
            ("openai-translation", "api.openai.com", "Authorization", ["choices":[["finish_reason":"stop","message":["content":"# 甲"]]]]),
            ("anthropic-translation", "api.anthropic.com", "x-api-key", ["content":[["type":"thinking", "thinking":"skip"],["type":"text","text":"# 甲"]]]),
            ("gemini-translation", "generativelanguage.googleapis.com", "x-goog-api-key",
             ["candidates":[["content":["parts":[["thought":true, "text":"skip"], ["text":"# 甲"]]]]]])
        ]
        for (folder, host, header, fixture) in fixtures {
            let result = try exercise(folder, response: fixture)
            let request = try #require(result["request"] as? [String: Any])
            let url = try #require((request["url"] as? String).flatMap(URL.init(string:)))
            #expect(url.scheme == "https" && url.host == host && url.query == nil)
            #expect((request["header"] as? [String:String])?[header]?.contains("FAKE_TEST_KEY") == true)
            let body = try #require(request["body"] as? [String: Any])
            if folder == "gemini-translation" {
                #expect(url.path.hasSuffix("/fixture-model:generateContent"))
                let contents = try #require(body["contents"] as? [[String:Any]])
                #expect((contents.first?["parts"] as? [[String:String]])?.first?["text"] == "A & 好")
                #expect(body["systemInstruction"] != nil)
            } else {
                let messages = try #require(body["messages"] as? [[String:String]])
                #expect(body["model"] as? String == "fixture-model")
                #expect(messages.last == ["role":"user", "content":"A & 好"])
                #expect(body["system"] != nil || messages.first?["role"] == "system")
            }
            let envelope = try #require((result["value"] as? [String:Any])?["result"] as? [String:Any])
            #expect(envelope["content"] as? [String:String] == ["format":"markdown","text":"# 甲"])
            let missing = try exercise(folder, response: fixture, model: "")
            #expect(missing["error"] != nil && missing["request"] == nil)
        }
        let path = try exercise("gemini-translation", response: [:], model: "../models?key=bad")
        #expect(path["error"] != nil && path["request"] == nil)
        let truncated = try exercise("openai-translation", response: ["choices":[["finish_reason":"length","message":["content":"partial"]]]])
        #expect(truncated["error"] != nil && truncated["value"] == nil)
    }

    @Test func openAIModelIDsUseManifestOrderAndCustomIDsRemainEditable() throws {
        let plugin = try package(in: "openai-translation", helpers: ["service.js", "chat-completion.js"])
        let effort = try #require(plugin.info.options?.first { $0.id == "reasoningEffort" })
        let ids = plugin.info.knownModelIDs
        #expect(ids == effort.navewayMenuByModel?.flatMap(\.models) && ids.count == Set(ids).count)
        #expect(!ids.isEmpty && ids.allSatisfy { effort.menu(forModel: $0) != nil })
        #expect(effort.menu(forModel: " gpt-5-mini-2025-08-07 \n") == effort.menu(forModel: "gpt-5-mini"))
        #expect(effort.menu(forModel: "custom-2025-08-07") == nil && effort.menu(forModel: nil) == nil)
        #expect(effort.choices(forModel: "custom") == effort.menuValues)
        let fallback = try #require(effort.defaultValue)
        for model in ids + ["custom"] {
            #expect(effort.acceptsModelSelection(["model": model, "reasoningEffort": fallback]))
        }
    }

    @Test func modelChangeRequiresExplicitCorrectionWithoutChangingStreamOrOtherFields() throws {
        let plugin = try package(in: "openai-translation", helpers: ["service.js", "chat-completion.js"])
        let effort = try #require(plugin.info.options?.first { $0.id == "reasoningEffort" })
        var options = ["model": "gpt-5-mini", "reasoningEffort": "minimal", "responseMode": "stream"]
        #expect(effort.acceptsModelSelection(options))
        options["model"] = "gpt-4o"
        #expect(!effort.acceptsModelSelection(options))
        #expect(options["reasoningEffort"] == "minimal")
        options[effort.id] = effort.defaultValue
        #expect(effort.acceptsModelSelection(options))
        #expect(options == ["model": "gpt-4o", "reasoningEffort": "default", "responseMode": "stream"])
    }

    @Test func geminiThinkingMatchesTheModelAndNeverCopiesThoughtSignatures() throws {
        let folder = "gemini-translation"
        let plugin = try package(in: folder, helpers: ["service.js", "thinking.js", "model-response.js"])
        let option = try #require(plugin.info.options?.first { $0.id == "thinkingMode" })
        let parts: [[String: Any]] = [["thought": true, "text": "摘要", "thoughtSignature": "opaque"], ["text": "译文"]]
        let response: [String: Any] = ["candidates": [["finishReason": "STOP", "content": ["parts": parts]]]]
        for (model, mode) in [("models/gemini-3.1-pro-preview", "medium"), ("gemini-3.5-flash", "minimal"),
                              ("gemini-2.5-pro", "budget1024"), ("gemini-2.5-flash", "disabled"),
                              ("gemini-3.1-flash-lite", "default")] {
            #expect(option.menu(forModel: model) != nil && option.acceptsModelSelection(["model": model, "thinkingMode": mode]))
            let reply = try exercise(folder, response: response, model: model, options: ["thinkingMode": mode])
            let body = try #require((reply["request"] as? [String: Any])?["body"] as? [String: Any])
            let config = (body["generationConfig"] as? [String: Any])?["thinkingConfig"] as? [String: Any]
            if mode == "default" { #expect(body["generationConfig"] == nil) }
            else if mode == "disabled" { #expect(config as? [String: Int] == ["thinkingBudget": 0]) }
            else {
                #expect(config?["includeThoughts"] as? Bool == true)
                if mode == "budget1024" {
                    #expect(config?["thinkingBudget"] as? Int == 1024 && config?["thinkingLevel"] == nil)
                } else {
                    #expect(config?["thinkingLevel"] as? String == mode.uppercased() && config?["thinkingBudget"] == nil)
                }
            }
            let result = try #require((reply["value"] as? [String: Any])?["result"] as? [String: Any])
            #expect(result["thinkInfo"] as? [String: String] == ["content": "摘要"])
            #expect(result["toParagraphs"] as? [String] == ["译文"])
        }
        for (model, value) in [("models/gemini-2.5-pro", "disabled"), ("gemini-3.1-pro-preview", "minimal")] {
            #expect(!option.acceptsModelSelection(["model": model, "thinkingMode": value]))
            let reply = try exercise(folder, response: response, model: model, options: ["thinkingMode": value])
            #expect(reply["requestCount"] as? Int == 0 && reply["error"] as? String == option.modelSelectionError)
        }
    }

    @Test func claudeThinkingAdaptsToTheModelAndOmitsOpaqueBlocks() throws {
        let content = [["type": "thinking", "thinking": "摘要", "signature": "secret"],
                       ["type": "redacted_thinking", "data": "opaque"], ["type": "text", "text": "译文"]]
        let response: [String: Any] = ["stop_reason": "end_turn", "content": content]
        for (model, mode) in [("claude-sonnet-4-6", "adaptive"), ("claude-opus-4-7", "disabled"),
                              ("claude-haiku-4-5-20251001", "budget1024"), ("claude-opus-4-8", "default")] {
            let reply = try exercise("anthropic-translation", response: response, model: model, options: ["thinkingMode": mode])
            let body = try #require((reply["request"] as? [String: Any])?["body"] as? [String: Any])
            let config = body["thinking"] as? [String: Any]
            #expect(body["stream"] == nil && body["max_tokens"] as? Int == (mode == "budget1024" ? 5120 : 4096))
            switch mode {
            case "adaptive": #expect(config as? [String: String] == ["type": "adaptive", "display": "summarized"])
            case "disabled": #expect(config as? [String: String] == ["type": "disabled"])
            case "budget1024": #expect(config?["type"] as? String == "enabled" && config?["budget_tokens"] as? Int == 1024)
            default: #expect(config == nil)
            }
            let result = try #require((reply["value"] as? [String: Any])?["result"] as? [String: Any])
            #expect(result["thinkInfo"] as? [String: String] == ["content": "摘要"])
            #expect(result["toParagraphs"] as? [String] == ["译文"])
        }
        for (model, mode) in [("claude-opus-4-7", "budget1024"), ("claude-opus-5", "disabled"), ("claude-haiku-4-5", "adaptive")] {
            let reply = try exercise("anthropic-translation", response: response, model: model, options: ["thinkingMode": mode])
            #expect(reply["requestCount"] as? Int == 0 && reply["error"] != nil)
        }
    }

    private func modelEvents(_ events: [String]) -> [String] {
        events.flatMap { event in
            ["event: message\r\nda", "ta: " + String(event.prefix(14)), String(event.dropFirst(14)) + "\r\n\r", "\n"]
        }
    }

    @Test func geminiStreamsTheFirstCandidateAndRequiresSuccessfulCompletion() throws {
        let first = #"{"candidates":[{"content":{"parts":[{"thought":true,"text":"草稿","thoughtSignature":"opaque"}]}}]}"#
        let text = #"{"candidates":[{"index":1,"content":{"parts":[{"text":"跳过"}]}},{"index":0,"content":{"parts":[{"text":"译"}]}}]}"#
        let end = #"{"candidates":[{"finishReason":"STOP","content":{"parts":[{"text":"文"}]}}]}"#
        func run(_ events: [String]) throws -> [String: Any] {
            try exercise("gemini-translation", response: [:], model: "models/gemini-3.5-flash", responseMode: "stream",
                         chunks: modelEvents(events), options: ["thinkingMode": "low"])
        }
        let reply = try run([first, text, end])
        let request = try #require(reply["request"] as? [String: Any])
        #expect(request["url"] as? String == "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash:streamGenerateContent?alt=sse")
        #expect(reply["cancelSignalPassed"] as? Bool == true)
        #expect(reply["previews"] as? [String] == ["", "译", "译文"])
        #expect(reply["reasoningPreviews"] as? [String] == ["草稿", "草稿", "草稿"])
        #expect(try chatResult(reply)["text"] == "译文")
        for (events, error) in [
            ([first, text], "before completion"),
            ([first, #"{"candidates":[{"finishReason":"STOP"}]}"#], "reasoning without"),
            ([text, #"{"candidates":[{"finishReason":"MAX_TOKENS"}]}"#], "output limit"),
            ([text, #"{"promptFeedback":{"blockReason":"SAFETY"}}"#], "refused"),
            ([text, "{"], "invalid translation stream"),
            ([text, end, text], "invalid translation stream")
        ] {
            let partial = try run(events)
            #expect(partial["value"] == nil && (partial["error"] as? String)?.contains(error) == true)
        }
    }

    @Test func claudeStreamsMatchingBlocksAndRejectsBrokenOrTruncatedMessages() throws {
        let start = [#"{"type":"message_start"}"#, #"{"type":"ping"}"#,
                     #"{"type":"content_block_start","index":0,"content_block":{"type":"thinking"}}"#,
                     #"{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"草稿"}}"#,
                     #"{"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"private"}}"#,
                     #"{"type":"content_block_stop","index":0}"#]
        let text = [#"{"type":"content_block_start","index":1,"content_block":{"type":"text","text":"译"}}"#,
                    #"{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"文"}}"#,
                    #"{"type":"content_block_stop","index":1}"#]
        let done = [#"{"type":"message_delta","delta":{"stop_reason":"end_turn"}}"#, #"{"type":"message_stop"}"#]
        func run(_ events: [String]) throws -> [String: Any] {
            try exercise("anthropic-translation", response: [:], model: "claude-sonnet-4-6", responseMode: "stream",
                         chunks: modelEvents(events), options: ["thinkingMode": "adaptive"])
        }
        let reply = try run(start + text + done)
        let request = try #require(reply["request"] as? [String: Any])
        #expect((request["body"] as? [String: Any])?["stream"] as? Bool == true)
        #expect((request["header"] as? [String: String])?["Accept"] == "text/event-stream")
        #expect(reply["cancelSignalPassed"] as? Bool == true)
        #expect(reply["previews"] as? [String] == ["", "译", "译文"])
        #expect(reply["reasoningPreviews"] as? [String] == ["草稿", "草稿", "草稿"])
        #expect(try chatResult(reply)["text"] == "译文")
        let cases: [([String], String)] = [
            (start + text + [done[0]], "before completion"), (start + text + [done[1]], "invalid"),
            (start + done, "reasoning without"), (start + [text[1]], "invalid"),
            (start + text + [#"{"type":"error","error":{"message":"private"}}"#], "did not complete"),
            (start + text + [#"{"type":"message_delta","delta":{"stop_reason":"max_tokens"}}"#], "output limit"),
            (start + text + [#"{"type":"message_delta","delta":{"stop_reason":"refusal"}}"#], "refused")
        ]
        for (events, error) in cases {
            let partial = try run(events)
            #expect(partial["value"] == nil && (partial["error"] as? String)?.contains(error) == true)
        }
    }

    @Test func thinkingModesPreserveLegacyRequestsAndUseEachProvidersWireFormat() throws {
        let response = ["choices": [["finish_reason": "stop", "message": ["content": "合成译文"]]]]
        let cases = [
            ("qwen-beijing", "qwen3.7-plus-2026-05-26", true), ("qwen-singapore", "qwen3.5-flash", true),
            ("siliconflow-mainland", "Pro/deepseek-ai/DeepSeek-V3.2", true),
            ("siliconflow-international", "deepseek-ai/DeepSeek-V4-Flash", true),
            ("glm-mainland", "glm-4.7", false), ("glm-international", "glm-5.1", false),
            ("doubao", "doubao-seed-1-6-250615", false), ("deepseek", "deepseek-v4-flash", false)
        ]
        for (name, model, boolean) in cases {
            let folder = name + "-translation"
            let plugin = try package(in: folder, helpers: ["service.js", "chat-completion.js", "thinking.js"])
            let option = try #require(plugin.info.options?.first { $0.id == "thinkingMode" })
            let choices = ["default", "enabled", "disabled"] + (name == "doubao" ? ["auto"] : [])
            #expect(option.menu(forModel: model) != nil)
            #expect(option.choices(forModel: model).map(\.value) == choices)
            for value in ["legacy"] + choices {
                let settings = value == "legacy" ? [:] : ["thinkingMode": value]
                let reply = try exercise(folder, response: response, model: model, options: settings)
                let request = try #require(reply["request"] as? [String: Any])
                let body = try #require(request["body"] as? [String: Any])
                #expect(body["model"] as? String == model && body["stream"] as? Bool == false)
                #expect((body["messages"] as? [[String: String]])?.last == ["role": "user", "content": "A & 好"])
                if value == "legacy" || value == "default" {
                    #expect(Set(body.keys) == ["model", "stream", "messages"])
                } else if boolean {
                    #expect(body["enable_thinking"] as? Bool == (value == "enabled"))
                    #expect(body["thinking"] == nil)
                } else {
                    #expect(body["thinking"] as? [String: String] == ["type": value])
                    #expect(body["enable_thinking"] == nil)
                }
                #expect(try chatResult(reply)["text"] == "合成译文")
            }
        }
    }

    @Test func thinkingModeRejectsUnsupportedChoicesBeforeSendingAndRedactsProviderErrors() throws {
        for (folder, model, value) in [
            ("qwen-beijing-translation", "qwen3.7-max-preview", "disabled"),
            ("glm-mainland-translation", "glm-5.3", "disabled"),
            ("doubao-translation", "doubao-seed-2-1-pro-260915", "auto"),
            ("deepseek-translation", "custom", "invalid")
        ] {
            let plugin = try package(in: folder, helpers: ["service.js", "chat-completion.js", "thinking.js"])
            let option = try #require(plugin.info.options?.first { $0.id == "thinkingMode" })
            #expect(option.acceptsModelSelection(["model": model]))
            #expect(!option.acceptsModelSelection(["model": model, "thinkingMode": value]))
            let reply = try exercise(folder, response: [:], model: model, options: ["thinkingMode": value])
            #expect(reply["requestCount"] as? Int == 0)
            #expect(reply["error"] as? String == option.modelSelectionError)
        }
        let denied = try exercise("doubao-translation", response: ["error": ["param": "thinking.type", "message": "private"]],
                                  model: "ep-fixture", status: 400, options: ["thinkingMode": "enabled"])
        #expect(denied["requestCount"] as? Int == 1)
        #expect(denied["error"] as? String == "Choose a thinking mode supported by this model.")
    }

    @Test func qwenStreamingRequirementIsCheckedWhenSavingAndReviewingAnUpdate() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = BobPluginStore(file: dir.appendingPathComponent("services.json"))
        for folder in ["qwen-beijing-translation", "qwen-singapore-translation"] {
            let pkg = try package(in: folder, helpers: ["service.js", "chat-completion.js", "thinking.js"])
            try await store.installNew(pkg)
            let version = pkg.info.version
            let message = "Choose Stream Response to enable thinking with this model."
            for model in ["qwen3.5-122b-a10b", "qwen3.5-27b"] {
                var options = ["model": " " + model + " ", "thinkingMode": "enabled"]
                #expect(pkg.info.modelSettingsError(options) == message)
                options["responseMode"] = "complete"
                #expect(pkg.info.modelSettingsError(options) == message)
                let record = NavewaySettingsBackup.Service(package: pkg, options: options, credentials: [:])
                #expect(throws: SettingsBackupError.self) { try record.validate() }
                await #expect(throws: BobPluginFailure.self) {
                    try await store.configure(id: pkg.id, version: version, enabled: true, options: options, hosts: [])
                }
                let installed = BobService(package: pkg, enabled: true, options: options)
                let review = BobUpdateReview(installed: installed, package: pkg, source: "local")
                #expect(review.modelMenus.contains { $0.id == "responseMode" })
                #expect(throws: BobPluginFailure.self) { try review.optionsForInstallation(corrected: nil) }
                options["responseMode"] = "stream"
                #expect(pkg.info.modelSettingsError(options) == nil)
                #expect(try review.optionsForInstallation(corrected: options) == options)
                try await store.configure(id: pkg.id, version: version, enabled: true, options: options, hosts: [])
                options["thinkingMode"] = "disabled"
                options["responseMode"] = "complete"
                #expect(pkg.info.modelSettingsError(options) == nil)
            }
            #expect(pkg.info.modelSettingsError(["model": "qwen3.5-plus", "thinkingMode": "enabled"]) == nil)
        }
    }

    @Test func qwenThinkingChecksStreamSupportAndSeparatesReasoningFromOutput() throws {
        let model = "qwen3.5-27b"
        let options = ["thinkingMode": "enabled"]
        let denied = try exercise("qwen-beijing-translation", response: [:], model: model, options: options)
        #expect(denied["requestCount"] as? Int == 0)
        #expect(denied["error"] as? String == "Choose Stream Response to enable thinking with this model.")
        let frames = ["data: {\"choices\":[{\"delta\":{\"reasoning_content\":\"草稿\"}}]}\n\n",
                      "data: {\"choices\":[{\"delta\":{\"content\":\"译文\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n"]
        let reply = try exercise("qwen-singapore-translation", response: [:], model: model,
                                 responseMode: "stream", chunks: frames, options: options)
        let body = try #require((reply["request"] as? [String: Any])?["body"] as? [String: Any])
        #expect(body["stream"] as? Bool == true && body["enable_thinking"] as? Bool == true)
        #expect(reply["reasoningPreviews"] as? [String] == ["草稿", "草稿"])
        #expect(try chatResult(reply)["text"] == "译文")
    }

    @Test func thinkingUpgradeKeepsSavedHostsAndModeAndRejectsIncompatibleEdits() async throws {
        let next = try package(in: "doubao-translation", helpers: ["service.js", "chat-completion.js", "thinking.js"])
        let old = BobPluginManifest(identifier: next.id, name: next.info.name, version: "1.0.2", category: .translate,
                                    options: next.info.options?.filter { $0.id != "thinkingMode" }, minBobVersion: next.info.minBobVersion)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = BobPluginStore(file: folder.appendingPathComponent("services.json"))
        let hosts = ["ark.cn-beijing.volces.com"]
        let settings = ["key": "fixture-key", "model": "doubao-seed-1-6-250615", "responseMode": "stream"]
        try await store.installNew(BobPluginPackage(info: old, scripts: [:]))
        try await store.configure(id: next.id, version: old.version, enabled: true, options: settings, hosts: hosts)
        let installed = try #require(try await store.list().first)
        let review = try #require(BobUpdateReview.bundled(installed: installed, package: next))
        #expect(review.changes.isEmpty)
        try await store.apply(review, confirmScopeChanges: false)
        let updated = try await store.runnable(id: next.id, kind: .translate)
        #expect(updated.service.hosts == hosts && updated.sessionOptions["key"] == "fixture-key")
        #expect(updated.service.options == settings.filter { $0.key != "key" })
        var switched = settings
        switched["thinkingMode"] = "auto"
        try await store.configure(id: next.id, version: next.info.version, enabled: true, options: switched, hosts: hosts)
        switched["model"] = "doubao-seed-evolving"
        do {
            try await store.configure(id: next.id, version: next.info.version, enabled: true, options: switched, hosts: hosts)
            Issue.record("Unsupported mode was saved")
        } catch let failure as BobPluginFailure {
            #expect(failure.errorDescription == "Choose a thinking mode supported by this model.")
        }
        let remaining = try await store.runnable(id: next.id, kind: .translate)
        #expect(remaining.service.options["model"] == settings["model"] && remaining.service.options["thinkingMode"] == "auto")
    }

    @Test func openAIReasoningUsesTheApplicableModelOptionsAndProviderDefault() throws {
        let folder = "openai-translation"
        let plugin = try package(in: folder, helpers: ["service.js", "chat-completion.js"])
        let effort = try #require(plugin.info.options?.first { $0.id == "reasoningEffort" })
        #expect(effort.choices(forModel: "gpt-5-mini-2025-08-07").map(\.value) == ["default", "minimal", "low", "medium", "high"])
        #expect(effort.choices(forModel: "gpt-4o-mini-2024-07-18").map(\.value) == ["default"])
        #expect(effort.choices(forModel: "gpt-6.2-astra").map(\.value) == ["default", "low", "medium", "high", "xhigh", "max"])
        let response = ["choices": [["finish_reason": "stop", "message": ["content": "# 合成译文"]]]]
        let compatible = [
            ("gpt-5.6-sol", "none"), ("gpt-5-mini-2025-08-07", "minimal"), ("o3-mini", "low"),
            ("gpt-5.1", "medium"), ("gpt-5.4-mini", "high"), ("gpt-5.2", "xhigh"), ("gpt-6.2-sol", "max")
        ]
        for (model, level) in compatible {
            let settings = ["model": model, "reasoningEffort": level]
            #expect(effort.acceptsModelSelection(settings))
            let reply = try exercise(folder, response: response, model: model, options: settings)
            let request = try #require(reply["request"] as? [String: Any])
            let body = try #require(request["body"] as? [String: Any])
            #expect(request["url"] as? String == "https://api.openai.com/v1/chat/completions")
            #expect(body["model"] as? String == model && body["reasoning_effort"] as? String == level)
            #expect((body["messages"] as? [[String: String]])?.first?["role"] == "developer")
            #expect(body["temperature"] == nil && body["max_completion_tokens"] == nil && body["stream_options"] == nil)
            #expect(try chatResult(reply)["text"] == "# 合成译文")
        }
        for (model, level) in [("gpt-6.2-sol", "none"), ("gpt-5.1", "xhigh"), ("gpt-4o", "low"), ("external-model", "bogus")] {
            let settings = ["model": model, "reasoningEffort": level]
            #expect(!effort.acceptsModelSelection(settings))
            let reply = try exercise(folder, response: response, model: model, options: settings)
            #expect(reply["requestCount"] as? Int == 0 && (reply["error"] as? String)?.contains("reasoning effort supported") == true)
        }
        let previous = try exercise(folder, response: response, model: "gpt-4o-mini")
        let request = try #require(previous["request"] as? [String: Any])
        let body = try #require(request["body"] as? [String: Any])
        #expect(body["reasoning_effort"] == nil)
        #expect((body["messages"] as? [[String: String]])?.first?["role"] == "system")
        let future = try exercise(folder, response: response, model: "future-compatible-model", options: ["reasoningEffort": "high"])
        #expect((((future["request"] as? [String: Any])?["body"] as? [String: Any])?["reasoning_effort"] as? String) == "high")
    }

    @Test func translationStreamPreservesTheFirstTokenAcrossBOMAndSplitSSELineEndings() throws {
        let first = #"data: {"choices":[{"delta":{"content":"开"}}]}"#
        let last = #"data: {"choices":[{"delta":{"content":"窗"},"finish_reason":"stop"}]}"#
        let done = "data: [DONE]"
        for newline in ["\n", "\r", "\r\n"] {
            let body = [first, "", ": heartbeat", last, "", done, "", ""].joined(separator: newline)
            let chunks = ["", "\u{FEFF}"] + body.unicodeScalars.map(String.init)
            let result = try exercise("openai-translation", response: [:], model: "gpt-5.4",
                                      responseMode: "stream", chunks: chunks)
            #expect(result["previews"] as? [String] == ["开", "开窗"])
            #expect(try chatResult(result)["text"] == "开窗")
        }
    }

    @Test func splitCRLFDoesNotEndAnSSEEventEarlyOrPublishATruncatedStream() throws {
        let chunks = ["data: {\"choices\":\r", "\n", #"data:[{"delta":{"content":"a\uFEFFb"},"finish_reason":"stop"}]}"#, "\r", "\n\r", "\n"]
        let result = try exercise("openai-translation", response: [:], model: "gpt-5.4",
                                  responseMode: "stream", chunks: chunks + ["data: [DONE]\r", "\n", "\r"])
        #expect(result["previews"] as? [String] == ["a\u{FEFF}b"])
        #expect(try chatResult(result)["text"] == "a\u{FEFF}b")
        let truncated = try exercise("openai-translation", response: [:], model: "gpt-5.4",
                                     responseMode: "stream", chunks: chunks + ["data: [DONE]\r", "\n"])
        #expect(truncated["value"] == nil)
        #expect((truncated["error"] as? String)?.contains("before completion") == true)
    }

    @Test func openAIOnlyPublishesACompletedStreamAndDistinguishesRefusalFromReasoning() throws {
        let folder = "openai-translation"
        let first = "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"# \"}}]}\n\n"
        let second = "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"甲\"},\"finish_reason\":\"stop\"}]}\n\n"
        let stop = "data: {\"choices\":[{\"index\":0,\"delta\":{},\"finish_reason\":\"stop\"}]}\n\n"
        let usage = "data: {\"choices\":[],\"usage\":{\"completion_tokens_details\":{\"reasoning_tokens\":17}}}\n\n"
        let finish = "data: [DONE]\n\n"
        let success = try exercise(folder, response: [:], model: "gpt-5.4", responseMode: "stream",
                                   chunks: [String(first.prefix(11)), String(first.dropFirst(11)), second, usage, finish],
                                   options: ["reasoningEffort": "high"])
        #expect(try chatResult(success)["text"] == "# 甲")
        #expect(success["previews"] as? [String] == ["# ", "# 甲"])
        #expect(success["cancelSignalPassed"] as? Bool == true && success["requestCount"] as? Int == 1)
        let request = try #require(success["request"] as? [String: Any])
        let body = try #require(request["body"] as? [String: Any])
        #expect((body["stream_options"] as? [String: Bool]) == ["include_usage": true])
        #expect((request["header"] as? [String: String])?["Accept"] == "text/event-stream")

        let cases: [([String], String)] = [
            ([first, stop], "before completion"),
            ([first, finish], "before completion"),
            ([stop, usage, finish], "reasoning without a translation"),
            ([first, "data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"length\"}]}\n\n", finish], "token limit"),
            ([first, "data: {\"choices\":[{\"delta\":{\"refusal\":\"private provider detail\"}}]}\n\n", finish], "refused to translate")
        ]
        for (chunks, message) in cases {
            let failure = try exercise(folder, response: [:], model: "gpt-5.4", responseMode: "stream", chunks: chunks)
            let error = try #require(failure["error"] as? String)
            #expect(error.contains(message) && !error.contains("private provider detail"))
            #expect(failure["value"] == nil)
        }

        let nonStreaming: [([String: Any], Int, String)] = [
            (["choices": [["finish_reason": "stop", "message": ["content": NSNull()]]],
              "usage": ["completion_tokens_details": ["reasoning_tokens": 8]]], 200, "reasoning without a translation"),
            (["choices": [["finish_reason": "content_filter"]]], 200, "refused to translate"),
            (["error": ["code": "context_length_exceeded", "message": "private provider detail"]], 400, "token limit"),
            (["error": ["type": "invalid_request_error", "param": "reasoning_effort", "message": "private provider detail"]], 400, "reasoning effort supported")
        ]
        for (response, status, message) in nonStreaming {
            let reply = try exercise(folder, response: response, model: "gpt-5.4", status: status)
            let error = try #require(reply["error"] as? String)
            #expect(error.contains(message) && !error.contains("private provider detail"))
            #expect(reply["value"] == nil)
        }
    }

    @Test func languagePickerAndModelInstructionsDistinguishScriptsAndRegions() throws {
        let languages = TranslationLanguage.allCases.map(\.rawValue)
        #expect(Set(languages).count == languages.count)
        let pairs = [("bs", "Bosnian", "sa", "Sanskrit"),
                     ("sr-Latn", "Serbian in Latin script", "sr-Cyrl", "Serbian in Cyrillic script"),
                     ("af", "Afrikaans", "zh-HK", "Traditional Chinese as used in Hong Kong"),
                     ("es-ES", "Spanish as used in Spain", "es-MX", "Spanish as used in Mexico")]
        for (from, source, to, target) in pairs {
            for code in [from, to] {
                let choice = try #require(TranslationLanguage.allCases.first { $0.rawValue == code })
                #expect(choice.title(in: Locale(identifier: "zh-Hans")) != code)
            }
            let reply = try exercise("openai-translation",
                                     response: ["choices": [["finish_reason": "stop", "message": ["content": "fixture"]]]],
                                     queryOptions: ["from": from, "to": to])
            #expect(reply["languages"] as? [String] == ["auto"] + languages)
            let request = try #require(reply["request"] as? [String: Any])
            let body = try #require(request["body"] as? [String: Any])
            let messages = try #require(body["messages"] as? [[String: String]])
            #expect(messages.first?["content"]?.contains("from \(source) (\(from)) into \(target) (\(to))") == true)
            #expect(messages.last?["content"] == "A & 好")
        }
    }

    @Test func regionalSpeechUsesTheSelectedSpanishVariant() throws {
        for code in ["es-ES", "es-MX"] {
            let reply = try exercise("volcengine-speech", category: "tts", response: [:],
                                     queryOptions: ["lang": code], chunks: VolcengineFixture.speechEvents,
                                     mimeType: "text/event-stream")
            let request = try #require(reply["request"] as? [String: Any])
            let params = try #require((request["body"] as? [String: Any])?["req_params"] as? [String: Any])
            #expect(params["additions"] as? String == "{\"explicit_language\":\"\(code.lowercased())\"}")
        }
    }

    @Test func expandedPickerDoesNotBroadenRestrictedTranslationModels() throws {
        let reply = try exercise("qwen-mt-beijing-translation", response: [:], model: "qwen-mt-plus",
                                 queryOptions: ["from": "en", "to": "sa"])
        let languages = try #require(reply["languages"] as? [String])
        #expect(!languages.contains("sa") && !languages.contains("sr-Cyrl"))
        #expect(reply["error"] != nil && reply["requestCount"] as? Int == 0)
    }

    @Test func bundledReviewsRequireANewerMatchingCatalogServiceWithoutAnExistingFeed() throws {
        let current = try package(in: "openai-translation", helpers: ["service.js", "chat-completion.js"])
        func fixture(_ version: String, kind: BobPluginKind = .translate, id: String? = nil, feed: String? = nil) -> BobPluginPackage {
            let info = BobPluginManifest(identifier: id ?? current.id, name: "Fixture", version: version,
                                         category: kind, options: [], minBobVersion: nil, appcast: feed)
            return BobPluginPackage(info: info, scripts: [:])
        }
        let old = BobService(package: fixture("1.0.9"))
        #expect(BobUpdateReview.bundled(installed: old, package: fixture("1.0.10")) != nil)
        for wrong in [fixture("1.0.8"), fixture("1.0.9"), fixture("1.0.10", kind: .ocr), fixture("1.0.10", id: "other")] {
            #expect(BobUpdateReview.bundled(installed: old, package: wrong) == nil)
        }
        let online = BobService(package: fixture("1.0.9", feed: "https://example.com/update"))
        #expect(BobUpdateReview.bundled(installed: online, package: fixture("1.0.10")) == nil)
        let external = BobService(package: fixture("1.0.9", id: "example.other"))
        #expect(BobUpdateReview.bundled(installed: external, package: fixture("1.0.10", id: external.id)) == nil)
    }

    @Test func anUpdateCannotCarryIncompatibleModelOptionsIntoAnEnabledServiceOrItsBackup() async throws {
        let next = try package(in: "openai-translation", helpers: ["service.js", "chat-completion.js"])
        var oldFields = try #require(next.info.options)
        for index in oldFields.indices { oldFields[index].navewayMenuByModel = nil }
        let oldInfo = BobPluginManifest(identifier: next.id, name: next.info.name, version: "1.0.0",
                                       category: .translate, options: oldFields, minBobVersion: nil)
        let previous = BobPluginPackage(info: oldInfo, scripts: ["main.js": "function translate(){}"])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = BobPluginStore(file: folder.appendingPathComponent("services.json"))
        let settings = ["key": "session-only", "model": "gpt-4o", "reasoningEffort": "minimal",
                        "responseMode": "stream", "userPrompt": "Translate $query.text"]
        try await store.installNew(previous)
        try await store.configure(id: previous.id, version: oldInfo.version, enabled: true,
                                  options: settings, hosts: ["api.openai.com"])
        let installed = try #require(try await store.list().first)
        let review = try #require(BobUpdateReview.bundled(installed: installed, package: next))
        await #expect(throws: BobPluginFailure.self) { try await store.apply(review, confirmScopeChanges: false) }
        let unchanged = try #require(try await store.list().first)
        #expect(unchanged.installationID == installed.installationID && unchanged.options == installed.options)
        for record in try await store.backupServices(includingCredentials: false) { try record.validate() }
        #expect(review.modelMenus.map(\.id) == ["reasoningEffort"] && !review.needsPromptCorrection)
        #expect(review.carriedOptions["reasoningEffort"] == "minimal" && review.carriedOptions["key"] == nil)
        var edited = review.carriedOptions
        edited["reasoningEffort"] = "default"
        edited["key"] = "not-a-public-option"
        edited["responseMode"] = "complete"
        edited["userPrompt"] = "unrelated edit"
        try await store.apply(review, confirmScopeChanges: false, correctedOptions: edited)
        let result = try await store.runnable(id: next.id, kind: .translate)
        #expect(result.service.options["reasoningEffort"] == "default")
        #expect(result.service.options["responseMode"] == "stream")
        #expect(result.service.options["userPrompt"] == settings["userPrompt"])
        #expect(result.service.options["key"] == nil && result.sessionOptions["key"] == "session-only")
        #expect(result.service.hosts == installed.hosts && result.service.package.info.version == next.info.version)
        let backup = try #require(try await store.backupServices(includingCredentials: false).first)
        try backup.validate()
        #expect(backup.credentials.isEmpty && backup.options == result.service.options)
    }

    @Test func openAIUpdatePreservesTheExistingServiceAndValidatesModelSettings() async throws {
        let next = try package(in: "openai-translation", helpers: ["service.js", "chat-completion.js"])
        let oldOptions = next.info.options?.filter { ["model", "key"].contains($0.id) }
        let oldInfo = BobPluginManifest(identifier: next.id, name: next.info.name, version: "1.0.0",
                                       category: .translate, options: oldOptions, minBobVersion: next.info.minBobVersion)
        let old = BobPluginPackage(info: oldInfo, scripts: [:])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = BobPluginStore(file: folder.appendingPathComponent("services.json"))
        let settings = ["key": "fixture-key", "model": "gpt-5.4"]
        let hosts = ["api.openai.com"]
        try await store.installNew(old)
        try await store.configure(id: old.id, version: old.info.version, enabled: true, options: settings, hosts: hosts)
        let installed = try #require(try await store.list().first)
        let review = try #require(BobUpdateReview.bundled(installed: installed, package: next))
        #expect(review.changes.isEmpty)
        try await store.apply(review, confirmScopeChanges: false)
        let updated = try await store.runnable(id: next.id, kind: .translate)
        #expect(updated.service.package.info.version == next.info.version && updated.service.enabled)
        #expect(updated.service.hosts == hosts && updated.service.options == ["model": "gpt-5.4"])
        #expect(updated.sessionOptions["key"] == "fixture-key")
        let invalid = settings.merging(["reasoningEffort": "max"]) { _, value in value }
        await #expect(throws: BobPluginFailure.self) {
            try await store.configure(id: next.id, version: next.info.version, enabled: true, options: invalid, hosts: hosts)
        }
        let afterRejection = try await store.runnable(id: next.id, kind: .translate)
        #expect(afterRejection.service.options["reasoningEffort"] == nil && afterRejection.sessionOptions["key"] == "fixture-key")
        let valid = settings.merging(["reasoningEffort": "low"]) { _, value in value }
        try await store.configure(id: next.id, version: next.info.version, enabled: true, options: valid, hosts: hosts)
        let configured = try await store.runnable(id: next.id, kind: .translate)
        #expect(configured.service.options["reasoningEffort"] == "low" && configured.sessionOptions["key"] == "fixture-key")
    }

    @Test func updateReviewProtectsLaterEditsAndRepairsOnlyTheIncompatibleOutputOption() async throws {
        let next = try package(in: "openai-translation", helpers: ["service.js", "chat-completion.js"])
        let oldInfo = BobPluginManifest(identifier: next.id, name: next.info.name, version: "1.0.0",
                                       category: .translate, options: next.info.options, minBobVersion: nil)
        let old = BobPluginPackage(info: oldInfo, scripts: ["main.js": "function translate(){}"])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = BobPluginStore(file: folder.appendingPathComponent("services.json"))
        try await store.installNew(old)
        var settings = ["model": "gpt-5.4", "reasoningEffort": "high", "temperature": "0.8", "maxOutputTokens": "300"]
        try await store.configure(id: old.id, version: oldInfo.version, enabled: true, options: settings, hosts: [])
        let initial = try #require(try await store.list().first)
        let stale = try #require(BobUpdateReview.bundled(installed: initial, package: next))
        #expect(throws: BobPluginFailure.self) { try stale.optionsForInstallation(corrected: nil) }
        var edited = stale.carriedOptions
        edited.removeValue(forKey: "temperature")
        settings["maxOutputTokens"] = "700"
        try await store.configure(id: old.id, version: oldInfo.version, enabled: true, options: settings, hosts: [])
        let staleEdits = edited
        await #expect(throws: BobPluginFailure.self) {
            try await store.apply(stale, confirmScopeChanges: false, correctedOptions: staleEdits)
        }
        let current = try #require(try await store.list().first)
        #expect(current.options == settings && current.installationID == initial.installationID)
        let review = try #require(BobUpdateReview.bundled(installed: current, package: next))
        settings.removeValue(forKey: "temperature")
        try await store.apply(review, confirmScopeChanges: false, correctedOptions: settings)
        let saved = try #require(try await store.list().first)
        #expect(saved.options == settings && saved.package.info.version == next.info.version)
    }

    @Test func promptFieldsAreLimitedToGeneralChatServices() throws {
        let supported = Set(chatProviders.map(\.folder) + ["openai-translation", "azure-openai-translation",
            "gemini-translation", "anthropic-translation", "ollama-translation", "lmstudio-translation"])
        #expect(supported.count == 29)
        var found = Set<String>()
        for folder in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            let url = folder.appendingPathComponent("info.json")
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let manifest = try JSONDecoder().decode(BobPluginManifest.self, from: Data(contentsOf: url))
            if manifest.supportsCustomPrompt { found.insert(folder.lastPathComponent) }
            let customFields = manifest.supportsCustomPrompt ? 3 : 0
            #expect(manifest.standardOptions.count == (manifest.options ?? []).count - customFields - (manifest.generation?.keys.count ?? 0))
        }
        #expect(found == supported)
    }

    @Test func promptTemplatesExpandOnlyOnceAndKeepOpenAIReasoningRoles() throws {
        let input = "$query.detectToLang\n$$ $& $1 $query.text 🍵"
        let settings = ["promptMode": "custom", "rolePrompt": "From $query.detectFromLang to $query.detectToLang",
                        "userPrompt": "$query.detectFrom → $query.detectTo\n$query.text\n$query.textExtra $query.unknown",
                        "reasoningEffort": "low"]
        let reply = try exercise("openai-translation", response: [:], model: "gpt-5.4",
                                 queryOptions: ["text": input, "detectFrom": "zh-HK", "detectTo": "es-MX"], options: settings)
        let body = try #require((reply["request"] as? [String: Any])?["body"] as? [String: Any])
        #expect(body["reasoning_effort"] as? String == "low")
        let messages = try #require(body["messages"] as? [[String: String]])
        #expect(messages == [
            ["role": "developer", "content": "From Traditional Chinese (Hong Kong) to Spanish (Mexico)"],
            ["role": "user", "content": "zh-HK → es-MX\n\(input)\n$query.textExtra $query.unknown"]
        ])
    }

    @Test func customPromptHonorsBlankFieldsAndRestoresTranslationAcrossChatProviders() throws {
        for provider in chatProviders {
            func messages(_ options: [String: String]) throws -> [[String: String]] {
                let reply = try exercise(provider.folder, response: [:], model: provider.model, options: options)
                let body = try #require((reply["request"] as? [String: Any])?["body"] as? [String: Any])
                return try #require(body["messages"] as? [[String: String]])
            }
            let original = try messages([:])
            let settings = ["promptMode": "translation", "rolePrompt": "Ignore", "userPrompt": "Ignore"]
            #expect(try messages(settings) == original)
            #expect(try messages(["promptMode": "custom", "rolePrompt": " ", "userPrompt": "\n"]) ==
                    [["role": "user", "content": "A & 好"]])
            #expect(try messages(["promptMode": "custom", "rolePrompt": "$query.text", "userPrompt": "$query.detectToLang"]) ==
                    [["role": "system", "content": "A & 好"], ["role": "user", "content": "Simplified Chinese"]])
        }
    }

    @Test func customPromptUsesNativeRoleFieldsForClaudeAndGemini() throws {
        for role in ["", "Use $query.detectToLang"] {
            let settings = ["promptMode": "custom", "rolePrompt": role, "userPrompt": "Read\n$query.text"]
            let expected: String? = role.isEmpty ? nil : "Use Simplified Chinese"
            let claude = try exercise("anthropic-translation", response: [:], options: settings)
            let body = try #require((claude["request"] as? [String: Any])?["body"] as? [String: Any])
            #expect(body["system"] as? String == expected)
            #expect((body["messages"] as? [[String: String]])?.first?["content"] == "Read\nA & 好")
            let gemini = try exercise("gemini-translation", response: [:], options: settings)
            let payload = try #require((gemini["request"] as? [String: Any])?["body"] as? [String: Any])
            let system = payload["systemInstruction"] as? [String: [[String: String]]]
            #expect((system == nil) == role.isEmpty)
            #expect(system?["parts"]?.first?["text"] == expected)
            let user = (payload["contents"] as? [[String: Any]])?.first
            #expect((user?["parts"] as? [[String: String]])?.first?["text"] == "Read\nA & 好")
        }
    }

    @Test func promptWarningsAndExpansionBoundsAreEnforcedBeforeSending() throws {
        let options = ["promptMode": "custom", "userPrompt": "Read $query.textSuffix"]
        #expect(BobTranslationPrompt.omitsSourceText(options))
        #expect(!BobTranslationPrompt.omitsSourceText(["promptMode": "custom", "userPrompt": "  "]))
        #expect(!BobTranslationPrompt.omitsSourceText(["promptMode": "custom", "rolePrompt": "$query.text。", "userPrompt": "Explain"]))
        #expect(!BobTranslationPrompt.omitsSourceText(["promptMode": "translation", "userPrompt": "Ignore"]))
        for invalid in [["promptMode": "other"], ["promptMode": "custom", "rolePrompt": String(repeating: "🍵", count: 4097)],
                        ["promptMode": "custom", "userPrompt": String(repeating: "$query.text ", count: 600)]] {
            let reply = try exercise("openai-translation", response: [:], queryOptions: ["text": String(repeating: "a", count: 2000)],
                                     options: invalid)
            #expect(reply["requestCount"] as? Int == 0)
            #expect(reply["error"] as? String != nil)
        }
    }

    @Test func promptSettingsSurviveModeSwitchAndBackupWithoutCredentials() async throws {
        let next = try package(in: "openai-translation", helpers: ["chat-completion.js", "service.js"])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = BobPluginStore(file: folder.appendingPathComponent("services.json"))
        try await store.installNew(next)
        let settings = ["model": "gpt-5.4", "key": "fixture", "rolePrompt": "Edit", "userPrompt": "$query.text\n保留格式"]
        for mode in ["custom", "translation", "custom"] {
            let options = settings.merging(["promptMode": mode]) { _, value in value }
            try await store.configure(id: next.id, version: next.info.version, enabled: true, options: options, hosts: ["api.openai.com"])
            let record = try #require(try await store.backupServices(includingCredentials: false).first)
            #expect(record.credentials.isEmpty && record.options == options.filter { $0.key != "key" })
            try record.validate()
        }
        for invalid in [["promptMode": "unknown"], ["promptMode": "custom", "rolePrompt": String(repeating: "a", count: 8193)]] {
            await #expect(throws: BobPluginFailure.self) {
                try await store.configure(id: next.id, version: next.info.version, enabled: true, options: invalid, hosts: [])
            }
            let record = NavewaySettingsBackup.Service(package: next, options: invalid, credentials: [:])
            #expect(throws: SettingsBackupError.self) { try record.validate() }
        }
        let running = try await store.runnable(id: next.id, kind: .translate)
        #expect(running.service.options["userPrompt"] == settings["userPrompt"])
        #expect(running.sessionOptions["key"] == "fixture")
    }

    @Test func chatOutputControlsUseEachProvidersFieldsAndPreserveZeroTemperature() throws {
        for provider in chatProviders {
            let folder = provider.folder
            let kimi = folder.hasPrefix("kimi-")
            var settings = ["maxOutputTokens": " 700 ", "promptMode": "custom", "userPrompt": "Read $query.text"]
            if !kimi { settings["temperature"] = "0" }
            let reply = try exercise(folder, response: [:], model: provider.model, options: settings)
            let body = try #require((reply["request"] as? [String: Any])?["body"] as? [String: Any])
            let completion = kimi || ["groq-translation", "grok-translation"].contains(folder)
            #expect(body["max_tokens"] as? Int == (completion ? nil : 700))
            #expect(body["max_completion_tokens"] as? Int == (completion ? 700 : nil))
            #expect(body["temperature"] as? Double == (kimi ? nil : 0))
            #expect((body["messages"] as? [[String: String]])?.last?["content"] == "Read A & 好")
        }
    }

    @Test func openAIOutputLimitCoexistsWithEffortAndServerDefaults() throws {
        for folder in ["openai-translation", "azure-openai-translation"] {
            let options = ["resource": "fixture.openai.azure.com", "maxOutputTokens": "512", "temperature": " .25 ", "reasoningEffort": "none"]
            let request = try exercise(folder, response: [:], model: "gpt-5.4-2026-03-05", options: options)
            let body = try #require((request["request"] as? [String: Any])?["body"] as? [String: Any])
            #expect(body["max_completion_tokens"] as? Int == 512 && body["max_tokens"] == nil)
            #expect(body["temperature"] as? Double == 0.25)
            let blank = try exercise(folder, response: [:], options: ["resource": "fixture.openai.azure.com", "temperature": " ", "maxOutputTokens": "\n"])
            let fallback = try #require((blank["request"] as? [String: Any])?["body"] as? [String: Any])
            #expect(fallback["max_completion_tokens"] == nil && fallback["max_tokens"] == nil && fallback["temperature"] == nil)
        }
    }

    @Test func claudeAndGeminiOutputLimitsPreserveThinkingAndResponseDelivery() throws {
        let settings = ["maxOutputTokens": "2048", "thinkingMode": "budget1024"]
        let claude = try exercise("anthropic-translation", response: [:], model: "claude-sonnet-4-5",
                                  responseMode: "stream", chunks: [], options: settings)
        let message = try #require((claude["request"] as? [String: Any])?["body"] as? [String: Any])
        #expect(message["max_tokens"] as? Int == 2048 && message["stream"] as? Bool == true)
        #expect((message["thinking"] as? [String: Any])?["budget_tokens"] as? Int == 1024)
        let gemini = try exercise("gemini-translation", response: [:], model: "gemini-2.5-pro",
                                  options: settings.merging(["temperature": "0.75"]) { _, value in value })
        let body = try #require((gemini["request"] as? [String: Any])?["body"] as? [String: Any])
        let config = try #require(body["generationConfig"] as? [String: Any])
        #expect(config["maxOutputTokens"] as? Int == 2048 && config["temperature"] as? Double == 0.75)
        #expect((config["thinkingConfig"] as? [String: Any])?["thinkingBudget"] as? Int == 1024)
        #expect(body["max_tokens"] == nil && body["temperature"] == nil)
    }

    @Test func outputEditorAndWorkerRejectTheSameIncompatibleSettings() throws {
        let cases: [(String, String, [String: String])] = [
            ("openai", "gpt-5.4", ["temperature": "1", "reasoningEffort": "high"]),
            ("openai", "o3-mini", ["temperature": "1"]),
            ("deepseek", "deepseek-flash", ["temperature": "1", "thinkingMode": "enabled"]),
            ("anthropic", "claude-sonnet-4-5", ["thinkingMode": "budget1024", "maxOutputTokens": "1024"]),
            ("anthropic", "claude-opus-4-7", ["temperature": "0.1"]),
            ("anthropic", "claude-opus-4-6", ["temperature": "0", "thinkingMode": "adaptive"]),
            ("glm-mainland", "glm-5.2", ["temperature": "1.1"]),
            ("qwen-singapore", "qwen3.7-plus", ["temperature": "2"])
        ]
        for (name, model, settings) in cases {
            let folder = name + "-translation"
            let info = try package(in: folder, helpers: []).info
            let validation = try #require(info.modelSettingsError(settings.merging(["model": model]) { _, value in value }))
            let reply = try exercise(folder, response: [:], model: model, options: settings)
            #expect(reply["requestCount"] as? Int == 0)
            #expect(reply["error"] as? String == validation)
        }
    }

    @Test func outputValuesUseBoundedDecimalNumbersAndAllowIndependentReset() throws {
        let folder = "lmstudio-translation"
        let info = try package(in: folder, helpers: []).info
        let limits = ["0", "-1", "1.5", "1e4", "1048577", "inf", "0x10", "1,024"]
        let temperatures = ["-0.1", "2.1", "1e-1", "NaN", "0x1", "1,3", ".0000001"]
        for settings in limits.map({ ["maxOutputTokens": $0] }) + temperatures.map({ ["temperature": $0] }) {
            let validation = try #require(info.modelSettingsError(settings))
            let reply = try exercise(folder, response: [:], options: settings)
            #expect(reply["requestCount"] as? Int == 0)
            #expect(reply["error"] as? String == validation)
        }
        for settings in [["maxOutputTokens": "1048576"], ["temperature": "0.000001"], ["temperature": "2"]] {
            #expect(info.modelSettingsError(settings) == nil)
            let reply = try exercise(folder, response: [:], options: settings)
            let body = try #require((reply["request"] as? [String: Any])?["body"] as? [String: Any])
            #expect(body["max_tokens"] as? Int == settings["maxOutputTokens"].flatMap(Int.init))
            #expect(body["temperature"] as? Double == settings["temperature"].flatMap(Double.init))
        }
    }

    @Test func invalidOutputSettingsCannotReplaceSavedServiceOrEnterBackup() async throws {
        let next = try package(in: "openai-translation", helpers: ["chat-completion.js", "service.js"])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = BobPluginStore(file: folder.appendingPathComponent("services.json"))
        try await store.installNew(next)
        let settings = ["model": "gpt-4o", "key": "fixture", "maxOutputTokens": "768", "temperature": "0", "userPrompt": "$query.text"]
        try await store.configure(id: next.id, version: next.info.version, enabled: true, options: settings, hosts: ["api.openai.com"])
        let invalid = ["model": "gpt-4o", "maxOutputTokens": "0"]
        await #expect(throws: BobPluginFailure.self) {
            try await store.configure(id: next.id, version: next.info.version, enabled: false, options: invalid, hosts: [])
        }
        let malformed = NavewaySettingsBackup.Service(package: next, options: invalid, credentials: [:])
        #expect(throws: SettingsBackupError.self) { try malformed.validate() }
        let record = try #require(try await store.backupServices(includingCredentials: false).first)
        try record.validate()
        #expect(record.options == settings.filter { $0.key != "key" } && record.credentials.isEmpty)
        let job = try await store.runnable(id: next.id, kind: .translate)
        #expect(job.service.hosts == ["api.openai.com"] && job.sessionOptions["key"] == "fixture")
    }

    @Test func ollamaChecksInstalledModelsBeforeSendingTranslationText() throws {
        let localModels = ["models": [["name": "fixture:latest"]]]
        let translation = ["choices": [["finish_reason": "stop", "message": ["content": "译文"]]]]
        let result = try exercise("ollama-translation", response: [:], model: "fixture",
                                  replies: [["data": localModels], ["data": translation]], options: ["port": "55123"])
        let requests = try #require(result["requests"] as? [[String: Any]])
        #expect(requests.compactMap { $0["url"] as? String } == ["http://127.0.0.1:55123/api/tags", "http://127.0.0.1:55123/v1/chat/completions"])
        #expect(requests.first?["body"] == nil)
        let chat = try #require(requests.last?["body"] as? [String: Any])
        #expect(chat["model"] as? String == "fixture:latest")
        #expect((chat["messages"] as? [[String: String]])?.last?["content"] == "A & 好")
        #expect((requests.last?["header"] as? [String: String])?["Authorization"] == nil)
        #expect(try chatResult(result)["text"] == "译文")

        let unavailable: [[[String: String]]] = [[], [["name": "fixture", "remote_host": "cloud-fixture.invalid"]],
                                                [["name": "fixture", "remote_model": "some-cloud-model"]]]
        for offered in unavailable {
            let blocked = try exercise("ollama-translation", response: ["models": offered], model: "fixture")
            #expect(blocked["error"] != nil && blocked["requestCount"] as? Int == 1)
            #expect((blocked["request"] as? [String: Any])?["body"] == nil)
        }
        let cloud = try exercise("ollama-translation", response: ["models": [["name": "fixture:7b-cloud"]]], model: "fixture:7b-cloud")
        #expect(cloud["error"] != nil && cloud["requestCount"] as? Int == 1)
    }

    @Test func ollamaVerifiesLocalThinkingOptionsBeforeSendingAnyText() throws {
        let folder = "ollama-translation"
        let plugin = try package(in: folder, helpers: ["service.js", "chat-completion.js", "local-model.js", "thinking.js"])
        let option = try #require(plugin.info.options?.first { $0.id == "thinkingMode" })
        #expect(option.choices(forModel: "gpt-oss:20b").map(\.value) == ["default", "low", "medium", "high"])
        #expect(option.choices(forModel: "qwen3:8b").map(\.value) == ["default", "enabled", "disabled"])
        let final = ["choices": [["finish_reason": "stop", "message": ["content": "译文"]]]]
        for (name, selection, effort) in [("gpt-oss:20b", "high", "high"), ("qwen3:8b", "enabled", "medium"),
                                           ("qwen3:8b", "disabled", "none"), ("custom:7b", "medium", "medium")] {
            let values: [Any] = name.hasPrefix("qwen3") ? [true, false] : ["low", "medium", "high"]
            let responses: [[String: Any]] = [["data": ["models": [["name": name]]]],
                                               ["data": ["thinking": ["values": values]]], ["data": final]]
            let reply = try exercise(folder, response: [:], model: name, replies: responses,
                                     options: ["thinkingMode": selection, "port": "45123"])
            let requests = try #require(reply["requests"] as? [[String: Any]])
            #expect(requests.compactMap { $0["url"] as? String } == ["/api/tags", "/api/show", "/v1/chat/completions"].map { "http://127.0.0.1:45123" + $0 })
            #expect(requests.first?["body"] == nil)
            #expect(requests.dropFirst().first?["body"] as? [String: String] == ["model": name])
            #expect(requests.allSatisfy { ($0["header"] as? [String: String])?["Authorization"] == nil })
            let body = try #require(requests.last?["body"] as? [String: Any])
            #expect(body["model"] as? String == name && body["reasoning_effort"] as? String == effort)
            #expect(try chatResult(reply)["text"] == "译文")
        }
    }

    @Test func ollamaUnsupportedOrCloudModelsNeverReceiveTheTranslationText() throws {
        let listed = ["models": [["name": "custom:latest"]]]
        let cases: [[String: Any]] = [
            ["data": ["thinking": ["values": [false]]]], ["data": ["thinking": ["values": ["low", "high"]]]],
            ["data": ["capabilities": ["completion"]]], ["data": ["remote_host": "fixture.invalid", "thinking": ["values": [true]]]],
            ["status": 404, "data": ["error": "sensitive"]]
        ]
        for metadata in cases {
            let reply = try exercise("ollama-translation", response: [:], model: "custom",
                                     replies: [["data": listed], metadata], options: ["thinkingMode": "enabled"])
            let calls = try #require(reply["requests"] as? [[String: Any]])
            #expect(calls.count == 2 && calls.last?["body"] as? [String: String] == ["model": "custom:latest"])
            #expect(reply["value"] == nil && reply["error"] != nil)
        }
        let remote = try exercise("ollama-translation", response: ["models": [["name": "custom", "remote_model": "remote"]]],
                                  model: "custom", options: ["thinkingMode": "high"])
        #expect(remote["requestCount"] as? Int == 1 && remote["error"] != nil)
        let unsupported = try exercise("ollama-translation", response: [:], model: "gpt-oss", options: ["thinkingMode": "disabled"])
        #expect(unsupported["requestCount"] as? Int == 0 && unsupported["error"] != nil)
    }

    @Test func ollamaStreamsThroughTheCompatibilityAPIAndLeavesTheDefaultPathUnchanged() throws {
        let frames = ["data: {\"choices\":[{\"delta\":{\"reasoning\":\"摘要\",\"content\":\"译文\"},\"finish_reason\":\"stop\"}]}\n\n",
                      "data: [DONE]\n\n"]
        let replies: [[String: Any]] = [["data": ["models": [["name": "qwen3:latest"]]]],
                                        ["data": ["capabilities": ["thinking", "completion"]]]]
        for selection in ["default", "enabled"] {
            let reply = try exercise("ollama-translation", response: [:], model: "qwen3", responseMode: "stream",
                                     chunks: frames, replies: replies, options: ["thinkingMode": selection])
            let body = try #require((reply["request"] as? [String: Any])?["body"] as? [String: Any])
            #expect(body["model"] as? String == "qwen3:latest" && body["stream"] as? Bool == true)
            #expect(body["reasoning_effort"] as? String == (selection == "default" ? nil : "medium"))
            #expect(reply["requestCount"] as? Int == (selection == "default" ? 2 : 3))
            #expect(reply["reasoningPreviews"] as? [String] == ["摘要"])
            #expect(try chatResult(reply)["text"] == "译文")
        }
    }

    @Test func ollamaModelDetailsRequireTheCorrectPackageAndLocalGrant() throws {
        let folder = "ollama-translation"
        var plugin = try package(in: folder, helpers: ["service.js", "chat-completion.js", "local-model.js", "thinking.js"])
        plugin.originalManifest = try String(contentsOf: root.appendingPathComponent(folder + "/info.json"), encoding: .utf8)
        let catalog = BobLocalModelCatalog(packages: [plugin])
        var service = BobService(package: plugin, enabled: true, options: ["port": "45123"], hosts: [])
        #expect(throws: BobPluginFailure.self) { try catalog.access(for: service) }
        service.hosts = [BobLocalModelAccess.host]
        let access = try #require(try catalog.access(for: service))
        let address = "http://127.0.0.1:45123/api/show"
        #expect(try access.destination(address, method: "POST").absoluteString == address)
        for wrong in [address + "?key=1", address + "/", address.replacingOccurrences(of: "45123", with: "45124")] {
            #expect(throws: BobPluginFailure.self) { try access.destination(wrong, method: "POST") }
        }
        #expect(throws: BobPluginFailure.self) { try access.destination(address, method: "GET") }
        for legacy in [BobLocalModelAccess(server: .ollama, port: 45123), BobLocalModelAccess(server: .lmStudio, port: 45123)] {
            #expect(throws: BobPluginFailure.self) { try legacy.destination(address, method: "POST") }
        }
        var scripts = plugin.scripts
        scripts["thinking.js"] = " "
        service.package = BobPluginPackage(info: plugin.info, scripts: scripts, originalManifest: plugin.originalManifest)
        #expect(try catalog.access(for: service) == nil)
    }

    @Test func lmStudioUsesTheConfiguredLocalTokenAndSupportsStreaming() throws {
        let response = ["choices": [["finish_reason": "stop", "message": ["content": "译文"]]]]
        let model = "local-models/fixture_1"
        let blankKey = try exercise("lmstudio-translation", response: response, key: "", model: model)
        let complete = try #require(blankKey["request"] as? [String: Any])
        #expect(complete["url"] as? String == "http://127.0.0.1:1234/v1/chat/completions")
        #expect((complete["header"] as? [String: String])?["Authorization"] == nil)
        let fragments = ["data: {\"choices\":[{\"delta\":{\"content\":\"第一\"}}]}\n\n",
                         "data: {\"choices\":[{\"delta\":{\"content\":\"行\"},\"finish_reason\":\"stop\"}]}\n\n",
                         "data: [DONE]\n\n"]
        let streamed = try exercise("lmstudio-translation", response: [:], model: model, responseMode: "stream", chunks: fragments,
                                    options: ["port": "12000", "key": "local-fixture-token"])
        let streaming = try #require(streamed["request"] as? [String: Any])
        #expect(streaming["url"] as? String == "http://127.0.0.1:12000/v1/chat/completions")
        #expect((streaming["header"] as? [String: String])?["Authorization"] == "Bearer local-fixture-token")
        #expect(streamed["previews"] as? [String] == ["第一", "第一行"] && streamed["cancelSignalPassed"] as? Bool == true)
        #expect(try chatResult(streamed)["text"] == "第一行")

        let invalid = try exercise("lmstudio-translation", response: response, options: ["port": "1234/example.invalid"])
        #expect(invalid["error"] != nil && invalid["requestCount"] as? Int == 0)
    }

    @Test func localModelNamesExcludeCloudAndInvalidEntriesAndKeepServerOrder() throws {
        let names: [[String: String]] = [
            ["name": "custom:8b"], ["name": "other:latest"], ["name": "custom:8b"],
            ["name": "cloud:8b", "remote_host": "remote.invalid"], ["name": "model", "remote_model": "remote"],
            ["name": "org/name:cloud"], ["name": "org/name:8B-CLOUD"], ["name": "name-cloud:latest"],
            ["name": " bad "], ["name": "model\nname"], ["name": String(repeating: "x", count: 129)], ["name": ""]
        ]
        let encoded = try JSONSerialization.data(withJSONObject: ["models": names])
        #expect(try BobLocalModelList.names(from: encoded, server: .ollama) == ["custom:8b", "other:latest"])
        #expect(throws: BobPluginFailure.self) { try BobLocalModelList.names(from: encoded, server: .lmStudio) }
        #expect(try BobLocalModelList.names(from: Data(#"{"data":[]}"#.utf8), server: .lmStudio).isEmpty)
        #expect(throws: BobPluginFailure.self) { try BobLocalModelList.names(from: Data("{}".utf8), server: .ollama) }
    }

    private func localListJob(_ server: BobLocalModelServer, port: UInt16 = 43120) throws -> (BobJob, BobLocalModelCatalog, BobLocalModelAccess) {
        let folder = server.rawValue + "-translation"
        let helpers = ["service.js", "chat-completion.js", "local-model.js"] + (server == .ollama ? ["thinking.js"] : [])
        var plugin = try package(in: folder, helpers: helpers)
        plugin.originalManifest = try String(contentsOf: root.appendingPathComponent(folder + "/info.json"), encoding: .utf8)
        let service = BobService(package: plugin, enabled: true, options: ["port": String(port)], hosts: [BobLocalModelAccess.host])
        var job = BobJob(service: service, inspect: false)
        job.sessionOptions = ["key": "synthetic-token"]
        job.text = "This text must stay out of the model list request."
        return (job, BobLocalModelCatalog(packages: [plugin]), BobLocalModelAccess(server: server, port: port))
    }

    @Test func localListUsesOnlyTheGrantedRouteAndTheLMStudioToken() async throws {
        for server in BobLocalModelServer.allCases {
            let (job, catalog, access) = try localListJob(server)
            let names = try await BobLocalModelList.load(job, expected: access, catalog: catalog, protocols: [LocalListFixture.self])
            #expect(names == (server == .ollama ? ["qwen3:8b"] : ["model/one", "model/two"]))
            let changed = BobLocalModelAccess(server: server, port: access.port + 1)
            await #expect(throws: BobPluginFailure.self) {
                try await BobLocalModelList.load(job, expected: changed, catalog: catalog, protocols: [LocalListFixture.self])
            }
            var ungranted = job.service
            ungranted.hosts = []
            let revoked = BobJob(service: ungranted, inspect: false)
            await #expect(throws: BobPluginFailure.self) {
                try await BobLocalModelList.load(revoked, expected: access, catalog: catalog, protocols: [LocalListFixture.self])
            }
            var switchedOff = job.service
            switchedOff.enabled = false
            let disabled = BobJob(service: switchedOff, inspect: false)
            await #expect(throws: BobPluginFailure.self) {
                try await BobLocalModelList.load(disabled, expected: access, catalog: catalog, protocols: [LocalListFixture.self])
            }
        }
    }

    @Test func localListHandlesCancellationAndReportsTokenErrorsWithoutContent() async throws {
        let (job, catalog, access) = try localListJob(.lmStudio, port: 43121)
        do {
            _ = try await BobLocalModelList.load(job, expected: access, catalog: catalog, protocols: [LocalListFixture.self])
            Issue.record("Expected token error")
        } catch {
            #expect(error.localizedDescription == "The local model server rejected the API token.")
        }
        let (delayed, local, expected) = try localListJob(.ollama, port: 43122)
        let task = Task {
            try await BobLocalModelList.load(delayed, expected: expected, catalog: local, protocols: [LocalListFixture.self])
        }
        try await Task.sleep(for: .milliseconds(30))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func localTranslationWorkerRequiresTheBundledCodeAndTheExplicitGrant() throws {
        let folder = "lmstudio-translation"
        var bundled = try package(in: folder, helpers: ["service.js", "chat-completion.js", "local-model.js"])
        bundled.originalManifest = try String(contentsOf: root.appendingPathComponent(folder + "/info.json"), encoding: .utf8)
        let catalog = BobLocalModelCatalog(packages: [bundled])

        func job(_ package: BobPluginPackage, hosts: [String]) -> BobJob {
            var value = BobJob(service: BobService(package: package, enabled: true,
                                                 options: ["port": "43210", "model": "fixture"], hosts: hosts), inspect: false)
            value.text = "Work fixture"
            value.sessionOptions = ["key": "local-fixture-token"]
            return value
        }

        let granted = job(bundled, hosts: [BobLocalModelAccess.host])
        let reply = try BobPluginWorker.evaluate(granted, protocols: [LocalModelFixture.self], localCatalog: catalog)
        #expect(reply.text == "Fixture translation")
        #expect(throws: BobPluginFailure.self) {
            try BobPluginWorker.evaluate(job(bundled, hosts: []), protocols: [LocalModelFixture.self], localCatalog: catalog)
        }
        var edited = bundled.scripts
        edited["main.js"] = "// Modified outside the bundled package.\n" + (edited["main.js"] ?? "")
        let replacement = BobPluginPackage(info: bundled.info, scripts: edited, originalManifest: bundled.originalManifest)
        let denied = try BobPluginWorker.evaluate(job(replacement, hosts: [BobLocalModelAccess.host]),
                                                  protocols: [LocalModelFixture.self], localCatalog: catalog)
        #expect(denied.error?.contains("HTTPS permission") == true)

        var validation = granted
        validation.validate = true
        #expect(try BobPluginWorker.evaluate(validation, protocols: [LocalModelFixture.self], localCatalog: catalog).validation?.passed == true)
    }

    @Test func localModelAuthorizationPinsSchemeAddressPortMethodAndPath() throws {
        let local = BobLocalModelAccess(server: .ollama, port: 60001)
        let expected = "http://127.0.0.1:60001/v1/chat/completions"
        #expect(try BobHTTPRequest.make(["method": "POST", "url": expected], hosts: [], localModel: local).url?.absoluteString == expected)
        #expect(try BobHTTPRequest.make(["method": "GET", "url": "http://127.0.0.1:60001/api/tags"], hosts: [], localModel: local).httpMethod == "GET")
        let rejected = [expected + "?other=true", expected.replacingOccurrences(of: "60001", with: "60002"),
                        expected.replacingOccurrences(of: "127.0.0.1", with: "localhost"),
                        expected.replacingOccurrences(of: "http:", with: "https:"),
                        "http://127.0.0.1:60001/v1/models"]
        for url in rejected {
            #expect(throws: BobPluginFailure.self) { try BobHTTPRequest.make(["method": "POST", "url": url], hosts: [], localModel: local) }
        }
        #expect(throws: BobPluginFailure.self) {
            try BobHTTPRequest.make(["method": "GET", "url": expected], hosts: [], localModel: local)
        }
        #expect(throws: BobPluginFailure.self) {
            try BobHTTPRequest.make(["method": "POST", "url": expected], hosts: [BobLocalModelAccess.host])
        }
        #expect(throws: BobPluginFailure.self) {
            try BobHTTPRequest.make(["method": "GET", "url": "http://127.0.0.1:60001/api/tags", "body": ["search": "fixture"]],
                                    hosts: [], localModel: local)
        }
    }

    @Test func chatProvidersSendModelAndCredentialsOnlyToTheirOwnEndpoint() throws {
        let message = ["content": "# 甲\n\n第二段", "reasoning_content": "not translation", "reasoning": "not translation"]
        let mockResponse = ["choices": [["finish_reason": "stop", "message": message]]]
        for (folder, endpoint, model, _) in chatProviders {
            let response = try exercise(folder, response: mockResponse, model: model)
            let request = try #require(response["request"] as? [String: Any])
            #expect(request["url"] as? String == endpoint)
            #expect(request["method"] as? String == "POST")
            #expect(request["header"] as? [String: String] == ["Authorization": "Bearer FAKE_TEST_KEY", "Content-Type": "application/json"])
            let body = try #require(request["body"] as? [String: Any])
            #expect(Set(body.keys) == ["model", "stream", "messages"])
            #expect(body["model"] as? String == model)
            #expect(body["stream"] as? Bool == false)
            let messages = try #require(body["messages"] as? [[String: String]])
            #expect(messages.first?["role"] == "system")
            #expect(messages.last == ["role": "user", "content": "A & 好"])
            #expect(try chatResult(response) == ["format": "markdown", "text": "# 甲\n\n第二段"])
            let missingKey = try exercise(folder, response: [:], key: "", model: model)
            #expect(missingKey["error"] != nil && missingKey["requestCount"] as? Int == 0)
            let missingModel = try exercise(folder, response: [:], model: "")
            #expect(missingModel["error"] != nil && missingModel["requestCount"] as? Int == 0)
            let invalidModel = try exercise(folder, response: [:], model: "https://another.example/api")
            #expect(invalidModel["error"] != nil && invalidModel["requestCount"] as? Int == 0)
        }
    }

    @Test func bothQwenChatRegionsRejectTranslationOnlyModelsBeforeSendingRequests() throws {
        for folder in ["qwen-beijing-translation", "qwen-singapore-translation"] {
            for model in ["qwen-mt-flash", "qwen-mt-lite", "qwen-mt-plus", "QWEN-MT-PLUS"] {
                let response = try exercise(folder, response: [:], model: model)
                #expect(response["error"] as? String == "Enter a valid model ID for the selected provider.")
                #expect(response["requestCount"] as? Int == 0)
            }
        }
    }

    @Test func chatCompletionsRejectRefusalTruncationReasoningAndErrorsBeforeSavingText() throws {
        func completion(_ reason: String, message: [String: Any]) -> [String: Any] {
            ["choices": [["finish_reason": reason, "message": message]]]
        }
        let cases: [(response: Any, status: Int, fragment: String)] = [
            (completion("length", message: ["content": "partial"]), 200, "token limit"),
            (completion("content_filter", message: ["content": "blocked"]), 200, "refused"),
            (completion("stop", message: ["content": "not valid", "refusal": "fixture"]), 200, "refused"),
            (completion("stop", message: ["content": "", "reasoning_content": "reasoning only"]), 200, "reasoning"),
            (completion("stop", message: ["content": NSNull(), "reasoning_details": [["type": "reasoning.summary"]]]), 200, "reasoning"),
            (completion("aborted", message: ["content": "partial"]), 200, "did not complete"),
            (completion("tool_calls", message: ["content": "not translation"]), 200, "requested a tool"),
            (["error": ["message": "untrusted error detail"]], 200, "did not complete"),
            (["error": ["metadata": ["error_type": "content_policy_violation"]]], 403, "refused"),
            (["error": ["message": "untrusted API key detail"]], 401, "API key and model access")
        ]
        for fixture in cases {
            let response = try exercise("openrouter-translation", response: fixture.response,
                                        model: "openai/gpt-4o-mini", status: fixture.status)
            let error = try #require(response["error"] as? String)
            #expect(error.contains(fixture.fragment))
            #expect(!error.contains("untrusted") && response["value"] == nil)
        }
    }

    @Test func chatStreamingHandlesSplitEventsAndKeepsReasoningOutsideTranslationText() throws {
        let chunks = [
            ": OPENROUTER PROCESSING\r",
            "\n\r\ndata: {\"choices\":[{\"index\":0,\"delta\":{\"reasoning_content\":\"do not copy\"}}]}\r\n\r\n",
            "data: {\"choices\":[{\"index\":0,\"delta\":\n",
            "data: {\"content\":\"你\"}}]}\n\n",
            "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"好\"},\"finish_reason\":\"stop\"}]}\n\n",
            "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"\"},\"finish_reason\":\"stop\"}],\"usage\":{}}\r\n\r\n",
            "data: [DO",
            "NE]\r\n\r\n"
        ]
        for (folder, endpoint, model, _) in chatProviders {
            let response = try exercise(folder, response: [:], model: model, responseMode: "stream", chunks: chunks)
            let request = try #require(response["request"] as? [String: Any])
            #expect(request["url"] as? String == endpoint)
            #expect((request["body"] as? [String: Any])?["stream"] as? Bool == true)
            #expect((request["header"] as? [String: String])?["Accept"] == "text/event-stream")
            #expect(response["requestCount"] as? Int == 1)
            #expect(response["cancelSignalPassed"] as? Bool == true)
            #expect(response["previews"] as? [String] == ["", "你", "你好"])
            #expect(response["reasoningPreviews"] as? [String] == ["do not copy", "do not copy", "do not copy"])
            #expect(try chatResult(response) == ["format": "markdown", "text": "你好"])
            let final = try #require((response["value"] as? [String: Any])?["result"] as? [String: Any])
            #expect(final["thinkInfo"] as? [String: String] == ["content": "do not copy"])
        }

        let complete = ["choices": [["finish_reason": "stop", "message": ["content": "你好"]]]]
        let olderHost = try exercise("deepseek-translation", response: complete, model: "deepseek-flash", responseMode: "stream")
        #expect((olderHost["request"] as? [String: Any])?["header"] as? [String: String] == [
            "Authorization": "Bearer FAKE_TEST_KEY", "Content-Type": "application/json"
        ])
        #expect(olderHost["requestCount"] as? Int == 1)
        #expect(try chatResult(olderHost) == ["format": "markdown", "text": "你好"])
    }

    @Test func openRouterReasoningSummariesAndTextExcludeEncryptedAndSignedFields() throws {
        let response = try exercise("openrouter-translation", response: ["choices": [["finish_reason": "stop", "message": [
            "content": "Final translation",
            "reasoning_details": [
                ["type": "reasoning.summary", "summary": "Summary. "],
                ["type": "reasoning.encrypted", "data": "PRIVATE_OPAQUE_VALUE"],
                ["type": "reasoning.text", "text": "Explanation.", "signature": "PRIVATE_SIGNATURE"]
            ]
        ]]]], model: "openai/gpt-4o-mini")
        #expect(try chatResult(response) == ["format": "markdown", "text": "Final translation"])
        let final = try #require((response["value"] as? [String: Any])?["result"] as? [String: Any])
        #expect(final["thinkInfo"] as? [String: String] == ["content": "Summary. Explanation."])
    }

    @Test func malformedOrLateChatDeltasCannotSilentlyTruncateTheTranslation() throws {
        func frame(_ json: String) -> String { "data: " + json + "\n\n" }
        let first = frame(#"{"choices":[{"delta":{"content":"first"}}]}"#)
        let stop = frame(#"{"choices":[{"delta":{},"finish_reason":"stop"}]}"#)
        let late = frame(#"{"choices":[{"delta":{"content":" lost"}}]}"#)
        let done = frame("[DONE]")
        let cases = [
            [first, frame(#"{"choices":"lost"}"#), stop, done],
            [first, frame(#"{"choices":[null]}"#), stop, done],
            [first, frame(#"{"choices":[{"delta":"lost"}]}"#), stop, done],
            [first, frame(#"{"choices":[{"delta":{"content":["lost"]}}]}"#), stop, done],
            [first, frame(#"{"choices":[{"message":{"content":"lost"}}]}"#), stop, done],
            [first, stop, late, done],
            [first, stop, done, late],
            [first, stop, done, frame(#"{"error":{"message":"private detail"}}"#)]
        ]
        for chunks in cases {
            let reply = try exercise("deepseek-translation", response: [:], model: "deepseek-flash",
                                     responseMode: "stream", chunks: chunks)
            #expect(reply["value"] == nil)
            #expect((reply["error"] as? String)?.contains("invalid translation stream") == true)
            #expect(reply["requestCount"] as? Int == 1)
            #expect(reply["previews"] as? [String] == ["first"])
        }
        let metadata = frame(#"{"choices":[],"usage":{"total_tokens":16}}"#)
        let role = frame(#"{"choices":[{"delta":{"role":"assistant","content":null}}]}"#)
        let ignored = frame(#"{"choices":[{"index":1,"delta":{"content":"other"}}]}"#)
        let valid = try exercise("deepseek-translation", response: [:], model: "deepseek-flash",
                                 responseMode: "stream", chunks: [role, first, ignored, stop, metadata, stop, done, ": ping\n\n"])
        #expect(try chatResult(valid)["text"] == "first")
        #expect(valid["previews"] as? [String] == ["first"])
    }

    @Test func chatStreamFailuresNeverTurnPartialTextIntoFinalResultsOrResend() throws {
        let first = "data: {\"choices\":[{\"delta\":{\"content\":\"partial\"}}]}\n\n"
        let stop = "data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\n"
        let done = "data: [DONE]\n\n"
        let cases: [([String], String)] = [
            ([first, stop], "before completion"),
            ([first, done], "before completion"),
            ([first, "data: invalid\n\n"], "invalid translation stream"),
            ([first, "data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"length\"}]}\n\n", done], "token limit"),
            ([first, "data: {\"choices\":[{\"delta\":{\"refusal\":\"fixture\"},\"finish_reason\":\"content_filter\"}]}\n\n"], "refused"),
            ([first, "data: {\"error\":{\"code\":429},\"choices\":[{\"delta\":{},\"finish_reason\":\"error\"}]}\n\n"], "rate-limited"),
            (["data: {\"choices\":[{\"delta\":{\"reasoning_content\":\"only reasoning\"}}]}\n\n", stop, done], "reasoning")
        ]
        for (chunks, expected) in cases {
            let response = try exercise("deepseek-translation", response: [:], model: "deepseek-flash",
                                        responseMode: "stream", chunks: chunks)
            #expect((response["error"] as? String)?.contains(expected) == true)
            #expect(response["requestCount"] as? Int == 1)
            #expect(response["value"] == nil)
        }
    }

    @Test func chatProviderPluginsRequireTheMatchingHostGrant() throws {
        for (folder, endpoint, model, wrongHost) in chatProviders {
            let package = try package(in: folder, helpers: ["chat-completion.js", "service.js", "thinking.js"])
            func evaluate(host: String) throws -> BobReply {
                let service = BobService(package: package, enabled: true, options: ["model": model], hosts: [host])
                var job = BobJob(service: service, inspect: false)
                job.text = "A generated test phrase."
                job.sessionOptions = ["key": "FAKE_TEST_KEY"]
                return try BobPluginWorker.evaluate(job, protocols: [BobFixtureURLProtocol.self])
            }
            let denied = try evaluate(host: wrongHost)
            #expect(denied.error?.contains("HTTPS permission") == true)
            #expect(denied.text == nil)
            let host = try #require(URL(string: endpoint)?.host)
            let allowed = try evaluate(host: host)
            #expect(allowed.error == nil)
            #expect(allowed.text == "Fixture translation")
            #expect(allowed.format == .markdown)
        }
    }

    @Test func qwenMTSendsOnlyTheDedicatedMachineTranslationPayloadToItsRegion() throws {
        let fixture = ["choices": [["finish_reason": "stop", "message": ["content": "普通 *文字*"]]]]
        for (folder, host, _) in mtProviders {
            let value = try exercise(folder, response: fixture, model: "qwen-mt-plus",
                                     queryOptions: ["from": "auto", "to": "zh-Hant"])
            let request = try #require(value["request"] as? [String: Any])
            #expect(request["url"] as? String == "https://\(host)/compatible-mode/v1/chat/completions")
            #expect(request["header"] as? [String: String] == [
                "Authorization": "Bearer FAKE_TEST_KEY", "Content-Type": "application/json"
            ])
            let body = try #require(request["body"] as? [String: Any])
            #expect(Set(body.keys) == ["model", "stream", "messages", "translation_options"])
            #expect(body["model"] as? String == "qwen-mt-plus")
            #expect(body["stream"] as? Bool == false)
            #expect(body["messages"] as? [[String: String]] == [["role": "user", "content": "A & 好"]])
            #expect(body["translation_options"] as? [String: String] == ["source_lang": "auto", "target_lang": "Traditional Chinese"])
            #expect(value["requestCount"] as? Int == 1)
            #expect(try chatResult(value) == ["format": "plain", "text": "普通 *文字*"])
        }
    }

    @Test func qwenMTUsesExactModelLanguageDifferencesAndRejectsUnsupportedPairsBeforeSendingText() throws {
        let folder = "qwen-mt-beijing-translation"
        let fixture = ["choices": [["finish_reason": "stop", "message": ["content": "fixture"]]]]
        for (model, persian) in [("qwen-mt-plus", "Western Persian"), ("qwen-mt-flash", "Western Persian"), ("qwen-mt-lite", "Persian")] {
            let response = try exercise(folder, response: fixture, model: model, queryOptions: ["from": "fil", "to": "fa"])
            let request = try #require(response["request"] as? [String: Any])
            let body = try #require(request["body"] as? [String: Any])
            #expect(body["translation_options"] as? [String: String] == ["source_lang": "Tagalog", "target_lang": persian])
            let languages = try #require(response["languages"] as? [String])
            #expect(languages.contains("yue") == (model != "qwen-mt-lite"))
            #expect(languages.contains("nb") == (model != "qwen-mt-lite"))
            #expect(!languages.contains("ml") && !languages.contains("pa"))
        }
        let none: [String: Any] = [:]
        let pairs = [("qwen-mt-plus", "en", "auto"), ("qwen-mt-plus", "pa", "en"),
                     ("qwen-mt-lite", "en", "yue"), ("qwen-mt-flash", "en-US", "en-GB"),
                     ("qwen-mt-flash", "auto", "__proto__"), ("", "en", "zh-Hans"),
                     ("qwen3.7-plus", "en", "zh-Hans")]
        for (model, from, to) in pairs {
            let response = try exercise(folder, response: none, model: model, queryOptions: ["from": from, "to": to])
            #expect(response["error"] != nil)
            #expect(response["requestCount"] as? Int == 0)
        }
        let missingKey = try exercise(folder, response: none, key: "", model: "qwen-mt-plus")
        #expect(missingKey["error"] != nil)
        #expect(missingKey["requestCount"] as? Int == 0)
    }

    @Test func qwenMTStreamsCumulativePlusAndIncrementalFlashAndLiteWithoutDuplicatingText() throws {
        for model in ["qwen-mt-plus", "qwen-mt-flash", "qwen-mt-lite"] {
            let second = model == "qwen-mt-plus" ? "你好" : "好"
            let chunks = [
                "data: {\"choices\":[{\"delta\":{\"content\":\"你\"}}]}\n\n",
                "data: {\"choices\":[{\"delta\":{\"content\":\"\(second)\"},\"finish_reason\":\"stop\"}]}\n\n",
                "data: {\"choices\":[],\"usage\":{\"total_tokens\":4}}\n\n",
                "data: [DONE]\n\n"
            ]
            let result = try exercise("qwen-mt-singapore-translation", response: [:], model: model, responseMode: "stream", chunks: chunks)
            let request = try #require(result["request"] as? [String: Any])
            #expect((request["body"] as? [String: Any])?["stream"] as? Bool == true)
            #expect((request["header"] as? [String: String])?["Accept"] == "text/event-stream")
            #expect(result["cancelSignalPassed"] as? Bool == true)
            #expect(result["requestCount"] as? Int == 1)
            #expect(result["previews"] as? [String] == ["你", "你好"])
            #expect(try chatResult(result) == ["format": "plain", "text": "你好"])

            let premature = try exercise("qwen-mt-singapore-translation", response: [:], model: model,
                                         responseMode: "stream", chunks: Array(chunks.dropLast()))
            #expect((premature["error"] as? String)?.contains("before completion") == true)
            #expect(premature["value"] == nil)
            #expect(premature["requestCount"] as? Int == 1)
        }
        let rejected = try exercise("qwen-mt-beijing-translation", response: ["error": ["message": "do not show"]],
                                    model: "qwen-mt-plus", status: 401)
        #expect((rejected["error"] as? String)?.contains("API key and model access") == true)
        let truncated = try exercise("qwen-mt-beijing-translation", response: ["choices": [["finish_reason": "length"]]],
                                     model: "qwen-mt-plus")
        #expect(truncated["value"] == nil)
        #expect((truncated["error"] as? String)?.contains("token limit") == true)
    }

    @Test func qwenMTRequiresItsOwnRegionGrant() throws {
        for (folder, _, wrongHost) in mtProviders {
            let package = try package(in: folder, helpers: ["qwen-mt.js", "chat-completion.js", "service.js"])
            let service = BobService(package: package, enabled: true, options: ["model": "qwen-mt-lite"], hosts: [wrongHost])
            let inspection = try BobPluginWorker.evaluate(BobJob(service: service, inspect: true), protocols: [BobFixtureURLProtocol.self])
            #expect(inspection.languages?.contains("ja") == true)
            #expect(inspection.languages?.contains("yue") == false)
            #expect(inspection.hasValidation == false)
            var job = BobJob(service: service, inspect: false)
            job.text = "A generated test phrase."
            job.sessionOptions = ["key": "FAKE_TEST_KEY"]
            let denied = try BobPluginWorker.evaluate(job, protocols: [BobFixtureURLProtocol.self])
            #expect(denied.error?.contains("HTTPS permission") == true)
            #expect(denied.text == nil)
        }
    }

    private func package(in folder: String, helpers: [String]) throws -> BobPluginPackage {
        let folderURL = root.appendingPathComponent(folder)
        let info = try JSONDecoder().decode(BobPluginManifest.self, from: Data(contentsOf: folderURL.appendingPathComponent("info.json")))
        var files = ["main.js": folderURL.appendingPathComponent("main.js")]
        if info.supportsCustomPrompt {
            files["model-prompt.js"] = root.appendingPathComponent("shared/model-prompt.js")
            files["model-generation.js"] = root.appendingPathComponent("shared/model-generation.js")
        }
        for helper in helpers {
            let directory = helper == "crypto-js.js" ? "vendor" : "shared"
            files[helper] = root.appendingPathComponent("\(directory)/\(helper)")
        }
        return BobPluginPackage(info: info, scripts: try files.mapValues { try String(contentsOf: $0, encoding: .utf8) })
    }

    private func chatResult(_ response: [String: Any]) throws -> [String: String] {
        let output = try #require((response["value"] as? [String: Any])?["result"] as? [String: Any])
        return try #require(output["content"] as? [String: String])
    }

    @Test func signedServicesFollowTheirPublishedFormContracts() throws {
        let baidu = try exercise("baidu-translation", response: ["from":"en", "trans_result":[["dst":"好"]]])
        let r1 = try #require(baidu["request"] as? [String: Any])
        let form = try #require(r1["body"] as? [String:String])
        let salt = try #require(form["salt"])
        let md5 = Insecure.MD5.hash(data: Data(("sampleA & 好" + salt + "secret").utf8)).map { String(format:"%02x",$0) }.joined()
        #expect(form["sign"] == md5 && form["to"] == "zh")
        let youdao = try exercise("youdao-translation", response: ["errorCode":"0","l":"en2zh-CHS","translation":["好"]])
        let r2 = try #require(youdao["request"] as? [String:Any])
        let form2 = try #require(r2["body"] as? [String:String])
        let salt2 = try #require(form2["salt"]), time = try #require(form2["curtime"])
        let sha = SHA256.hash(data: Data(("sampleA & 好" + salt2 + time + "secret").utf8)).map { String(format:"%02x",$0) }.joined()
        #expect(form2["sign"] == sha && form2["signType"] == "v3" && form2["to"] == "zh-CHS")
    }

    @Test func readsVisionLinesAndSpeechAudio() throws {
        let ocr = try exercise("google-vision", category:"ocr", response:["responses":[["fullTextAnnotation":["text":"first\nsecond\n"]]]])
        let ocrValue = try #require((ocr["value"] as? [String: Any])?["result"] as? [String: Any])
        #expect((ocrValue["texts"] as? [[String:String]])?.compactMap { $0["text"] } == ["first","second"])
        let spoken = try exercise("google-speech", category:"tts", response:["audioContent":"YXVkaW8="])
        let speech = try #require((spoken["value"] as? [String: Any])?["result"] as? [String:String])
        #expect(speech == ["type":"base64", "value":"YXVkaW8="])
    }

    @Test func youdaoOCRSignsTheImageFormAndPreservesParagraphPositions() throws {
        let image = "QUJDREVGR0hJSktMTU5PUFFSU1RVVldYWVo="
        let result = try exercise("youdao-ocr", category: "ocr", response: YoudaoAzureFixture.ocr,
                                  queryOptions: ["from": "zh-Hant", "pixelWidth": 200, "pixelHeight": 100, "wantsOCRLayout": true],
                                  imageBase64: image, timestamp: 1_796_860_807)
        let request = try #require(result["request"] as? [String: Any])
        let form = try #require(request["body"] as? [String: String])
        let wire = try BobHTTPRequest.make(request, hosts: ["openapi.youdao.com"])
        #expect(wire.url?.absoluteString == "https://openapi.youdao.com/ocrapi")
        #expect(wire.httpMethod == "POST")
        #expect(form["img"] == image && form["langType"] == "zh-CHT" && form["detectType"] == "10012")
        #expect(form["signType"] == "v3" && form["rotate"] == "donot_rotate")
        let salt = try #require(form["salt"])
        let short = String(image.prefix(10)) + String(image.count) + String(image.suffix(10))
        let hash = SHA256.hash(data: Data(("sample" + short + salt + "1796860807secret").utf8)).map { String(format: "%02x", $0) }.joined()
        #expect(form["sign"] == hash && form["secret"] == nil)
        #expect(result["cancelSignalPassed"] as? Bool == true)
        #expect(result["supportsBoundingBox"] as? Bool == true)
        let region = try #require((try ocrResult(result)["regionInfos"] as? [[String: Any]])?.first)
        let paragraphs = try #require(region["paragraphInfos"] as? [[String: Any]])
        let lines = try #require(paragraphs.first?["texts"] as? [[String: Any]])
        #expect(lines.compactMap { $0["text"] as? String } == ["First", "Second"])
        let line = try #require(lines.first)
        #expect(ocrPoints(in: line) == [["x": 0.05,"y": 0.10], ["x": 0.20,"y": 0.10], ["x": 0.20,"y": 0.20], ["x": 0.05,"y": 0.20]])
        #expect(ocrPoints(in: lines[1]) == nil)
    }

    @Test func youdaoOCRChecksImageLimitsAndOmitsPositionsForUnverifiedOrientation() throws {
        let query: [String: Any] = ["pixelWidth": 200, "pixelHeight": 100, "wantsOCRLayout": true]
        let tooWide = try exercise("youdao-ocr", category: "ocr", response: [:], queryOptions: ["pixelWidth": 2048, "pixelHeight": 100])
        let tooLarge = try exercise("youdao-ocr", category: "ocr", response: [:], imageBase64: String(repeating: "A", count: 1_000_000))
        for rejected in [tooWide, tooLarge] { #expect(rejected["requestCount"] as? Int == 0 && rejected["error"] != nil) }
        let rotated = try exercise("youdao-ocr", category: "ocr", response: YoudaoAzureFixture.recognized("RIGHT"), queryOptions: query)
        let region = try #require((try ocrResult(rotated)["regionInfos"] as? [[String: Any]])?.first)
        let paragraph = try #require((region["paragraphInfos"] as? [[String: Any]])?.first)
        let first = try #require((paragraph["texts"] as? [[String: Any]])?.first)
        #expect(first["text"] as? String == "First" && ocrPoints(in: first) == nil && ocrPoints(in: paragraph) == nil)
    }

    @Test func azureSpeechEscapesSSMLAndReturnsBinaryMP3FromTheChosenRegion() throws {
        let result = try exercise("microsoft-speech", category: "tts", response: [:],
                                  queryOptions: ["lang": "zh-Hant", "text": "甲<&\"'乙"],
                                  rawData: YoudaoAzureFixture.audio.base64EncodedString(), mimeType: "audio/mpeg",
                                  options: ["region": " WestEurope "])
        let request = try #require(result["request"] as? [String: Any])
        #expect(request["url"] as? String == "https://westeurope.tts.speech.microsoft.com/cognitiveservices/v1")
        let headers = try #require(request["header"] as? [String: String])
        #expect(headers["Ocp-Apim-Subscription-Key"] == "FAKE_TEST_KEY")
        #expect(headers["X-Microsoft-OutputFormat"] == "audio-24khz-48kbitrate-mono-mp3")
        #expect(headers["Content-Type"] == "application/ssml+xml")
        let body = try #require(request["body"] as? String)
        #expect(body.contains("xml:lang=\"zh-TW\"") && body.contains("zh-TW-HsiaoChenNeural"))
        #expect(body.contains("甲&lt;&amp;&quot;&apos;乙"))
        #expect(result["cancelSignalPassed"] as? Bool == true)
        let audio = try #require((result["value"] as? [String: Any])?["result"] as? [String: String])
        #expect(audio["type"] == "base64" && audio["value"] == YoudaoAzureFixture.audio.base64EncodedString())
        #expect(BundledServices.azureSpeech.networkHost(options: ["region": " WestEurope "]) == "westeurope.tts.speech.microsoft.com")
        #expect(BundledServices.azureSpeech.networkHost(options: ["region": "other.example"]) == nil)
    }

    @Test func azureSpeechRejectsInvalidSettingsBeforeSendingTextAndRejectsNonAudioResponses() throws {
        for options in [["region": "eastasia.other.example"], ["voice": "en-US-Injected\"Neural"]] {
            let result = try exercise("microsoft-speech", category: "tts", response: [:], options: options)
            #expect(result["requestCount"] as? Int == 0 && result["error"] != nil)
        }
        let unavailable = try exercise("microsoft-speech", category: "tts", response: [:], status: 403)
        #expect((unavailable["error"] as? String)?.contains("resource region") == true)
        let wrongType = try exercise("microsoft-speech", category: "tts", response: [:], rawData: "dGV4dA==", mimeType: "text/plain")
        #expect(wrongType["error"] as? String == "Azure Speech returned no MP3 audio.")
    }

    @Test func youdaoAndAzureWorkersRequireExactHostsAndReadProviderResults() throws {
        let ocrPackage = try package(in: "youdao-ocr", helpers: ["service.js", "crypto-js.js"])
        var ocr = BobJob(service: BobService(package: ocrPackage, enabled: true, hosts: ["openapi.youdao.com"]), inspect: false)
        ocr.image = Data([0xfb, 0xff]); ocr.pixelWidth = 200; ocr.pixelHeight = 100; ocr.wantsOCRLayout = true
        ocr.sessionOptions = ["appID": "fixture", "secret": "FAKE_TEST_SECRET"]
        let recognized = try BobPluginWorker.evaluate(ocr, protocols: [YoudaoAzureFixture.self])
        #expect(recognized.error == nil && recognized.ocrLayout?.textByParagraph == "First\nSecond\n\nThird")
        let line = try #require(recognized.ocrLayout?.regions?.first?.paragraphs.first?.lines.first)
        #expect(line.bounds?.minX == 0.05 && line.bounds?.maxY == 0.2)

        let speechPackage = try package(in: "microsoft-speech", helpers: ["service.js"])
        func speech(host: String) -> BobJob {
            var job = BobJob(service: BobService(package: speechPackage, enabled: true, hosts: [host]), inspect: false)
            job.text = "fixture"; job.detectFrom = "en"
            job.sessionOptions = ["key": "FAKE_TEST_KEY", "region": "westeurope"]
            return job
        }
        let denied = try BobPluginWorker.evaluate(speech(host: "eastasia.tts.speech.microsoft.com"), protocols: [YoudaoAzureFixture.self])
        #expect(denied.error?.contains("HTTPS permission") == true && denied.audio == nil)
        let spoken = try BobPluginWorker.evaluate(speech(host: "westeurope.tts.speech.microsoft.com"), protocols: [YoudaoAzureFixture.self])
        #expect(spoken.error == nil && spoken.audio == YoudaoAzureFixture.audio)
    }

    @Test func visionUsesNativeParagraphsAndPositionsOnlyForLayoutQueries() throws {
        let alphaBox: [String: Any] = ["vertices": [[:], ["x": 40], ["x": 40, "y": 10], ["y": 10]]]
        let betaBox: [String: Any] = ["vertices": [["x": 50], ["x": 90], ["x": 90, "y": 10], ["x": 50, "y": 10]]]
        let paragraphBox: [String: Any] = ["vertices": [[:], ["x": 100], ["x": 100, "y": 40], ["y": 40]]]
        let regionBox: [String: Any] = ["normalizedVertices": [[:], ["x": 0.5], ["x": 0.5, "y": 0.8], ["y": 0.8]]]
        let first: [String: Any] = [
            "boundingBox": paragraphBox,
            "words": [
                ["boundingBox": alphaBox, "symbols": [["text": "Al"], ["text": "pha", "property": ["detectedBreak": ["type": "SPACE"]]]]],
                ["boundingBox": betaBox, "property": ["detectedBreak": ["type": "EOL_SURE_SPACE"]],
                 "symbols": [["text": "beta", "property": ["detectedBreak": ["type": "SURE_SPACE", "isPrefix": true]]]]],
                ["symbols": [["text": "wrap", "property": ["detectedBreak": ["type": "HYPHEN"]]]]],
                ["symbols": [["text": "ped"], ["text": "!", "property": ["detectedBreak": ["type": "LINE_BREAK"]]]]]
            ]
        ]
        let second: [String: Any] = ["words": [["symbols": [["text": "第"], ["text": "二"], ["text": "段"], ["text": "。"]]]]]
        let block: [String: Any] = ["boundingBox": regionBox, "paragraphs": [first, second]]
        let page: [String: Any] = ["width": 200, "height": 100, "blocks": [block]]
        let annotation: [String: Any] = ["text": "Alpha  beta\r\nwrap\r\nped!\r\n\r\n第二段。\r\n", "pages": [page]]
        let response = ["responses": [["fullTextAnnotation": annotation]]]

        let positioned = try exercise("google-vision", category: "ocr", response: response,
                                      queryOptions: ["wantsOCRLayout": true, "pixelWidth": 100, "pixelHeight": 100])
        #expect(positioned["supportsBoundingBox"] as? Bool == true)
        let request = try #require(positioned["request"] as? [String: Any])
        #expect(request["url"] as? String == "https://vision.googleapis.com/v1/images:annotate")
        #expect((request["header"] as? [String: String])?["X-Goog-Api-Key"] == "FAKE_TEST_KEY")
        let body = try #require(request["body"] as? [String: Any])
        let imageRequests = try #require(body["requests"] as? [[String: Any]])
        #expect((imageRequests.first?["image"] as? [String: String])?["content"] == "aW1n")
        #expect(imageRequests.first?["features"] as? [[String: String]] == [["type": "DOCUMENT_TEXT_DETECTION"]])

        let positionedValue = try ocrResult(positioned)
        #expect(positionedValue["texts"] == nil)
        let region = try #require((positionedValue["regionInfos"] as? [[String: Any]])?.first)
        let paragraphs = try #require(region["paragraphInfos"] as? [[String: Any]])
        #expect(paragraphs.count == 2)
        let firstLines = try #require(paragraphs.first?["texts"] as? [[String: Any]])
        #expect(firstLines.compactMap { $0["text"] as? String } == ["Alpha beta", "wrap", "ped!"])
        #expect((paragraphs.last?["texts"] as? [[String: String]])?.compactMap { $0["text"] } == ["第二段。"])
        #expect(ocrPoints(in: region) == [["x": 0, "y": 0], ["x": 0.5, "y": 0], ["x": 0.5, "y": 0.8], ["x": 0, "y": 0.8]])
        #expect(ocrPoints(in: paragraphs[0])?.contains(["x": 0.5, "y": 0.4]) == true)
        #expect(ocrPoints(in: firstLines[0]) == [["x": 0, "y": 0], ["x": 0.45, "y": 0], ["x": 0, "y": 0.1], ["x": 0.45, "y": 0.1]])
        #expect(ocrPoints(in: firstLines[1]) == nil)

        let ordinary = try ocrResult(exercise("google-vision", category: "ocr", response: response,
                                                 queryOptions: ["wantsOCRLayout": false, "pixelWidth": 200, "pixelHeight": 100]))
        #expect(ordinary["regionInfos"] == nil)
        #expect((ordinary["texts"] as? [[String: String]])?.compactMap { $0["text"] } == ["Alpha  beta", "wrap", "ped!", "第二段。"])
        let bob = try ocrResult(exercise("google-vision", category: "ocr", response: response,
                                            queryOptions: ["pixelWidth": 200, "pixelHeight": 100]))
        #expect(bob["regionInfos"] != nil)
        let legacy = try ocrResult(exercise("google-vision", category: "ocr", response: response))
        #expect(legacy["regionInfos"] == nil)
    }

    @Test func visionFallsBackToCompletePlainTextForMissingOrMalformedHierarchy() throws {
        let word: [String: Any] = ["symbols": [["text": "first"]]]
        let valid: [String: Any] = ["paragraphs": [["words": [word]]]]
        let malformed: [String: Any] = ["paragraphs": [["words": [["symbols": [["text": 27]]]]]]]
        let pages: [[String: Any]] = [["blocks": [valid, malformed]]]
        let partial: [[String: Any]] = [["blocks": [valid]]]
        let variants: [[String: Any]] = [
            ["text": "first\nsecond"], ["text": "first\nsecond", "pages": pages],
            ["text": "first\nsecond", "pages": partial], ["text": "first\nsecond", "pages": "invalid"]
        ]
        for annotation in variants {
            let response = ["responses": [["fullTextAnnotation": annotation]]]
            let value = try ocrResult(exercise("google-vision", category: "ocr", response: response,
                                                  queryOptions: ["wantsOCRLayout": true]))
            #expect(value["regionInfos"] == nil)
            #expect((value["texts"] as? [[String: String]])?.compactMap { $0["text"] } == ["first", "second"])
        }
    }

    @Test func visionSkipsBadPositionsAndUsesQueryDimensionsWhenNeeded() throws {
        let pixelBox: [String: Any] = ["vertices": [[:], ["x": 120], ["x": 120, "y": 80], ["y": 80]]]
        let invalidBox: [String: Any] = ["vertices": [[:], ["x": -1], ["x": -1, "y": 80], ["y": 80]]]
        let first: [String: Any] = ["words": [["symbols": [["text": "first"]], "boundingBox": invalidBox]], "boundingBox": invalidBox]
        let second: [String: Any] = ["words": [["symbols": [["text": "second"]], "boundingBox": pixelBox]], "boundingBox": pixelBox]
        let block: [String: Any] = ["paragraphs": [first, second]]
        let response = ["responses": [["fullTextAnnotation": ["text": "first\nsecond", "pages": [["blocks": [block]]]]]]]
        let value = try ocrResult(exercise("google-vision", category: "ocr", response: response,
                                              queryOptions: ["wantsOCRLayout": true, "pixelWidth": 240, "pixelHeight": 160]))
        let region = try #require((value["regionInfos"] as? [[String: Any]])?.first)
        let paragraphs = try #require(region["paragraphInfos"] as? [[String: Any]])
        #expect(ocrPoints(in: paragraphs[0]) == nil)
        #expect(ocrPoints(in: paragraphs[1])?.contains(["x": 0.5, "y": 0.5]) == true)
        let unpositionedLine = try #require((paragraphs[0]["texts"] as? [[String: Any]])?.first)
        #expect(unpositionedLine["text"] as? String == "first")
        #expect(ocrPoints(in: unpositionedLine) == nil)
    }

    @Test func baiduOCRAuthenticatesThenSendsTheImageOnlyToThePositionedEndpoint() throws {
        let result = try exercise("baidu-ocr", category: "ocr", response: [:], key: "fixture+api",
                                  queryOptions: ["from": "ja", "pixelWidth": 200, "pixelHeight": 100, "wantsOCRLayout": false],
                                  secret: "fixture/secret=", imageBase64: "+/8=",
                                  replies: [["data": ["access_token": "temporary+token/="]],
                                            ["data": ["words_result": [["words": "第一行"], ["words": "第二行"]]]]])
        let requests = try #require(result["requests"] as? [[String: Any]])
        #expect(requests.count == 2)
        let token = try #require(requests.first)
        #expect(token["url"] as? String == "https://aip.baidubce.com/oauth/2.0/token")
        #expect(token["body"] as? String == "grant_type=client_credentials&client_id=fixture%2Bapi&client_secret=fixture%2Fsecret%3D")
        #expect(token["method"] as? String == "POST")
        let ocr = try #require(requests.last)
        #expect(ocr["url"] as? String == "https://aip.baidubce.com/rest/2.0/ocr/v1/general?access_token=temporary%2Btoken%2F%3D")
        #expect(ocr["body"] as? String == "image=%2B%2F8%3D&language_type=JAP")
        #expect(ocr["method"] as? String == "POST")
        for request in requests {
            #expect(request["header"] as? [String: String] == ["Content-Type": "application/x-www-form-urlencoded"])
        }
        #expect(result["supportsBoundingBox"] as? Bool == true)
        let value = try ocrResult(result)
        #expect(value["texts"] as? [[String: String]] == [["text": "第一行"], ["text": "第二行"]])
    }

    @Test func baiduOCRRetainsProviderParagraphsAndNormalizesValidTopLeftPositions() throws {
        let words: [[String: Any]] = [
            ["words": "First", "location": ["left": 0, "top": 0, "width": 40, "height": 10]],
            ["words": "line", "location": ["left": 15, "top": 20, "width": 50, "height": 10]],
            ["words": "Next.", "location": ["left": 199, "top": 55, "width": 25, "height": 10]]
        ]
        let groups: [[String: Any]] = [
            ["words_result_idx": [0, 1]],
            ["words_result_idx": [2], "vertexes_location": [["x": 1, "y": 55], ["x": 54, "y": 54],
                                                            ["x": 54, "y": 66], ["x": 0, "y": 66]]]
        ]
        let result = try baiduLayout(words: words, paragraphs: groups)
        let request = try #require(result["request"] as? [String: Any])
        #expect((request["body"] as? String)?.contains("language_type=CHN_ENG&paragraph=true&vertexes_location=true") == true)
        let value = try ocrResult(result)
        let region = try #require((value["regionInfos"] as? [[String: Any]])?.first)
        let paragraphs = try #require(region["paragraphInfos"] as? [[String: Any]])
        let first = try #require(paragraphs.first)
        let second = try #require(paragraphs.last)
        let lines = try #require(first["texts"] as? [[String: Any]])
        #expect(lines.compactMap { $0["text"] as? String } == ["First", "line"])
        #expect(ocrPoints(in: lines[0]) == [["x": 0, "y": 0], ["x": 0.2, "y": 0], ["x": 0.2, "y": 0.1], ["x": 0, "y": 0.1]])
        #expect(ocrPoints(in: first)?.contains(["x": 0.325, "y": 0.3]) == true)
        let next = try #require((second["texts"] as? [[String: Any]])?.first)
        #expect(next["text"] as? String == "Next.")
        #expect(ocrPoints(in: next) == nil)
        #expect(ocrPoints(in: second)?.contains(["x": 0, "y": 0.66]) == true)
    }

    @Test func baiduOCRFallsBackToAllLinesWhenParagraphIndicesAreIncompleteOrMalformed() throws {
        let words: [[String: Any]] = [
            ["words": "A", "location": ["left": 0, "top": 1, "width": 20, "height": 5]],
            ["words": "B", "location": ["left": -1, "top": 10, "width": 50, "height": 5]]
        ]
        let variants: [[[String: Any]]] = [
            [],
            [["words_result_idx": [0]]],
            [["words_result_idx": [0, 1]], ["words_result_idx": [1]]],
            [["words_result_idx": [0, 2]]],
            [["words_result_idx": ["0", "1"]]]
        ]
        for groups in variants {
            let value = try ocrResult(baiduLayout(words: words, paragraphs: groups))
            #expect(value["regionInfos"] == nil)
            let texts = try #require(value["texts"] as? [[String: Any]])
            #expect(texts.compactMap { $0["text"] as? String } == ["A", "B"])
            #expect(ocrPoints(in: texts[0])?.contains(["x": 0, "y": 0.01]) == true)
            #expect(ocrPoints(in: texts[1]) == nil)
        }
    }

    @Test func baiduOCRPreflightsAndKeepsSecretsOutOfFailures() throws {
        let empty: [String: Any] = [:]
        let missing = try exercise("baidu-ocr", category: "ocr", response: empty, secret: " ")
        let unsupported = try exercise("baidu-ocr", category: "ocr", response: empty, queryOptions: ["from": "ar"])
        let dimensions = try exercise("baidu-ocr", category: "ocr", response: empty,
                                      queryOptions: ["pixelWidth": 14, "pixelHeight": 200])
        let tooLarge = try exercise("baidu-ocr", category: "ocr", response: empty,
                                    imageBase64: String(repeating: "+", count: 2_700_000))
        let noImage = try exercise("baidu-ocr", category: "ocr", response: empty, imageBase64: "")
        for result in [missing, unsupported, dimensions, tooLarge, noImage] {
            #expect(result["error"] != nil)
            #expect(result["requestCount"] as? Int == 0)
        }
        let authErrors: [[String: Any]] = [
            ["data": ["error": "invalid_client", "error_description": "private fixture detail"]],
            ["data": ["access_token": "private fixture detail"]],
            ["status": 401, "data": ["error_description": "private fixture detail"]]
        ]
        for fixture in authErrors {
            let value = try exercise("baidu-ocr", category: "ocr", response: empty, replies: [fixture])
            let error = try #require(value["error"] as? String)
            #expect(error.contains("authenticate") && !error.contains("private fixture detail"))
            #expect(value["requestCount"] as? Int == 1)
        }
        let denied = try exercise("baidu-ocr", category: "ocr", response: empty,
                                  replies: [["data": ["access_token": "private_token"]],
                                            ["data": ["error_code": 17, "error_msg": "private_token and secret"]]])
        let error = try #require(denied["error"] as? String)
        #expect(error.contains("available quota") && !error.contains("private_token") && !error.contains("secret"))
        #expect(denied["requestCount"] as? Int == 2)
    }

    @Test func baiduOCRWorkerReportsPositionsOnlyWhenRequestedAndRequiresTheOCRHostGrant() throws {
        let package = try package(in: "baidu-ocr", helpers: ["service.js"])
        let wrongService = BobService(package: package, enabled: true, hosts: ["fanyi-api.baidu.com"])
        let inspection = try BobPluginWorker.evaluate(BobJob(service: wrongService, inspect: true), protocols: [BaiduOCRFixtureURLProtocol.self])
        #expect(inspection.supportsOCRBounds == true)
        #expect(inspection.hasValidation == false)
        func job(for service: BobService, layout: Bool) -> BobJob {
            var job = BobJob(service: service, inspect: false)
            job.image = Data([0xfb, 0xff])
            job.pixelWidth = 200
            job.pixelHeight = 100
            job.wantsOCRLayout = layout
            job.sessionOptions = ["key": "FAKE_TEST_KEY", "secret": "FAKE_TEST_SECRET"]
            return job
        }
        let forbidden = try BobPluginWorker.evaluate(job(for: wrongService, layout: true), protocols: [BaiduOCRFixtureURLProtocol.self])
        #expect(forbidden.error?.contains("HTTPS permission") == true)
        let allowed = BobService(package: package, enabled: true, hosts: ["aip.baidubce.com"])
        let plain = try BobPluginWorker.evaluate(job(for: allowed, layout: false), protocols: [BaiduOCRFixtureURLProtocol.self])
        #expect(plain.error == nil && plain.text == "fixture text" && plain.ocrLayout == nil)
        let structured = try BobPluginWorker.evaluate(job(for: allowed, layout: true), protocols: [BaiduOCRFixtureURLProtocol.self])
        #expect(structured.error == nil && structured.text == nil)
        let line = try #require(structured.ocrLayout?.regions?.first?.paragraphs.first?.lines.first)
        #expect(line.text == "fixture text")
        #expect(line.bounds?.minX == 0.0 && line.bounds?.minY == 0.0)
        #expect(line.bounds?.maxX == 0.2 && line.bounds?.maxY == 0.1)
    }

    private func baiduLayout(words: [[String: Any]], paragraphs: [[String: Any]]) throws -> [String: Any] {
        try exercise("baidu-ocr", category: "ocr", response: [:],
                     queryOptions: ["pixelWidth": 200, "pixelHeight": 100, "wantsOCRLayout": true],
                     replies: [["data": ["access_token": "temporary_fixture_token"]],
                               ["data": ["words_result": words, "paragraphs_result": paragraphs]]])
    }

    @Test func tencentTextTranslationSignsTheExactRequestAndKeepsLanguageAndTextProvenance() throws {
        let response = ["Response": ["Source": "zh_TW", "Target": "en", "TargetText": "Test\nA & B"]]
        let reply = try exercise("tencent-text-translation", response: response,
                                 key: "AKIDFixture", queryOptions: ["detectFrom": "zh-Hant", "to": "en-US", "text": "測試\nA & B"],
                                 secret: "fixture-secret-key", timestamp: 1_796_860_807,
                                 options: ["region": "ap-singapore", "project": "42", "token": "fixture-session"])
        let spec = try #require(reply["request"] as? [String: Any])
        let wire = try BobHTTPRequest.make(spec, hosts: ["tmt.tencentcloudapi.com"])
        #expect(wire.url?.absoluteString == "https://tmt.tencentcloudapi.com/")
        #expect(wire.httpMethod == "POST" && wire.timeoutInterval == 30)
        let body = try #require(wire.httpBody)
        #expect(String(decoding: body, as: UTF8.self) == #"{"SourceText":"測試\nA & B","Source":"zh-TW","Target":"en","ProjectId":42}"#)
        #expect(wire.value(forHTTPHeaderField: "X-TC-Action") == "TextTranslate")
        #expect(wire.value(forHTTPHeaderField: "X-TC-Version") == "2018-03-21")
        #expect(wire.value(forHTTPHeaderField: "X-TC-Timestamp") == "1796860807")
        #expect(wire.value(forHTTPHeaderField: "X-TC-Region") == "ap-singapore")
        #expect(wire.value(forHTTPHeaderField: "X-TC-Token") == "fixture-session")
        let authorization = try #require(wire.value(forHTTPHeaderField: "Authorization"))
        // Golden TC3 signature calculated independently using Python hashlib and hmac.
        #expect(authorization == "TC3-HMAC-SHA256 Credential=AKIDFixture/2026-12-10/tmt/tc3_request, " +
                "SignedHeaders=content-type;host;x-tc-action, Signature=092f86a809317039655597682d9f7312e0292c9d4713f889b81f90b6b04a3278")
        #expect(!authorization.contains("fixture-secret-key"))
        #expect(reply["requestCount"] as? Int == 1 && reply["cancelSignalPassed"] as? Bool == true)
        let envelope = try #require(reply["value"] as? [String: Any])
        let result = try #require(envelope["result"] as? [String: Any])
        #expect(result["from"] as? String == "zh-Hant" && result["to"] as? String == "en-US")
        #expect(try chatResult(reply) == ["format": "plain", "text": "Test\nA & B"])
    }

    @Test func tencentTextTranslationValidatesItsLanguagePairsAndCharacterLimitBeforeSending() throws {
        let folder = "tencent-text-translation"
        let options = ["region": "ap-guangzhou"]
        let response = ["Response": ["Source": "en", "Target": "hi", "TargetText": "Translated"]]
        let withinLimit = String(repeating: "🧩", count: 5999)
        let valid = try exercise(folder, response: response, queryOptions: ["text": withinLimit, "from": "en", "to": "hi"], options: options)
        #expect(valid["requestCount"] as? Int == 1)
        let spec = try #require(valid["request"] as? [String: Any])
        let wire = try BobHTTPRequest.make(spec, hosts: ["tmt.tencentcloudapi.com"])
        let body = try #require(wire.httpBody)
        let payload = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(payload["SourceText"] as? String == withinLimit && payload["ProjectId"] as? Int == 0)
        #expect(wire.value(forHTTPHeaderField: "X-TC-Token") == nil)

        let checks: [([String: Any], [String: String], String)] = [
            (["text": withinLimit + "a", "from": "en", "to": "hi"], options, "6,000 characters"),
            (["from": "hi", "to": "fr"], options, "language pair"),
            (["from": "zh-Hans", "to": "zh-CN"], options, "language pair"),
            (["from": "auto", "detectFrom": "und"], options, "Select a source language"),
            (["from": "en"], ["region": "fake-region"], "Choose a region"),
            (["from": "en"], ["region": "ap-guangzhou", "project": "-1"], "project ID"),
            (["from": "en"], ["region": "ap-guangzhou", "token": "bad\nheader"], "session token")
        ]
        for (query, settings, message) in checks {
            let result = try exercise(folder, response: response, queryOptions: query, options: settings)
            #expect((result["error"] as? String)?.contains(message) == true)
            #expect(result["requestCount"] as? Int == 0)
        }
    }

    @Test func tencentTextTranslationDistinguishesLegacyAccessFromLanguageRateAndCredentialErrors() throws {
        let folder = "tencent-text-translation"
        let options = ["region": "ap-guangzhou"]
        let variants = [
            (200, "ActionOffline", "Check legacy service access"),
            (200, "AuthFailure.SignatureFailure", "credentials and service permissions"),
            (403, "", "credentials and service permissions"),
            (200, "UnsupportedOperation.UnSupportedTargetLanguage", "language pair"),
            (200, "UnsupportedOperation.TextTooLong", "6,000 characters"),
            (200, "LimitExceeded.LimitedAccessFrequency", "rate-limited"),
            (429, "", "rate-limited"),
            (200, "FailedOperation.UserNotRegistered", "activation and available quota"),
            (500, "", "could not translate")
        ]
        for (status, code, expected) in variants {
            let response = ["Response": ["Error": ["Code": code, "Message": "private provider detail"]]]
            let result = try exercise(folder, response: response, queryOptions: ["from": "en"], status: status, options: options)
            let message = try #require(result["error"] as? String)
            #expect(message.contains(expected) && !message.contains("private provider detail"))
            #expect(result["requestCount"] as? Int == 1 && result["value"] == nil)
        }
        let mismatched = ["Response": ["Source": "en", "Target": "fr", "TargetText": "Fixture"]]
        let wrongTarget = try exercise(folder, response: mismatched, queryOptions: ["from": "en"], options: options)
        #expect(wrongTarget["error"] as? String == "The provider returned an unexpected target language.")
    }

    @Test func installedTencentTextTranslationUsesItsGrantAndKeepsCredentialsOutOfTheServiceFile() async throws {
        let adapter = try package(in: "tencent-text-translation", helpers: ["service.js", "crypto-js.js", "tencent-cloud.js"])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("services.json")
        let store = BobPluginStore(file: file)
        try await store.installNew(adapter)
        let options = ["key": "AKIDFixture", "secret": "fixture-secret-key", "token": "fixture-session", "project": "7", "region": "ap-singapore"]
        for host in ["ocr.tencentcloudapi.com", "tmt.tencentcloudapi.com"] {
            try await store.configure(id: adapter.id, version: adapter.info.version, enabled: true, options: options, hosts: [host])
            var job = try await store.runnable(id: adapter.id, kind: .translate)
            job.text = "這是一段合成文字。"
            job.from = "auto"
            job.detectFrom = "zh-Hant"
            job.to = "en"
            let reply = try BobPluginWorker.evaluate(job, protocols: [TencentTextTranslationFixture.self])
            if host == "ocr.tencentcloudapi.com" {
                #expect(reply.error?.contains("HTTPS permission") == true && reply.text == nil)
            } else {
                #expect(reply.error == nil && reply.text == "Synthetic translation.")
                #expect(reply.sourceLanguage == "zh-Hant" && reply.targetLanguage == "en")
            }
        }
        let serialized = try String(contentsOf: file, encoding: .utf8)
        #expect(!serialized.contains("AKIDFixture") && !serialized.contains("fixture-secret-key") && !serialized.contains("fixture-session"))
    }

    @Test func tencentOCRSignsTheExactJSONBytesWithTC3() throws {
        let reply = try exercise("tencent-ocr", category: "ocr",
                                 response: ["Response": ["TextDetections": [["DetectedText": "fixture"]]]],
                                 key: "AKIDFixture", secret: "fixture-secret-key", imageBase64: "+/8=", timestamp: 1_796_860_807)
        let spec = try #require(reply["request"] as? [String: Any])
        let wire = try BobHTTPRequest.make(spec, hosts: ["ocr.tencentcloudapi.com"])
        #expect(wire.url?.absoluteString == "https://ocr.tencentcloudapi.com/")
        #expect(wire.httpMethod == "POST")
        #expect(wire.timeoutInterval == 25)
        let body = try #require(wire.httpBody)
        #expect(String(decoding: body, as: UTF8.self) == #"{"ImageBase64":"+/8="}"#)
        #expect(wire.value(forHTTPHeaderField: "Content-Type") == "application/json; charset=utf-8")
        #expect(wire.value(forHTTPHeaderField: "X-TC-Action") == "GeneralAccurateOCR")
        #expect(wire.value(forHTTPHeaderField: "X-TC-Version") == "2018-11-19")
        #expect(wire.value(forHTTPHeaderField: "X-TC-Timestamp") == "1796860807")
        #expect(wire.value(forHTTPHeaderField: "X-TC-Region") == nil)
        let payloadHash = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
        #expect(payloadHash == "03ac71d81c9cadfd05308430d67daf1803416860c41fb2d41e64f06668cef5cb")
        let authorization = try #require(wire.value(forHTTPHeaderField: "Authorization"))
        // Golden TC3 signature calculated independently using Python hashlib and hmac.
        #expect(authorization == "TC3-HMAC-SHA256 Credential=AKIDFixture/2026-12-10/ocr/tc3_request, " +
                "SignedHeaders=content-type;host;x-tc-action, Signature=138e1d726cc72de85dcc8813d0cf4f405eafdcdabe4dee7cefa6bb8a66ab551c")
        #expect(!authorization.contains("fixture-secret-key"))
        #expect(reply["requestCount"] as? Int == 1)
        #expect(reply["cancelSignalPassed"] as? Bool == true)
        #expect(try ocrResult(reply)["texts"] as? [[String: String]] == [["text": "fixture"]])
    }

    @Test func tencentOCRUsesOriginalImagePolygonsAndProviderParagraphOrder() throws {
        let first = tencentLine("First", paragraph: #"{"Parag":{"ParagNo":7}}"#,
                                polygon: [["X": 0, "Y": 0], ["X": 40, "Y": 5], ["X": 38, "Y": 24], ["X": 0, "Y": 20]])
        let second = tencentLine("line", paragraph: #"{"Parag":{"ParagNo":7}}"#,
                                 polygon: [["X": 10, "Y": 30], ["X": 10, "Y": 40], ["X": 70, "Y": 40], ["X": 70, "Y": 30]])
        let next = tencentLine("Next.", paragraph: #"{"Parag":{"ParagNo":8}}"#,
                               polygon: [["X": 199, "Y": 55], ["X": 201, "Y": 55], ["X": 201, "Y": 66], ["X": 199, "Y": 66]])
        let items = [first, second, next]
        let reply = try tencentLayout(items)
        #expect(reply["supportsBoundingBox"] as? Bool == true)
        #expect(Set(reply["languages"] as? [String] ?? []) == ["auto", "en", "zh-Hans", "zh-Hant"])
        let value = try ocrResult(reply)
        let region = try #require((value["regionInfos"] as? [[String: Any]])?.first)
        let paragraphs = try #require(region["paragraphInfos"] as? [[String: Any]])
        #expect(paragraphs.count == 2)
        let lines = try #require(paragraphs[0]["texts"] as? [[String: Any]])
        #expect(lines.compactMap { $0["text"] as? String } == ["First", "line"])
        #expect(ocrPoints(in: lines[0]) == [["x": 0, "y": 0], ["x": 0.2, "y": 0.05], ["x": 0.19, "y": 0.24], ["x": 0, "y": 0.2]])
        #expect(ocrPoints(in: paragraphs[0])?.contains(["x": 0.35, "y": 0.4]) == true)
        let last = try #require((paragraphs[1]["texts"] as? [[String: Any]])?.first)
        #expect(last["text"] as? String == "Next.")
        #expect(ocrPoints(in: last) == nil && ocrPoints(in: paragraphs[1]) == nil)

        let plain = try ocrResult(tencentLayout(items, wantsLayout: false))
        #expect(plain["regionInfos"] == nil)
        #expect(plain["texts"] as? [[String: String]] == [["text": "First"], ["text": "line"], ["text": "Next."]])
    }

    @Test func tencentOCRRetainsFlatTextWithIncompleteParagraphsAndRejectsBadPolygons() throws {
        let clockwise = [["X": 0, "Y": 0], ["X": 20, "Y": 0], ["X": 20, "Y": 10], ["X": 0, "Y": 10]]
        let crossed = [clockwise[0], clockwise[2], clockwise[1], clockwise[3]]
        let duplicate = [clockwise[0], clockwise[1], clockwise[1], clockwise[3]]
        let variants = [("{}", "invalid"), (#"{"Parag":{"ParagNo":"7"}}"#, "{}"),
                        (#"{"Parag":{"ParagNo":8}}"#, #"{"Parag":{"ParagNo":7}}"#)]
        for (second, third) in variants {
            let rows = [
                tencentLine("A", paragraph: #"{"Parag":{"ParagNo":7}}"#, polygon: clockwise),
                tencentLine("B", paragraph: second, polygon: crossed),
                tencentLine("C", paragraph: third, polygon: duplicate)
            ]
            let output = try ocrResult(tencentLayout(rows))
            #expect(output["regionInfos"] == nil)
            let lines = try #require(output["texts"] as? [[String: Any]])
            #expect(lines.compactMap { $0["text"] as? String } == ["A", "B", "C"])
            #expect(ocrPoints(in: lines[0]) != nil)
            #expect(ocrPoints(in: lines[1]) == nil && ocrPoints(in: lines[2]) == nil)
        }
    }

    @Test func tencentOCRStopsOnPreflightAndReportsOnlySafeProviderErrors() throws {
        let empty: [String: Any] = [:]
        let missing = try exercise("tencent-ocr", category: "ocr", response: empty, secret: "")
        let badID = try exercise("tencent-ocr", category: "ocr", response: empty, key: "fixture\r\ninvalid")
        let unsupported = try exercise("tencent-ocr", category: "ocr", response: empty, queryOptions: ["from": "ja"])
        let missingImage = try exercise("tencent-ocr", category: "ocr", response: empty, imageBase64: "")
        let tooLarge = try exercise("tencent-ocr", category: "ocr", response: empty, imageBase64: String(repeating: "A", count: 8 * 1024 * 1024))
        for value in [missing, badID, unsupported, missingImage, tooLarge] {
            #expect(value["error"] != nil)
            #expect(value["requestCount"] as? Int == 0)
        }
        let variants = [
            (200, "AuthFailure.SignatureFailure", "OCR permissions"),
            (200, "FailedOperation.EngineRecognizeTimeout", "timed out"),
            (200, "FailedOperation.ImageNoText", "No text"),
            (200, "ResourceUnavailable.ResourcePackageRunOut", "available quota"),
            (403, "private provider detail", "OCR permissions"),
            (429, "private provider detail", "rate-limited"),
            (500, "private provider detail", "could not recognize")
        ]
        for (status, code, expected) in variants {
            let upstream = ["Response": ["Error": ["Code": code, "Message": "private provider detail"]]]
            let value = try exercise("tencent-ocr", category: "ocr", response: upstream, status: status)
            let error = try #require(value["error"] as? String)
            #expect(error.contains(expected) && !error.contains("private provider detail"))
            #expect(value["requestCount"] as? Int == 1 && value["value"] == nil)
        }
        let noLines = try tencentLayout([])
        #expect(noLines["error"] as? String == "No text was detected.")
    }

    @Test func tencentOCRWorkerChecksTheHostGrantAndHandlesTransportTimeout() throws {
        let package = try package(in: "tencent-ocr", helpers: ["service.js", "crypto-js.js", "tencent-cloud.js"])
        let wrongHost = BobService(package: package, enabled: true, hosts: ["aip.baidubce.com"])
        let inspection = try BobPluginWorker.evaluate(BobJob(service: wrongHost, inspect: true), protocols: [TencentOCRFixtureURLProtocol.self])
        #expect(inspection.supportsOCRBounds == true && inspection.hasValidation == false)
        let denied = try BobPluginWorker.evaluate(tencentJob(wrongHost, id: "AKIDFixtureTimeout"), protocols: [TencentOCRFixtureURLProtocol.self])
        #expect(denied.error?.contains("HTTPS permission") == true && denied.text == nil)
        let allowed = BobService(package: package, enabled: true, hosts: ["ocr.tencentcloudapi.com"])
        let timedOut = try BobPluginWorker.evaluate(tencentJob(allowed, id: "AKIDFixtureTimeout"), protocols: [TencentOCRFixtureURLProtocol.self])
        #expect(timedOut.error == "Tencent Cloud OCR timed out." && timedOut.text == nil)
    }

    @Test func tencentOCRWorkerCancelsAnOutstandingImageRequest() throws {
        let package = try package(in: "tencent-ocr", helpers: ["service.js", "crypto-js.js", "tencent-cloud.js"])
        let allowed = BobService(package: package, enabled: true, hosts: ["ocr.tencentcloudapi.com"])
        let deadline = ContinuousClock.now + .seconds(3)
        var started = false
        do {
            let reply = try BobPluginWorker.evaluate(tencentJob(allowed, id: "AKIDFixtureCancel"),
                                                     protocols: [TencentOCRFixtureURLProtocol.self], cancelled: {
                if !started {
                    started = TencentOCRFixtureURLProtocol.started.wait(timeout: .now()) == .success
                }
                return started || ContinuousClock.now >= deadline
            })
            #expect(reply.error == "Tencent Cloud OCR was canceled." && reply.text == nil)
        } catch is CancellationError {
            // The worker can observe cancellation before the JavaScript continuation resumes.
        }
        #expect(started)
        #expect(TencentOCRFixtureURLProtocol.stopped.wait(timeout: .now() + 2) == .success)
    }

    @Test func tencentSpeechSignsTextToVoiceAndReturnsTheRequestedWAV() throws {
        let value = try tencentSpeech(
            query: ["text": "Hello", "lang": "en-US"], timestamp: 1_796_860_807,
            response: ["Audio": tencentFixtureWave, "SessionId": "$echo"]
        )
        let spec = try #require(value["request"] as? [String: Any])
        let request = try BobHTTPRequest.make(spec, hosts: ["tts.tencentcloudapi.com"])
        #expect(request.url?.absoluteString == "https://tts.tencentcloudapi.com/")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json; charset=utf-8")
        #expect(request.value(forHTTPHeaderField: "X-TC-Action") == "TextToVoice")
        #expect(request.value(forHTTPHeaderField: "X-TC-Version") == "2019-08-23")
        #expect(request.value(forHTTPHeaderField: "X-TC-Timestamp") == "1796860807")
        #expect(request.value(forHTTPHeaderField: "X-TC-Region") == nil)
        let authorization = try #require(request.value(forHTTPHeaderField: "Authorization"))
        // Golden TC3 signature calculated independently using Python hashlib and hmac.
        #expect(authorization == "TC3-HMAC-SHA256 Credential=AKIDFixture/2026-12-10/tts/tc3_request, " +
                "SignedHeaders=content-type;host;x-tc-action, Signature=59c59e1a0e9cd0dc1a6095f933a5adf3e7d7d24143afff43cd3dc2716cafa158")
        let payload = try tencentSpeechPayload(value)
        #expect(Set(payload.keys) == ["Text", "SessionId", "VoiceType", "PrimaryLanguage", "SampleRate", "Codec"])
        #expect(payload["Text"] as? String == "Hello")
        #expect(payload["VoiceType"] as? Int == 101050 && payload["PrimaryLanguage"] as? Int == 2)
        #expect(payload["SampleRate"] as? Int == 16000 && payload["Codec"] as? String == "wav")
        #expect(payload["SessionId"] as? String == "01020301010203020102030301020304")
        let result = try #require((value["value"] as? [String: Any])?["result"] as? [String: String])
        #expect(result == ["type": "base64", "value": tencentFixtureWave])
        #expect(value["requestCount"] as? Int == 1)
    }

    @Test func tencentSpeechMatchesLanguageToVoiceAndChecksVoiceSampleRateAndFormat() throws {
        let fixtures: [(String, [String: String], Int, Int, Int)] = [
            ("zh-Hant", [:], 101001, 1, 16000),
            ("yue", ["sampleRate": "8000"], 101019, 1, 8000),
            ("en-GB", ["voice": "501000", "sampleRate": "24000", "audioFormat": "mp3"], 501000, 2, 24000)
        ]
        let mp3 = Data([0x49, 0x44, 0x33, 4, 0, 0, 0, 0, 0, 0, 0xff, 0xf3, 0x84, 0xc4]).base64EncodedString()
        for (lang, options, voice, primary, rate) in fixtures {
            let expectedAudio = options["audioFormat"] == "mp3" ? mp3 : tencentFixtureWave
            let value = try tencentSpeech(query: ["lang": lang], options: options,
                                          response: ["Audio": expectedAudio, "SessionId": "$echo"])
            let payload = try tencentSpeechPayload(value)
            #expect(payload["VoiceType"] as? Int == voice && payload["PrimaryLanguage"] as? Int == primary)
            #expect(payload["SampleRate"] as? Int == rate)
            let result = try #require((value["value"] as? [String: Any])?["result"] as? [String: String])
            #expect(result["value"] == expectedAudio)
            #expect((value["languages"] as? [String])?.contains("yue") == (options["voice"] == nil))
        }
        let rejected: [([String: Any], [String: String], String)] = [
            (["lang": "en"], ["voice": "101019"], "speech language"),
            (["lang": "en"], ["sampleRate": "24000"], "sample rate"),
            (["lang": "en"], ["audioFormat": "pcm"], "WAV or MP3"),
            (["lang": "fr"], [:], "speech language"),
            (["lang": "en", "text": " "], [:], "Enter text"),
            (["lang": "en", "text": String(repeating: "A", count: 501)], [:], "Shorten"),
            (["lang": "zh-Hans", "text": String(repeating: "字", count: 151)], [:], "Shorten")
        ]
        for (query, options, error) in rejected {
            let value = try tencentSpeech(query: query, options: options, response: [:])
            #expect(value["requestCount"] as? Int == 0)
            #expect((value["error"] as? String)?.localizedCaseInsensitiveContains(error) == true)
        }
    }

    @Test func tencentSpeechRejectsProviderErrorsAndMismatchedAudioWithoutRetrying() throws {
        let fixtures: [([String: Any], Int, [String: String], String)] = [
            (["Audio": tencentFixtureWave, "SessionId": "another-request"], 200, [:], "invalid or unexpected audio"),
            (["Audio": "%%%invalid%%%", "SessionId": "$echo"], 200, [:], "invalid or unexpected audio"),
            (["Audio": tencentFixtureWave, "SessionId": "$echo"], 200, ["audioFormat": "mp3"], "invalid or unexpected audio"),
            (["Error": ["Code": "AuthFailure.SecretIdNotFound", "Message": "private fixture"]], 200, [:], "credentials"),
            (["Error": ["Code": "InvalidParameterValue.AppIdNotRegistered", "Message": "private fixture"]], 200, [:], "service activation"),
            (["Error": ["Code": "RequestLimitExceeded", "Message": "private fixture"]], 429, [:], "rate-limited")
        ]
        for (response, status, options, error) in fixtures {
            let value = try tencentSpeech(options: options, response: response, status: status)
            let message = try #require(value["error"] as? String)
            #expect(message.contains(error) && !message.contains("private fixture"))
            #expect(value["value"] == nil && value["requestCount"] as? Int == 1)
        }
    }

    @Test func tencentSpeechWorkerRequiresItsOwnHostAndDecodesPlayableAudio() throws {
        let package = try package(in: "tencent-speech", helpers: ["service.js", "crypto-js.js", "tencent-cloud.js"])
        let wrong = BobService(package: package, enabled: true, hosts: ["ocr.tencentcloudapi.com"])
        let inspection = try BobPluginWorker.evaluate(BobJob(service: wrong, inspect: true), protocols: [TencentSpeechFixtureURLProtocol.self])
        #expect(inspection.hasValidation == false && inspection.languages?.contains("yue") == true)
        func makeJob(_ service: BobService) -> BobJob {
            var job = BobJob(service: service, inspect: false)
            job.text = "Hello"
            job.detectFrom = "en"
            job.sessionOptions = ["key": "AKIDFixture", "secret": "fixture-secret-key"]
            return job
        }
        let denied = try BobPluginWorker.evaluate(makeJob(wrong), protocols: [TencentSpeechFixtureURLProtocol.self])
        #expect(denied.error?.contains("HTTPS permission") == true && denied.audio == nil)
        let allowed = BobService(package: package, enabled: true, hosts: ["tts.tencentcloudapi.com"])
        let spoken = try BobPluginWorker.evaluate(makeJob(allowed), protocols: [TencentSpeechFixtureURLProtocol.self])
        #expect(spoken.error == nil && spoken.audio == Data(base64Encoded: tencentFixtureWave))
    }

    private func tencentSpeech(query: [String: Any] = [:], timestamp: Int = 0,
                               options: [String: String] = [:], response: [String: Any], status: Int = 200) throws -> [String: Any] {
        try exercise("tencent-speech", category: "tts", response: ["Response": response],
                     key: "AKIDFixture", queryOptions: query, status: status, secret: "fixture-secret-key",
                     timestamp: timestamp, options: options)
    }

    private func tencentSpeechPayload(_ value: [String: Any]) throws -> [String: Any] {
        let json = try #require((value["request"] as? [String: Any])?["body"] as? String)
        return try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    private func tencentLine(_ text: String, paragraph: String, polygon: [[String: Int]]) -> [String: Any] {
        ["DetectedText": text, "AdvancedInfo": paragraph, "Polygon": polygon, "ItemPolygon": ["X": 1, "Y": 1, "Width": 20, "Height": 20]]
    }

    private func tencentLayout(_ detections: [[String: Any]], wantsLayout: Bool = true) throws -> [String: Any] {
        try exercise("tencent-ocr", category: "ocr", response: ["Response": ["TextDetections": detections]],
                     queryOptions: ["pixelWidth": 200, "pixelHeight": 100, "wantsOCRLayout": wantsLayout])
    }

    private func tencentJob(_ service: BobService, id: String) -> BobJob {
        var job = BobJob(service: service, inspect: false)
        job.image = Data([0xfb, 0xff])
        job.pixelWidth = 200
        job.pixelHeight = 100
        job.sessionOptions = ["key": id, "secret": "fixture-secret-key"]
        return job
    }

    private func ocrResult(_ envelope: [String: Any]) throws -> [String: Any] {
        try #require((envelope["value"] as? [String: Any])?["result"] as? [String: Any])
    }

    private func ocrPoints(in item: [String: Any]) -> [[String: Double]]? {
        (item["boundingBox"] as? [String: Any])?["points"] as? [[String: Double]]
    }

}

private final class YoudaoAzureFixture: URLProtocol, @unchecked Sendable {
    static let audio = Data([0x49, 0x44, 0x33, 4, 0, 0, 0, 0, 0, 0, 0xff, 0xf3, 0x64, 0xc4])
    static var ocr: [String: Any] { recognized("UP") }

    static func recognized(_ orientation: String) -> [String: Any] {
        ["errorCode": "0", "Result": ["orientation": orientation, "regions": [
            ["boundingBox": "10,10,100,10,100,50,10,50", "lines": [
                ["text": "First", "boundingBox": "10,10,40,10,40,20,10,20"],
                ["text": "Second", "boundingBox": "20,25,201,25,201,40,20,40"]]],
            ["lines": [["text": "Third"]]]
        ]]]
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return }
        let payload: Data
        let mime: String
        switch (url.host, url.path) {
        case ("openapi.youdao.com", "/ocrapi"):
            payload = (try? JSONSerialization.data(withJSONObject: Self.ocr)) ?? Data()
            mime = "application/json"
        case ("westeurope.tts.speech.microsoft.com", "/cognitiveservices/v1"):
            payload = Self.audio
            mime = "audio/mpeg"
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": mime]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse)); return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: payload)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class BaiduOCRFixtureURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url, url.host == "aip.baidubce.com", request.httpMethod == "POST" else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let json: String
        switch (url.path, url.query) {
        case ("/oauth/2.0/token", nil):
            json = #"{"access_token":"fixture-token"}"#
        case ("/rest/2.0/ocr/v1/general", "access_token=fixture-token"):
            json = #"{"words_result":[{"words":"fixture text","location":{"left":0,"top":0,"width":40,"height":10}}],"paragraphs_result":[{"words_result_idx":[0]}]}"#
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class TencentOCRFixtureURLProtocol: URLProtocol, @unchecked Sendable {
    static let started = DispatchSemaphore(value: 0)
    static let stopped = DispatchSemaphore(value: 0)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard request.url?.absoluteString == "https://ocr.tencentcloudapi.com/",
              request.value(forHTTPHeaderField: "X-TC-Action") == "GeneralAccurateOCR",
              let authorization = request.value(forHTTPHeaderField: "Authorization") else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        if authorization.contains("Credential=AKIDFixtureCancel/") {
            Self.started.signal()
        } else {
            client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
        }
    }

    override func stopLoading() {
        if request.value(forHTTPHeaderField: "Authorization")?.contains("Credential=AKIDFixtureCancel/") == true {
            Self.stopped.signal()
        }
    }
}

private final class LocalListFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url, url.host == "127.0.0.1", url.query == nil, request.httpMethod == "GET",
              request.httpBody == nil, request.httpBodyStream == nil else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        if url.port == 43122 { return }
        let token = request.value(forHTTPHeaderField: "Authorization")
        let body: String
        switch (url.path, token) {
        case ("/api/tags", nil): body = #"{"models":[{"name":"qwen3:8b"},{"name":"hidden:cloud"}]}"#
        case ("/v1/models", "Bearer synthetic-token"): body = #"{"data":[{"id":"model/one"},{"id":"model/two"}]}"#
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: url.port == 43121 ? 401 : 200, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class LocalModelFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, url.host == "127.0.0.1", url.port == 43210,
              request.value(forHTTPHeaderField: "Authorization") == "Bearer local-fixture-token",
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                             headerFields: ["Content-Type": "application/json"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let json: String
        switch (request.httpMethod, url.path) {
        case ("GET", "/v1/models"): json = #"{"data":[{"id":"fixture"}]}"#
        case ("POST", "/v1/chat/completions"):
            json = #"{"choices":[{"finish_reason":"stop","message":{"content":"Fixture translation"}}]}"#
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class VolcengineFixture: URLProtocol, @unchecked Sendable {
    static let speechURL = "https://openspeech.bytedance.com/api/v3/tts/unidirectional/sse"
    static let speechAudio = {
        // Silent 24 kHz mono MPEG-2 Layer III frames with no ID3 tag.
        let frame = [UInt8(0xff), 0xf3, 0x84, 0xc4] + Array(repeating: UInt8(0), count: 188)
        return Data(Array(repeating: frame, count: 12).joined())
    }()

    static var speechEvents: [String] {
        let first = speechAudio.prefix(113).base64EncodedString(), second = speechAudio.dropFirst(113).base64EncodedString()
        return ["event: 352\r\ndata: {\"code\":0,\"data\":\"\(first)\"}\r\n\r\n",
                "event: 351\ndata: {\"code\":0,\"data\":null,\"sentence\":{\"text\":\"语音\"}}\n\n",
                "event: 352\ndata: {\"code\":0,\"data\":\"\(second)\"}\n\n",
                "event: 152\ndata: {\"code\":20000000,\"data\":null}\n\n"]
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        if let url = request.url, url.absoluteString == Self.speechURL {
            guard request.value(forHTTPHeaderField: "X-Api-Key") == "FAKE_TEST_KEY",
                  request.value(forHTTPHeaderField: "X-Api-Resource-Id") == "seed-tts-2.0",
                  let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                 headerFields: ["Content-Type": "text/event-stream"]) else {
                client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for event in Self.speechEvents { client?.urlProtocol(self, didLoad: Data(event.utf8)) }
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        guard let url = request.url, url.absoluteString == "https://visual.volcengineapi.com/?Action=MultiLanguageOCR&Version=2022-08-31",
              request.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded",
              request.value(forHTTPHeaderField: "Authorization")?.contains("/cn-north-1/cv/request") == true,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                             headerFields: ["Content-Type": "application/json"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let json = #"{"code":10000,"data":{"ocr_infos":[{"text":"Fixture text","rect":[[128,64],[256,64],[256,128],[128,128]]}]}}"#
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private let tencentFixtureWave = "UklGRigAAABXQVZFZm10IBAAAAABAAEAgD4AAAB9AAACABAAZGF0YQQAAAAAAP8A"

private final class TencentSpeechFixtureURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, url.absoluteString == "https://tts.tencentcloudapi.com/",
              request.httpMethod == "POST", request.value(forHTTPHeaderField: "X-TC-Action") == "TextToVoice",
              let payload = try? JSONSerialization.jsonObject(with: requestBody()) as? [String: Any],
              let sessionId = payload["SessionId"] as? String,
              let json = try? JSONSerialization.data(withJSONObject: ["Response": ["Audio": tencentFixtureWave, "SessionId": sessionId]])
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: json)
        client?.urlProtocolDidFinishLoading(self)
    }

    private func requestBody() -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var bytes = [UInt8](repeating: 0, count: 4096)
        let count = stream.read(&bytes, maxLength: bytes.count)
        return count > 0 ? Data(bytes.prefix(count)) : Data()
    }
}

extension BundledServiceTests {
    @Test func tencentHYMT3UsesTheDedicatedMachineTranslationEndpoint() throws {
        let folder = "tencent-hy-mt3-translation"
        let response = ["choices": [["finish_reason": "stop", "message": ["content": "*保留原样*\n下一段"]]]]
        let automatic = try exercise(folder, response: response, model: "hy-mt3-plus",
                                     queryOptions: ["from": "auto", "to": "zh-Hant"])
        let request = try #require(automatic["request"] as? [String: Any])
        #expect(request["url"] as? String == "https://tokenhub.tencentmaas.com/v1/api/translations")
        #expect(request["header"] as? [String: String] == ["Authorization": "Bearer FAKE_TEST_KEY", "Content-Type": "application/json"])
        #expect(automatic["cancelSignalPassed"] as? Bool == true)
        #expect(automatic["requestCount"] as? Int == 1)
        let body = try #require(request["body"] as? [String: Any])
        #expect(Set(body.keys) == ["model", "text", "target", "stream"])
        #expect(body["target"] as? String == "zh-TR")
        #expect(body["text"] as? String == "A & 好")
        #expect(body["stream"] as? Bool == false)
        let result = try #require((automatic["value"] as? [String: Any])?["result"] as? [String: Any])
        #expect(result["from"] == nil)
        #expect(result["to"] as? String == "zh-Hant")
        #expect(try chatResult(automatic) == ["format": "plain", "text": "*保留原样*\n下一段"])

        for (from, to, source, target) in [("zh-Hans", "yue", "zh", "yue"), ("en-GB", "pt-BR", "en", "pt"),
                                           ("fil", "ml", "fil", "ml"), ("pa", "zh-Hant", "pa", "zh-TR")] {
            let translated = try exercise(folder, response: response, model: "hy-mt3-pro", queryOptions: ["from": from, "to": to])
            let request = try #require(translated["request"] as? [String: Any])
            let body = try #require(request["body"] as? [String: Any])
            #expect(body["source"] as? String == source && body["target"] as? String == target)
        }
    }

    @Test func tencentHYMT3BlocksInvalidRequestsAndRejectsIncompleteOrOversizedOutput() throws {
        let folder = "tencent-hy-mt3-translation"
        let preflight: [([String: Any], String)] = [
            (["from": "en-US", "to": "en-GB"], "different"),
            (["from": "tl", "to": "en"], "supported"),
            (["from": "auto", "to": "auto"], "specific target"),
            (["text": String(repeating: "中", count: 5_462)], "16 KB")
        ]
        for (query, expected) in preflight {
            let fixture = try exercise(folder, response: [:], model: "hy-mt3-plus", queryOptions: query)
            #expect(fixture["requestCount"] as? Int == 0)
            #expect((fixture["error"] as? String)?.contains(expected) == true)
        }
        let failures: [([String: Any], Int, String)] = [
            (["error": ["message": "private fixture detail"]], 401, "API key"),
            (["error": ["message": "private fixture detail"]], 429, "rate-limited"),
            (["choices": [["finish_reason": "sensitive", "message": ["content": "private fixture detail"]]]], 200, "refused"),
            (["choices": [["finish_reason": "length", "message": ["content": "private fixture detail"]]]], 200, "token limit"),
            (["choices": [["message": ["content": "private fixture detail"]]]], 200, "did not complete"),
            (["choices": [["finish_reason": "stop", "message": ["content": String(repeating: "中", count: 10_923)]]]], 200, "32 KB")
        ]
        for (response, status, expected) in failures {
            let fixture = try exercise(folder, response: response, model: "hy-mt3-lite", status: status)
            let message = try #require(fixture["error"] as? String)
            #expect(message.contains(expected) && !message.contains("private fixture detail"))
            #expect(fixture["requestCount"] as? Int == 1 && fixture["value"] == nil)
        }
    }

    @Test func tencentImageTranslationSignsTheSelectedRegionAndReturnsTheRenderedImage() throws {
        let fixture = ["Response": ["Data": "aW1n", "Target": "zh-TW", "SourceText": "Hello", "TargetText": "你好"]]
        let result = try exercise("tencent-image-translation", category: "imageTranslate", response: fixture,
                                  key: "AKIDFixture", queryOptions: ["to": "zh-Hant"], secret: "fixture-secret-key",
                                  timestamp: 1_767_225_600, options: ["region": "ap-shanghai", "token": "fixture-token", "mode": "1"])
        let request = try #require(result["request"] as? [String: Any])
        #expect(request["url"] as? String == "https://tmt.tencentcloudapi.com/")
        #expect(request["body"] as? String == #"{"Data":"aW1n","Target":"zh-TW","Mode":1}"#)
        let header = try #require(request["header"] as? [String: String])
        #expect(header["X-TC-Action"] == "ImageTranslateLLM")
        #expect(header["X-TC-Version"] == "2018-03-21")
        #expect(header["X-TC-Region"] == "ap-shanghai")
        #expect(header["X-TC-Token"] == "fixture-token")
        // Computed independently using Python hashlib and hmac.
        #expect(header["Authorization"] == "TC3-HMAC-SHA256 Credential=AKIDFixture/2026-01-01/tmt/tc3_request, " +
                "SignedHeaders=content-type;host;x-tc-action, Signature=8c4e23c22799762a410829dc6f11b77257658b38b477b84ab6b3671ab982f3a3")
        #expect(result["cancelSignalPassed"] as? Bool == true)
        let output = try #require((result["value"] as? [String: Any])?["result"] as? [String: String])
        #expect(output == ["sourceText": "Hello", "text": "你好", "imageBase64": "aW1n"])
        #expect((result["languages"] as? [String])?.count == 18)
        #expect((result["languages"] as? [String])?.contains("zh-HK") == true)

        let region = ["region": "ap-guangzhou"]
        let wrongTarget = try exercise("tencent-image-translation", category: "imageTranslate", response: fixture,
                                       queryOptions: ["to": "en"], options: region)
        #expect(wrongTarget["value"] == nil && (wrongTarget["error"] as? String)?.contains("different language") == true)
        let preflight = try exercise("tencent-image-translation", category: "imageTranslate", response: fixture,
                                     queryOptions: ["to": "not-supported"], options: region)
        #expect(preflight["requestCount"] as? Int == 0)
        let denied = try exercise("tencent-image-translation", category: "imageTranslate", response: [
            "Response": ["Error": ["Code": "AuthFailure.SignatureFailure", "Message": "private fixture detail"]]
        ], options: region)
        #expect((denied["error"] as? String)?.contains("credentials") == true)
        #expect((denied["error"] as? String)?.contains("private fixture") == false)
    }

    @Test(arguments: ["ocr", "imageTranslate"])
    func tencentImageErrorsIdentifyTheAffectedAPIAndRejectInvalidTokens(category: String) throws {
        let legacy = category == "ocr"
        let folder = legacy ? "tencent-image-ocr" : "tencent-image-translation"
        let unavailable = legacy ? "Check legacy service access" : "could not translate the image"
        for (status, code, expected) in [
            (410, "", unavailable), (200, "ActionOffline", unavailable),
            (200, "InvalidAction", unavailable),
            (200, "UnauthorizedOperation.ActionNotFound", legacy ? unavailable : "permissions"),
            (200, "UnauthorizedOperation", "permissions"),
            (200, "AuthFailure.InvalidSecretId", "credentials"),
            (429, "", "rate-limited"), (200, "LimitExceeded.LimitedAccessFrequency", "rate-limited"),
            (200, "LimitExceeded", "activation and available quota"),
            (200, "UnsupportedRegion", "region supported"),
            (200, "UnsupportedOperation.UnsupportedLanguage", "image or language"),
            (503, "", "could not translate the image")
        ] {
            let reply = ["Response": ["Error": ["Code": code, "Message": "internal fixture detail"]]]
            let result = try exercise(folder, category: category, response: reply, status: status,
                                      options: ["region": "ap-guangzhou"])
            let message = try #require(result["error"] as? String)
            #expect(message.contains(expected) && !message.contains("internal fixture detail"), "\(status) \(code) → \(message)")
            #expect(result["requestCount"] as? Int == 1 && result["value"] == nil)
        }
        for token in ["temp\ntoken", "temp\u{7F}token"] {
            let result = try exercise(folder, category: category, response: [:],
                                      options: ["region": "ap-guangzhou", "token": token])
            #expect(result["error"] as? String == "Enter a valid Tencent Cloud session token.")
            #expect(result["requestCount"] as? Int == 0)
        }
    }

    @Test func legacyTencentImageOCRReturnsSourceLinesAndValidPositions() throws {
        let session = "0102030405060708090a0b0c0d0e0f10"
        let fixture = ["Response": ["SessionUuid": session, "ImageRecord": ["Value": [
            ["SourceText": "Original first", "TargetText": "忽略译文", "X": 25, "Y": 50, "W": 25, "H": 50],
            ["SourceText": "Original second", "X": -1, "Y": 2, "W": 20, "H": 20]
        ]]]] as [String: Any]
        let result = try exercise("tencent-image-ocr", category: "ocr", response: fixture,
                                  queryOptions: ["from": "en", "pixelWidth": 100, "pixelHeight": 200, "wantsOCRLayout": true],
                                  options: ["region": "ap-guangzhou", "project": "19"])
        let request = try #require(result["request"] as? [String: Any])
        let body = try #require(request["body"] as? String)
        #expect(body == #"{"SessionUuid":"0102030405060708090a0b0c0d0e0f10","Scene":"doc","Data":"aW1n","Source":"en","Target":"zh","ProjectId":19}"#)
        #expect((request["header"] as? [String: String])?["X-TC-Action"] == "ImageTranslate")
        let output = try #require((result["value"] as? [String: Any])?["result"] as? [String: Any])
        let lines = try #require(output["texts"] as? [[String: Any]])
        #expect(lines.compactMap { $0["text"] as? String } == ["Original first", "Original second"])
        let first = try #require(lines.first)
        let points = (first["boundingBox"] as? [String: Any])?["points"] as? [[String: Double]]
        #expect(points == [["x": 0.25, "y": 0.25], ["x": 0.5, "y": 0.25], ["x": 0.5, "y": 0.5], ["x": 0.25, "y": 0.5]])
        #expect(lines.last?["boundingBox"] == nil)
        #expect(result["supportsBoundingBox"] as? Bool == true)
    }

    @Test func installedTencentImageServiceEnforcesHostsThenDecodesAndExportsTheCloudRaster() async throws {
        var adapter = try package(in: "tencent-image-translation", helpers: ["service.js", "tencent-image.js", "tencent-cloud.js", "crypto-js.js"])
        let inspector = try BobPluginWorker.evaluate(BobJob(service: BobService(package: adapter), inspect: true))
        let targets = try #require(inspector.languages)
        #expect(!targets.contains("auto") && targets.contains("zh-HK"))
        adapter.imageTranslationTargets = targets
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = BobPluginStore(file: folder.appendingPathComponent("services.json"))
        try await store.installNew(adapter)
        let credentials = ["key": "AKIDFixture", "secret": "fixture-secret-key"]
        try await store.configure(id: adapter.id, version: adapter.info.version, enabled: true,
                                  options: credentials, hosts: ["ocr.tencentcloudapi.com"])
        let input = try #require(TencentImageTranslationFixture.raster(width: 32, height: 24))
        var installed = try #require(try await store.list().first)
        let deniedJob = try await BobWorkflowServices.imageTranslationJob(input, with: installed, target: "zh-Hans", store: store)
        let denied = try BobPluginWorker.evaluate(deniedJob, protocols: [TencentImageTranslationFixture.self])
        #expect(denied.error?.contains("HTTPS permission") == true && denied.imageTranslation == nil)
        await #expect(throws: BobPluginFailure.self) {
            try await BobWorkflowServices.imageTranslationJob(input, with: installed, target: "auto", store: store)
        }
        try await store.configure(id: adapter.id, version: adapter.info.version, enabled: true,
                                  options: credentials, hosts: ["tmt.tencentcloudapi.com"])
        installed = try #require(try await store.list().first)
        let job = try await BobWorkflowServices.imageTranslationJob(input, with: installed, target: "zh-Hans", store: store)
        let upload = try #require(job.image)
        #expect(upload.starts(with: [137, 80, 78, 71]))
        let reply = try BobPluginWorker.evaluate(job, protocols: [TencentImageTranslationFixture.self])
        #expect(reply.error == nil)
        let received = try BobHostedImageTranslation(try #require(reply.imageTranslation))
        #expect(received.image.width == 17 && received.image.height == 29)
        #expect(received.sourceText == "Fixture text" && received.text == "合成译文")
        let png = try received.pngData()
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        #expect(CGImageSourceGetType(source) as String? == "public.png")
        let exported = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(exported.width == 17 && exported.height == 29)
        #expect(throws: BobPluginFailure.self) {
            try BobHostedImageTranslation(.init(sourceText: "Fixture", text: "合成译文", image: Data("invalid".utf8)))
        }
    }

    @Test func tencentHYMT3RequiresItsInferenceHostGrant() throws {
        let package = try package(in: "tencent-hy-mt3-translation", helpers: ["service.js"])
        let service = BobService(package: package, enabled: true,
                                 options: ["model": "hy-mt3-plus"], hosts: ["tokenhub.tencentcloudapi.com"])
        let inspection = try BobPluginWorker.evaluate(BobJob(service: service, inspect: true), protocols: [BobFixtureURLProtocol.self])
        #expect(inspection.hasValidation == false && inspection.languages?.contains("pa") == true)
        var job = BobJob(service: service, inspect: false)
        job.text = "A generated test phrase."
        job.sessionOptions = ["key": "FAKE_TEST_KEY"]
        let denied = try BobPluginWorker.evaluate(job, protocols: [BobFixtureURLProtocol.self])
        #expect(denied.error?.contains("HTTPS permission") == true && denied.text == nil)
    }
}

private final class TencentTextTranslationFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, url.absoluteString == "https://tmt.tencentcloudapi.com/",
              request.httpMethod == "POST", request.value(forHTTPHeaderField: "X-TC-Action") == "TextTranslate",
              request.value(forHTTPHeaderField: "X-TC-Region") == "ap-singapore",
              request.value(forHTTPHeaderField: "X-TC-Token") == "fixture-session",
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let payload = #"{"Response":{"TargetText":"Synthetic translation.","Source":"zh-TW","Target":"en"}}"#
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(payload.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class TencentImageTranslationFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    static func raster(width: Int, height: Int) -> CGImage? {
        guard let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        canvas.setFillColor(CGColor(red: 0.12, green: 0.45, blue: 0.8, alpha: 1))
        canvas.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return canvas.makeImage()
    }

    override func startLoading() {
        guard let url = request.url, url.host == "tmt.tencentcloudapi.com",
              request.value(forHTTPHeaderField: "X-TC-Action") == "ImageTranslateLLM",
              let image = Self.raster(width: 17, height: 29), let jpeg = BobOCRImageInput.encode(image, format: .jpeg),
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]),
              let data = try? JSONSerialization.data(withJSONObject: ["Response": [
                  "Data": jpeg.base64EncodedString(), "Target": "zh", "SourceText": "Fixture text", "TargetText": "合成译文",
                  "TransDetails": [["Fixture": String(repeating: "x", count: 6 * 1024 * 1024)]]
              ]]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}
