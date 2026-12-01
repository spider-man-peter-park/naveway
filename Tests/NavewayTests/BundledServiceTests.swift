import CryptoKit
import Foundation
import JavaScriptCore
import Testing
@testable import Naveway

struct BundledServiceTests {
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Integrations/ServicePlugins")

    private func exercise(_ folder: String, category: String = "translate", response: Any,
                          key: String = "FAKE_TEST_KEY", model: String = "fixture-model") throws -> [String: Any] {
        let js = try #require(JSContext())
        let files = ["./service": root.appendingPathComponent("shared/service.js"),
                     "./crypto-js": root.appendingPathComponent("vendor/crypto-js.js"),
                     "main": root.appendingPathComponent(folder + "/main.js")]
        let scripts = try files.mapValues { try String(contentsOf: $0, encoding: .utf8) }
        js.setObject(scripts, forKeyedSubscript: "scripts" as NSString)
        js.setObject(["key":key, "model":model, "appID":"sample", "secret":"secret", "region":"eastasia"],
                     forKeyedSubscript: "$option" as NSString)
        js.setObject(response, forKeyedSubscript: "reply" as NSString)
        js.setObject(category, forKeyedSubscript: "category" as NSString)
        js.evaluateScript(#"""
        const result = {}, cache = {};
        const $http = {request: async args => { result.request = args; return {response:{statusCode:200}, data:reply}; }};
        function load(name) {
          if (!(name in scripts)) throw Error("Unknown module");
          if (cache[name]) return cache[name];
          const module = {exports:{}};
          new Function("module","exports","require",scripts[name])(module,module.exports,load);
          return cache[name] = module.exports;
        }
        const query = {text:"A & 好", from:"auto", to:"zh-Hans", lang:"en", image:{toBase64:()=>"aW1n"}};
        const plugin = load("main");
        plugin[category](query, value => result.value = value).catch(error => result.error = error.message);
        """#)
        #expect(js.exception == nil)
        let value = try #require(js.evaluateScript("JSON.stringify(result)")?.toString())
        return try #require(JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any])
    }

    @Test func humanReadableSourcesMatchAllPackagedServiceIdentities() throws {
        for item in BundledServices.all {
            let url = root.appendingPathComponent(item.suffix.replacingOccurrences(of: ".", with: "-")).appendingPathComponent("info.json")
            let manifest = try JSONDecoder().decode(BobPluginManifest.self, from: Data(contentsOf: url))
            #expect(manifest.identifier == item.id)
            #expect(manifest.name == item.title)
        }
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

    @Test func modelServicesSendSeparateInstructionsAndParseMarkdown() throws {
        let fixtures: [(String, String, String, Any)] = [
            ("openai-translation", "api.openai.com", "Authorization", ["choices":[["message":["content":"# 甲"]]]]),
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
}
