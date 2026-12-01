import Testing
@testable import Naveway
struct TranslationCopyTests {
    @Test func wordFormatsHandleAcronymsNonASCIIAndPunctuation() {
        #expect(TranslationCopyStyle.camel.format("HTTPServer Error 42") == "httpServerError42")
        #expect(TranslationCopyStyle.pascal.format(" user_name ") == "UserName")
        #expect(TranslationCopyStyle.snake.format("用户 订单") == "用户_订单")
        #expect(TranslationCopyStyle.constant.format("order number") == "ORDER_NUMBER")
        #expect(TranslationCopyStyle.kebab.format("foo...bar") == "foo-bar")
    }

    @Test func languageScriptsAndRegionsKeepTheirMeaning() {
        #expect(TranslationLanguage(rawValue: "zh-Hant")?.deepLCode == "ZH-HANT")
        #expect(TranslationLanguage(rawValue: "zh-Hant")?.deepLSourceCode == "ZH")
        #expect(TranslationLanguage(rawValue: "pt-br")?.rawValue == "pt-BR")
        #expect(TranslationLanguage(rawValue: "en-GB")?.deepLSourceCode == "EN")
        #expect(TranslationLanguage(rawValue: "zh-hant-tw")?.rawValue == "zh-Hant-TW")
        #expect(TranslationLanguage(rawValue: "es-419")?.rawValue == "es-419")
        #expect(TranslationLanguage(rawValue: "en-US-GB") == nil)
        #expect(TranslationLanguage(rawValue: "en-US-Latn") == nil)
        #expect(TranslationLanguage(rawValue: "auto") == nil)
        #expect(TranslationLanguage(rawValue: "en&bad") == nil)
    }
}
