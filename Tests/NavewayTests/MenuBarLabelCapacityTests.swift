import CodexMeterCore
import SwiftUI
import Testing
@testable import Naveway

struct MenuBarLabelCapacityTests {
    @MainActor @Test func previewUsesBothQuotaWindowsWithoutMakingHiddenItemsVisible() throws {
        var options = DisplayOptions(showFiveHour: false, showWeekly: false, showTPS: false, showTodayTokens: false,
                                     quotaLabelStyle: .custom, customQuotaLabel: "本机", countdownSeparator: .parentheses)
        let samples = CodexAppearancePreview.examples(options, includesFiveHour: true, language: .english)
        #expect(samples.map(\.id) == [.fiveHour, .weekly, .tps, .todayTokens])
        #expect(samples[0].remaining == 82 && samples[1].remaining == 61)
        #expect(samples[0].item.quotaPrimary == "本机 82%")
        #expect(samples[0].item.quotaCountdown == "2h14m")
        #expect(samples[1].item.quotaCountdown == "4d8h")
        #expect(samples[2].item.tpsValue != nil && samples[3].item.title.contains("69.2M"))
        #expect(!options.showFiveHour && !options.showWeekly && !options.showTPS && !options.showTodayTokens)
        options.showCountdown = false
        options.showPercentSign = false
        options.showTPSIcon = false
        options.showTodayTokensLabel = false
        let weekly = CodexAppearancePreview.examples(options, includesFiveHour: false, language: .simplifiedChinese)
        #expect(weekly.map(\.id) == [.weekly, .tps, .todayTokens])
        #expect(weekly[0].item.title == "本机 61" && weekly[0].item.quotaCountdown == nil)
        #expect(weekly[1].item.symbolName == nil && !weekly[2].item.title.contains("tok"))
    }

    @MainActor @Test func customLabelEditorPreservesEmojiAndStoresOnlyTheFormattedLabel() throws {
        let suite = "Label-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let model = CodexMetricsModel(home: home, defaults: defaults)
        #expect(!model.automaticRefresh)
        model.setCustomQuotaLabel("  图  👩‍💻案\u{0007}     1234567890")
        let saved = model.display.customQuotaLabel
        #expect(saved.count == 12 && saved == "图 👩‍💻案 1234567")
        let again = CodexMetricsModel(home: home, defaults: defaults)
        #expect(again.display.customQuotaLabel == saved)
        #expect(!again.automaticRefresh && !again.menuInserted(.fiveHour) && !again.menuInserted(.weekly))
        again.setCustomQuotaLabel(" \n\u{0007}   ")
        #expect(again.display.customQuotaLabel.isEmpty && again.display.normalizedCustomQuotaLabel == "AI")
        let other = CodexMetricsModel(home: home.appendingPathComponent("Other"), defaults: defaults)
        #expect(other.display.customQuotaLabel == "AI")
    }

