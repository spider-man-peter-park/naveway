import SwiftUI
import Testing
@testable import Naveway

@MainActor
struct ServiceNameTests {
    private func package(_ id: String, _ title: String) -> BobPluginPackage {
        let manifest = BobPluginManifest(identifier: id, name: title, version: "1.0", category: .translate,
                                         options: nil, minBobVersion: nil)
        return BobPluginPackage(info: manifest, scripts: [:])
    }

    @Test func importedNamesAreLiteralEvenWhenTheyMatchCommandsOrMarkup() {
        for title in ["Preview", "Translate", "History", "Naveway **Lab**", "100% %@", "实验服务"] {
            let plugin = package("org.example.translator", title)
            let identity = BobWorkflowServices.translationIdentity(for: BobService(package: plugin))
            #expect(plugin.serviceLabel == Text(verbatim: title))
            #expect(identity.serviceLabel == plugin.serviceLabel)
            #expect(identity.title == title)
        }
        for service in QuickTranslationPins.builtIns {
            #expect(service.serviceLabel == Text(verbatim: service.title))
        }
    }

    @Test func catalogTitlesRequireBothThePluginIdentifierAndOriginalName() {
        for item in BundledServices.all {
            let original = package(item.id, item.title)
            let identity = BobWorkflowServices.translationIdentity(for: BobService(package: original))
            #expect(original.serviceLabel == Text(LocalizedStringKey(item.title)))
            #expect(identity.serviceLabel == original.serviceLabel)
            #expect(package("org.example.other", item.title).serviceLabel == Text(verbatim: item.title))
            #expect(package(item.id, "Preview").serviceLabel == Text(verbatim: "Preview"))
        }
    }

    @Test func pinSearchUsesAliasesForRecognizedServicesWithoutRelabelingOtherPlugins() {
        typealias Service = TranslationComparisonService.Identity
        let cloud = Service(id: "bob.io.github.naveway.caiyun.translation", title: "Caiyun Translate")
        let imported = Service(id: "bob.org.example.other", title: cloud.title)
        let renamed = Service(id: cloud.id, title: "Private service")
        var pins = QuickTranslationPins()
        pins.set(cloud.id, pinned: true)
        pins.set(imported.id, pinned: true)
        let original = pins.data
        for language in ["zh-Hans", "en"] {
            let locale = Locale(identifier: language)
            let results = pins.rows(in: [imported, cloud], matching: " translate  彩云 ", locale: locale)
            #expect(results.map(\.id) == [cloud.id])
            #expect(results.first?.service?.title == "Caiyun Translate")
            #expect(pins.rows(in: [imported, renamed], matching: "彩云", locale: locale).isEmpty)
            #expect(pins.rows(in: [imported], matching: "彩云", locale: locale).isEmpty)
            #expect(pins.rows(in: [imported], matching: "caiyun.translation", locale: locale).map(\.id) == [cloud.id])
            let apple = pins.rows(in: QuickTranslationPins.builtIns, matching: "苹果翻译", locale: locale)
            #expect(apple.compactMap { $0.service?.title } == ["Apple"])
        }
        #expect(pins.data == original)
    }

    @Test func identicalNamesShowDistinctPluginIDsWithoutChangingTheSelections() throws {
        let apple = try #require(QuickTranslationPins.builtIns.first { $0.title == "Apple" })
        let first = TranslationComparisonService.Identity(id: "bob.org.example.first", title: "Apple")
        let second = TranslationComparisonService.Identity(id: "bob.org.example.second", title: "Apple")
        let locale = Locale(identifier: "en")
        #expect(first.choiceLabel(among: [first], locale: locale) == Text(verbatim: "Apple"))
        #expect(first.choiceLabel(among: [apple, first], locale: locale) == Text(verbatim: "Apple · org.example.first"))
        #expect(apple.choiceLabel(among: [first, apple], locale: locale) == Text(verbatim: "Apple"))
        #expect(second.choiceLabel(among: [first, second], locale: locale) == Text(verbatim: "Apple · org.example.second"))
        var pins = QuickTranslationPins()
        pins.set(first.id, pinned: true)
        #expect(pins.available(in: [second, apple, first]) == [first])
    }
}