    @Test func immediateResetLocalizesOnlyTheTimerAndPreservesTheCacheWarning() throws {
        let now = Date(timeIntervalSince1970: 100)
        let window = QuotaWindow(usedPercent: 75, windowDurationMins: 300, resetsAt: now)
        let snapshot = QuotaSnapshot(fiveHour: window, weekly: nil, updatedAt: now, source: .logCache)
        let options = DisplayOptions(quotaLabelStyle: .custom, customQuotaLabel: "now", countdownSeparator: .parentheses)
        let item = try #require(MenuBarFormatter.items(quota: snapshot, sample: nil, options: options, now: now)
            .first { $0.metric == .fiveHour })
        let result = item.localizingResetTime { $0 == "Now" ? "现在" : "，已到预定重置时间" }
        #expect(result.title == "now 25% (现在)")
        #expect(result.quotaCountdown == "现在" && result.quotaPrimary == "now 25%")
        #expect(result.accessibilityLabel.contains("已到预定重置时间"))
        #expect(result.accessibilityLabel.hasSuffix(L10n.text(", cached data, may be outdated")))
    }

    @Test func selectionUsesTheNativeBackgroundWithoutResizingOrChangingTheSavedTint() {
        for style in MenuBarItemStyle.allCases {
            for spacing in [MenuBarSpacing.compact, .comfortable] {
                var options = DisplayOptions(itemStyle: style, spacing: spacing)
                options.colorStyle = .purple
                for tps in [true, false] {
                    let normal = MetricLabelAppearance(options: options, selected: false, remaining: nil, isTPS: tps)
                    let selected = MetricLabelAppearance(options: options, selected: true, remaining: nil, isTPS: tps)
                    #expect(normal.tint == .purple)
                    #expect(normal.drawsCapsule == (style == .capsule))
                    #expect(!selected.drawsCapsule && selected.tint == .neutral)
                    #expect(normal.inset == selected.inset)
                    if tps { #expect(selected.inset == (spacing == .compact ? 2 : 4)) }
                }
            }
        }
    }

    @Test func quotaTintsRespectActiveAndMonochromeSettings() {
        func tint(_ amount: Double?, _ style: MenuBarColorStyle = .adaptive, active: Bool = false) -> MetricLabelAppearance.Tint {
            var options = DisplayOptions()
            options.colorStyle = style
            return MetricLabelAppearance(options: options, selected: active, remaining: amount, isTPS: false).tint
        }
        #expect(tint(nil) == .neutral)
        #expect(tint(.nan) == .neutral)
        #expect(tint(10, .teal) == .critical)
        #expect(tint(10.1) == .low)
        #expect(tint(20, .purple) == .low)
        #expect(tint(20.1, .blue) == .blue)
        #expect(tint(0, .monochrome) == .neutral)
        #expect(tint(0, .blue, active: true) == .neutral)
    }

    @MainActor @Test func backgroundChoicesSurviveCodexRestartAndPresetChanges() throws {
        let suite = "dev.naveway.menu.background." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let model = CodexMetricsModel(home: home, defaults: defaults)
        for style in MenuBarItemStyle.allCases {
            model.updateDisplay(\.itemStyle, to: style)
            let restarted = CodexMetricsModel(home: home, defaults: defaults)
            #expect(restarted.display.itemStyle == style)
        }
        model.applyPreset(.balanced)
        #expect(model.display.itemStyle == .activeCapsule)
        model.applyPreset(.minimal)
        #expect(model.display.itemStyle == .plain)
        model.applyPreset(.elegant)
        #expect(model.display.itemStyle == .capsule)
    }

    @MainActor @Test func quotaLayoutRetainsWidthForEverySeparatorAndStyle() throws {
        _ = NSApplication.shared
        for metric in [MenuBarMetric.fiveHour, .weekly] {
            for separator in CountdownSeparator.allCases {
                for style in [CountdownStyle.compact, .clock] {
                    let options = DisplayOptions(quotaLabelStyle: .window, countdownStyle: style, countdownSeparator: separator)
                    let samples = MenuBarLabelCapacity.quota(metric, options: options)
                    let widths = samples.map { item in
                        NSHostingView(rootView: MenuBarQuotaText(item: item, options: options)
                            .font(.system(size: 12, weight: .medium)).monospacedDigit().fixedSize()).fittingSize.width
                    }
                    #expect(Set(widths).count == 1)
                    #expect(try #require(widths.first) > 55)
                }
            }
        }
    }

    @MainActor @Test func reservedQuotaWidthDoesNotTruncateEitherEndOfTheReading() throws {
        _ = NSApplication.shared
        func render(_ view: some View) throws -> NSBitmapImageRep {
            let renderer = ImageRenderer(content: view.font(.system(size: 12, weight: .medium))
                .monospacedDigit().fixedSize())
            renderer.scale = 2
            return NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        }
        func ink(_ image: NSBitmapImageRep, origin: Int, width: Int) -> CGFloat {
            var total: CGFloat = 0
            for x in origin..<(origin + width) {
                for y in 0..<image.pixelsHigh { total += image.colorAt(x: x, y: y)?.alphaComponent ?? 0 }
            }
            return total
        }
        let now = Date(timeIntervalSince1970: 100)
        for separator in CountdownSeparator.allCases {
            let options = DisplayOptions(quotaLabelStyle: .window, countdownStyle: .compact, countdownSeparator: separator)
            let window = QuotaWindow(usedPercent: 0, windowDurationMins: 10_080,
                                     resetsAt: now.addingTimeInterval(1_439 * 60))
            let snapshot = QuotaSnapshot(fiveHour: nil, weekly: window, updatedAt: now, source: .appServer)
            let item = try #require(MenuBarFormatter.items(quota: snapshot, sample: nil, options: options, now: now)
                .first { $0.metric == .weekly })
            let rendered = try render(MenuBarQuotaText(item: item, options: options))
            let suffix = separator == .parentheses ? "(23h59m)" : "23h59m"
            for (leading, text) in [(true, "7d 100%"), (false, suffix)] {
                let reference = try render(Text(verbatim: text))
                let width = reference.pixelsWide
                let expected = ink(reference, origin: 0, width: width)
                try #require(expected > 0 && rendered.pixelsWide > width)
                let actual = ink(rendered, origin: leading ? 0 : rendered.pixelsWide - width, width: width)
                #expect(abs(actual - expected) < expected * 0.05, "\(separator) clipped \(text)")
            }
        }
    }

    @MainActor @Test func providerReadingsReserveTheSameSpaceForDifferentTitlesAndSymbols() async throws {
        _ = NSApplication.shared
        let suite = "dev.naveway.menu.width." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let appearance = CodexMetricsModel(home: FileManager.default.temporaryDirectory.appendingPathComponent(suite),
                                           defaults: defaults)
        let model = ProviderMetricsModel(defaults: defaults, readUsage: { provider in
            var snapshot = ProviderUsageSnapshot(provider: provider, scope: provider == .cursor ? .accountPeriod : .localSessions,
                                                 sampledAt: Date())
            if provider == .cursor { snapshot.costUSD = 9999.90 }
            else { snapshot.totalTokens = Int.max }
            return ProviderUsageResult(provider: provider, status: .ready, snapshot: snapshot, message: "")
        })
        for provider in [AssistantProvider.cursor, .deepseekHarness] {
            let initial = model.item(provider)
            let width = NSHostingView(rootView: ProviderMetricLabel(model: model, provider: provider, appearance: appearance).fixedSize()).fittingSize.width
            await model.refresh(provider)
            let updated = model.item(provider)
            #expect(initial.title != updated.title)
            #expect(MenuBarLabelCapacity.provider(provider).contains(updated.title))
            let after = NSHostingView(rootView: ProviderMetricLabel(model: model, provider: provider, appearance: appearance).fixedSize()).fittingSize.width
            #expect(width == after && width > 40)
        }
    }

    @MainActor @Test func providerExamplesUseTheirOwnUnitsAndLocalizeFullReadings() {
        let cursor = CodexAppearancePreview.providerExample(.cursor, language: .simplifiedChinese)
        let harness = CodexAppearancePreview.providerExample(.deepseekHarness, language: .simplifiedChinese)
        #expect(cursor.title == "Cu 72%" && cursor.symbolName == "cursorarrow")
        #expect(cursor.accessibilityLabel.contains("额度") && cursor.accessibilityLabel.contains("72"))
        #expect(harness.title == "DS 3.6M" && harness.accessibilityLabel.contains("本地"))
        #expect(harness.accessibilityLabel.contains("3,600,000"))
        let english = CodexAppearancePreview.providerExample(.cursor, language: .english)
        #expect(english.title == cursor.title && english.accessibilityLabel.contains("remaining"))
    }

    @MainActor @Test func fontAndSpacingChangeTheProviderReservationWithoutEnablingAnIndicator() throws {
        _ = NSApplication.shared
        let suite = "dev.naveway.provider.size." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let appearance = CodexMetricsModel(home: FileManager.default.temporaryDirectory.appendingPathComponent(suite),
                                           defaults: defaults)
        let providers = ProviderMetricsModel(defaults: defaults)
        for provider in ProviderMetricsModel.supported {
            func width() -> CGFloat {
                let label = ProviderMetricLabel(model: providers, provider: provider, appearance: appearance)
                return NSHostingView(rootView: label.fixedSize()).fittingSize.width
            }
            appearance.updateDisplay(\.spacing, to: .compact)
            appearance.updateDisplay(\.fontSize, to: 9)
            let small = width()
            appearance.updateDisplay(\.fontSize, to: 16)
            let large = width()
            #expect(large > small + 10)
            appearance.updateDisplay(\.spacing, to: .comfortable)
            #expect(width() > large)
            #expect(!providers.isInserted(provider))
        }
        #expect(providers.readiness.isEmpty && !appearance.automaticRefresh)
    }

    @MainActor @Test func providerCapsuleIsHiddenOnSelectionWithoutChangingItsSize() throws {
        _ = NSApplication.shared
        let selection = MetricLabelSelection()
        var options = DisplayOptions()
        options.itemStyle = .capsule
        options.colorStyle = .purple
        for provider in ProviderMetricsModel.supported {
            let example = CodexAppearancePreview.providerExample(provider, language: .english)
            let label = CodexReadoutLabel(item: example, options: options, remaining: nil, provider: provider)
            func image(_ selected: Bool) throws -> NSBitmapImageRep {
                selection.isSelected = selected
                let renderer = ImageRenderer(content: label.environment(selection).fixedSize())
                renderer.scale = 2
                return NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
            }
            let closed = try image(false), active = try image(true)
            #expect(closed.pixelsWide == active.pixelsWide && closed.pixelsHigh == active.pixelsHigh)
            let middle = closed.pixelsHigh / 2
            let closedEdge = try #require(closed.colorAt(x: 2, y: middle))
            let activeEdge = try #require(active.colorAt(x: 2, y: middle))
            #expect(closedEdge.alphaComponent > 0.9 && activeEdge.alphaComponent < 0.1)
        }
    }

    @MainActor @Test func providerPresentationPreservesSeparateRefreshAndVisibilitySettingsAcrossRestart() throws {
        let suite = "dev.naveway.provider.style." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let appearance = CodexMetricsModel(home: home, defaults: defaults)
        let providers = ProviderMetricsModel(defaults: defaults)
        providers.setAutoRefresh(.deepseekHarness, false)
        providers.setInserted(.cursor, true)
        providers.setInterval(.cursor, 600)
        appearance.applyPreset(.elegant)
        appearance.updateDisplay(\.fontDesign, to: .monospaced)
        appearance.updateDisplay(\.fontWeight, to: .semibold)
        appearance.updateDisplay(\.colorStyle, to: .teal)
        let next = CodexMetricsModel(home: home, defaults: defaults)
        let restored = ProviderMetricsModel(defaults: defaults)
        #expect(next.display.fontDesign == .monospaced && next.display.fontWeight == .semibold)
        #expect(next.display.colorStyle == .teal)
        #expect(restored.isInserted(.cursor) && !restored.isInserted(.deepseekHarness))
        #expect(!restored.autoRefresh(.cursor) && !restored.autoRefresh(.deepseekHarness))
        #expect(restored.interval(.cursor) == 600 && restored.readiness.isEmpty && providers.readiness.isEmpty)
    }

    @MainActor @Test func hidingCodexLabelsDoesNotChangeAProviderValueOrItsReservation() {
        _ = NSApplication.shared
        var options = DisplayOptions()
        func width(_ item: MenuBarItem, _ provider: AssistantProvider) -> CGFloat {
            let label = CodexReadoutLabel(item: item, options: options, remaining: nil, provider: provider)
            return NSHostingView(rootView: label.fixedSize()).fittingSize.width
        }
        for provider in ProviderMetricsModel.supported {
            options = DisplayOptions()
            let example = CodexAppearancePreview.providerExample(provider, language: .english)
            let original = width(example, provider)
            options.showTPSIcon = false
            options.showPercentSign = false
            options.showTodayTokensLabel = false
            options.quotaLabelStyle = .none
            options.showCountdown = false
            #expect(width(example, provider) == original)
            #expect(CodexAppearancePreview.providerExample(provider, language: .english).title == example.title)
        }
    }

    @Test func quotaCapacityFollowsVisibilityAndFormattingOptions() {
        var options = DisplayOptions(quotaLabelStyle: .custom, countdownStyle: .clock,
                                     customQuotaLabel: "Limit", showPercentSign: false, countdownSeparator: .parentheses)
        let weekly = MenuBarLabelCapacity.codex(.weekly, options: options)
        #expect(weekly.contains("Limit —"))
        #expect(weekly.contains("Limit N/A"))
        #expect(weekly.contains("Limit 100 (7d00:00)"))

        options.showCountdown = false
        options.quotaLabelStyle = .icon
        options.showPercentSign = true
        #expect(Set(MenuBarLabelCapacity.codex(.fiveHour, options: options)) == ["—", "N/A", "100%"])
    }

    @Test func compactAndStackedTemplatesCoverFiniteReadingFormats() {
        var options = DisplayOptions(tpsDecimals: 1)
        #expect(MenuBarLabelCapacity.codex(.tps, options: options) == ["— TPS", "999.9 TPS"])
        options.tpsLayout = .stacked
        #expect(MenuBarLabelCapacity.codex(.tps, options: options) == ["—", "999.9"])
        #expect(MenuBarLabelCapacity.codex(.todayTokens, options: options).contains("tok 999.9T"))
        #expect(MenuBarLabelCapacity.rates.contains("999 B/s"))
        #expect(MenuBarLabelCapacity.rates.contains("99.9 MB/s"))
        #expect(MenuBarLabelCapacity.disk.contains("18.4 EB"))
    }
}
