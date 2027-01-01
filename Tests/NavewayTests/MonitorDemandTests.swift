import CodexMeterCore
import Foundation
import Observation
import Testing
import os
@testable import Naveway

struct MonitorDemandTests {
    @Test func workspaceRequestsJustTheSelectedHardwareCollectors() {
        var demand = MonitorDemand()
        demand.page = true
        demand.workspaceDetails = true
        #expect(demand.detailDemand == .all)
        for readout in MonitorReadout.allCases {
            demand.workspaceReadout = readout
            #expect(demand.samples == (readout != .disk))
            #expect(demand.samplesDisk == (readout == .disk))
            #expect(demand.samplesApplicationMemory == (readout == .memory))
            #expect(demand.detailDemand == SystemMetricsDetailDemand(
                processes: readout == .cpu || readout == .memory,
                networkProcesses: readout == .network,
                gpuHardware: readout == .gpu
            ))
        }
        demand.workspaceReadout = nil
        demand.workspaceDetails = false
        #expect(demand.samples && demand.samplesDisk)
        #expect(!demand.samplesApplicationMemory)
        #expect(demand.detailDemand == SystemMetricsDetailDemand())
    }

    @Test func workspaceAndIndependentPopoversReleaseOnlyTheirOwnCollectors() {
        let memory = UUID(), network = UUID()
        var demand = MonitorDemand()
        demand.workspaceReadout = .gpu
        #expect(!demand.samples && !demand.samplesDisk)
        demand.page = true
        _ = demand.setDetailPopover(.memory, id: memory)
        _ = demand.setDetailPopover(.network, id: network)
        #expect(demand.detailDemand == .all)
        #expect(demand.samplesApplicationMemory)
        demand.page = false
        #expect(demand.detailDemand == SystemMetricsDetailDemand(processes: true, networkProcesses: true))
        _ = demand.setDetailPopover(nil, id: memory)
        #expect(!demand.samplesApplicationMemory)
        #expect(demand.detailDemand == SystemMetricsDetailDemand(networkProcesses: true))
        demand.page = true
        demand.workspaceReadout = .disk
        #expect(demand.samples && demand.samplesDisk)
        _ = demand.setDetailPopover(nil, id: network)
        #expect(demand.samplesDisk && !demand.samples)
        demand.menu = true
        #expect(demand.samples && demand.samplesDisk)
        #expect(demand.detailDemand == SystemMetricsDetailDemand())
    }

    @Test func hiddenPausedSleepingAndStoppedPagesReleaseAllSelectedReadouts() {
        for readout in MonitorReadout.allCases {
            var demand = MonitorDemand()
            demand.workspaceReadout = readout
            for state in 0..<4 {
                demand.page = state != 0
                demand.enabled = state != 1
                demand.paused = state == 2
                demand.sleeping = state == 3
                #expect(!demand.samples && !demand.samplesDisk && !demand.samplesApplicationMemory)
                #expect(demand.detailDemand == SystemMetricsDetailDemand())
            }
            demand.sleeping = false
            #expect(demand.samples || demand.samplesDisk)
        }
    }

    @MainActor @Test func openingHardwareWorkspacePagesDoesNotTurnMonitoringOnOrChangeMenuPreferences() throws {
        let domain = "NavewayTests.MonitorPages." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(false, forKey: MonitorDemand.enabledKey)
        defaults.set(true, forKey: MonitorReadout.memory.preferenceKey)
        let model = MonitorModel(defaults: defaults, deviceActivity: DeviceActivityObserver(defaults: defaults, discover: { [] }),
                                 thermalMenu: ThermalMenu(defaults: defaults, read: { HardwareReadings() }), clearPendingCPUAlert: {})
        model.setPageVisible(true, detailsExpanded: true)
        for readout in MonitorReadout.allCases {
            model.workspaceReadout = readout
            #expect(model.workspaceReadout == readout && !model.monitoringEnabled)
            #expect(!model.readoutInserted(readout) && !model.detailsAvailable(for: readout))
        }
        model.setPageVisible(false, detailsExpanded: false)
        #expect(model.workspaceReadout == .disk)
        #expect(defaults.bool(forKey: MonitorReadout.memory.preferenceKey))
        #expect(!defaults.bool(forKey: MonitorDemand.enabledKey))
    }

    @Test func desktopSessionKeepsUnknownConsoleAndLockStatesDistinct() {
        let unknown = DesktopSession(info: nil)
        #expect(!unknown.onConsole && !unknown.screenLocked)
        let locked = DesktopSession(info: ["kCGSSessionOnConsoleKey": true, "CGSSessionScreenIsLocked": true])
        #expect(locked.onConsole && locked.screenLocked)
        let unlocked = DesktopSession(info: ["kCGSSessionOnConsoleKey": true])
        #expect(unlocked.onConsole && !unlocked.screenLocked)
    }

    @MainActor @Test func lockedSamplesKeepHardwareHistoryWithoutInvalidatingTheMenu() throws {
        let domain = "NavewayTests.LockedMenu." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(true, forKey: MonitorReadout.cpu.preferenceKey)
        let model = MonitorModel(defaults: defaults, deviceActivity: DeviceActivityObserver(defaults: defaults, discover: { [] }),
                                 thermalMenu: ThermalMenu(defaults: defaults, read: { HardwareReadings() }), clearPendingCPUAlert: {})
        func deliver(_ value: Double, locked: Bool) {
            let reading = SystemMetricsSnapshot(sampledAt: Date(), cpuUsagePercent: value)
            model.accept(reading, screenLocked: locked)
        }
        deliver(27, locked: false)
        #expect(model.menuItem(.cpu, language: .english)?.systemValue == "27%")
        deliver(31, locked: true)
        #expect(!model.menuTitle(.cpu).contains("27%"))
        let changed = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            for readout in MonitorReadout.allCases {
                _ = model.menuItem(readout, language: .english)
                _ = model.menuTitle(readout)
            }
        } onChange: {
            changed.withLock { $0 = true }
        }
        deliver(51, locked: true)
        deliver(62, locked: true)
        #expect(!changed.withLock { $0 })
        #expect(model.snapshot?.cpuUsagePercent == 62)
        #expect(model.history.compactMap(\.cpu) == [27, 31, 51, 62])
        #expect(model.readoutInserted(.cpu) && defaults.bool(forKey: MonitorReadout.cpu.preferenceKey))
        deliver(45, locked: false)
        #expect(changed.withLock { $0 })
        #expect(model.menuItem(.cpu, language: .english)?.systemValue == "45%")
        model.monitoringEnabled = false
        #expect(model.snapshot == nil && !model.menuTitle(.cpu).contains("45%"))
    }

    @MainActor @Test func pausingHardwareReplacesEveryStatusDescriptionInsteadOfReportingTheLastSample() throws {
        let domain = "NavewayTests.PausedMenu." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let model = MonitorModel(defaults: defaults, deviceActivity: DeviceActivityObserver(defaults: defaults, discover: { [] }),
                                 thermalMenu: ThermalMenu(defaults: defaults, read: { HardwareReadings() }), clearPendingCPUAlert: {})
        model.accept(SystemMetricsSnapshot(sampledAt: .now, cpuUsagePercent: 78, gpuUsagePercent: 65), screenLocked: false)
        #expect(model.menuTitle(.cpu).contains("78%"))
        model.paused = true
        // The floating monitor keeps its last reading, but the status item and its tooltip must agree.
        #expect(model.snapshot?.cpuUsagePercent == 78)
        let preferences = NavewayPreferences.shared
        for readout in MonitorReadout.allCases {
            let paused = String(format: preferences.text("%@ paused"), locale: preferences.locale, preferences.text(readout.rawValue))
            #expect(model.menuTitle(readout) == paused)
            #expect(model.menuItem(readout, language: .english) == nil)
        }
        model.paused = false
        model.accept(SystemMetricsSnapshot(sampledAt: .now, cpuUsagePercent: 21), screenLocked: false)
        #expect(model.menuTitle(.cpu).contains("21%"))
    }

    @MainActor @Test func hidingOneMenuItemPreservesTheOtherIndicatorsAndTheirRefreshSettings() throws {
        let domain = "NavewayTests.IndicatorCommands." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(domain)
        let monitor = MonitorModel(defaults: defaults, deviceActivity: DeviceActivityObserver(defaults: defaults, discover: { [] }),
                                   thermalMenu: ThermalMenu(defaults: defaults, read: { HardwareReadings() }), clearPendingCPUAlert: {})
        monitor.paused = true
        let providers = ProviderMetricsModel(defaults: defaults, readUsage: { _ in fatalError("Unexpected provider request") })
        providers.setAutoRefresh(.deepseekHarness, false)
        let codex = CodexMetricsModel(home: home, defaults: defaults, pollLogs: {
            LogSnapshot(latestSample: nil, cachedQuota: nil, latestResponseAt: nil, hasUnmeasurableResponse: false)
        })
        let pane = MenuBarPreferencesPane(monitor: monitor, codex: codex, providers: providers)
        let preferences = NavewayPreferences(defaults: defaults)
        for readout in MonitorReadout.allCases { monitor.setReadout(readout, enabled: true) }
        for metric in CodexMetricsModel.menuMetrics { codex.setMenuInserted(metric, true) }
        for provider in ProviderMetricsModel.supported { providers.setInserted(provider, true) }
        monitor.thermalMenu.setEnabled(true)
        let initial = pane.activeIndicators
        #expect(initial.count == 12 && Set(initial).count == initial.count)
        #expect(Set(initial.map { $0.hideTitle(in: preferences) }).count == initial.count)
        var remaining = initial
        for item in initial.reversed() {
            remaining.removeLast()
            item.hide(monitor: monitor, codex: codex, providers: providers)
            item.hide(monitor: monitor, codex: codex, providers: providers)
            #expect(pane.activeIndicators == remaining)
        }
        #expect(monitor.monitoringEnabled && monitor.paused && pane.indicatorCount == 0)
        #expect(!codex.automaticRefresh && !providers.autoRefresh(.cursor) && !providers.autoRefresh(.deepseekHarness))
        #expect(providers.selected == .codex)
        #expect(!ProviderMetricsModel(defaults: defaults).isInserted(.cursor))
        #expect(!defaults.bool(forKey: ThermalMenu.enabledKey))
        #expect(!CodexMetricsModel(home: home, defaults: defaults).menuInserted(.weekly))
    }

    @MainActor @Test func lateHideCommandPreservesInactiveHardwareSelections() throws {
        let domain = "NavewayTests.InactiveMenu." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(domain)
        let monitor = MonitorModel(defaults: defaults, deviceActivity: DeviceActivityObserver(defaults: defaults, discover: { [] }),
                                   thermalMenu: ThermalMenu(defaults: defaults, read: { HardwareReadings() }), clearPendingCPUAlert: {})
        monitor.paused = true
        let providers = ProviderMetricsModel(defaults: defaults)
        let codex = CodexMetricsModel(home: home, defaults: defaults)
        monitor.setReadout(.cpu, enabled: true)
        monitor.thermalMenu.setEnabled(true)
        let pane = MenuBarPreferencesPane(monitor: monitor, codex: codex, providers: providers)
        let previous = pane.activeIndicators
        monitor.monitoringEnabled = false
        for item in previous { item.hide(monitor: monitor, codex: codex, providers: providers) }
        #expect(pane.activeIndicators.isEmpty)
        monitor.monitoringEnabled = true
        #expect(pane.activeIndicators == [.metric(.hardware(.cpu)), .thermal])
        monitor.monitoringEnabled = false
    }

    @MainActor @Test func menuBarSettingsCountEachActiveIndicatorOnceAndRememberHiddenHardware() throws {
        let domain = "NavewayTests.MenuBar." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        func hardware() -> MonitorModel {
            let thermal = ThermalMenu(defaults: defaults, read: { HardwareReadings() })
            let activity = DeviceActivityObserver(defaults: defaults, discover: { [] })
            let model = MonitorModel(defaults: defaults, deviceActivity: activity, thermalMenu: thermal, clearPendingCPUAlert: {})
            model.paused = true
            return model
        }
        let monitor = hardware()
        let providers = ProviderMetricsModel(defaults: defaults)
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(domain)
        let codex = CodexMetricsModel(home: home, defaults: defaults)
        let settings = MenuBarPreferencesPane(monitor: monitor, codex: codex, providers: providers)
        #expect(settings.indicatorCount == 0)
        for _ in 0..<2 {
            monitor.setReadout(.network, enabled: true)
            monitor.setReadout(.cpu, enabled: true)
            monitor.thermalMenu.setEnabled(true)
            providers.setInserted(.cursor, true)
        }
        #expect(settings.indicatorCount == 4)
        #expect(!providers.autoRefresh(.cursor) && providers.selected == .codex)
        monitor.updateMenuAppearance(\.showNetworkUpload, to: false)
        #expect(settings.indicatorCount == 4)
        monitor.updateMenuAppearance(\.showNetworkDownload, to: false)
        #expect(settings.indicatorCount == 3)
        monitor.monitoringEnabled = false
        #expect(settings.indicatorCount == 1)
        let restored = hardware()
        let restoredSources = ProviderMetricsModel(defaults: defaults)
        let pane = MenuBarPreferencesPane(monitor: restored, codex: codex, providers: restoredSources)
        #expect(pane.indicatorCount == 1 && restored.readoutEnabled(.cpu) && restored.thermalMenu.enabled)
        restored.monitoringEnabled = true
        #expect(pane.indicatorCount == 3)
        restored.setReadout(.network, enabled: true)
        #expect(pane.indicatorCount == 4 && restored.menuAppearance.showNetworkUpload && restored.menuAppearance.showNetworkDownload)
        restored.monitoringEnabled = false
    }

    @MainActor @Test func menuBarSettingsFollowConfirmedQuotaAvailabilityAndPreserveIndependentItems() async throws {
        let domain = "NavewayTests.QuotaItems." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(domain)
        let monitor = MonitorModel(defaults: defaults, deviceActivity: DeviceActivityObserver(defaults: defaults, discover: { [] }),
                                   thermalMenu: ThermalMenu(defaults: defaults, read: { HardwareReadings() }), clearPendingCPUAlert: {})
        let providers = ProviderMetricsModel(defaults: defaults)
        let codex = CodexMetricsModel(home: home, defaults: defaults, readQuota: { _ in
            let week = QuotaWindow(usedPercent: 34, windowDurationMins: 10_080, resetsAt: nil)
            return QuotaSnapshot(fiveHour: nil, weekly: week, updatedAt: Date(), source: .appServer)
        }, pollLogs: { LogSnapshot(latestSample: nil, cachedQuota: nil, latestResponseAt: nil, hasUnmeasurableResponse: false) })
        let pane = MenuBarPreferencesPane(monitor: monitor, codex: codex, providers: providers)
        for metric in CodexMetricsModel.menuMetrics { codex.setMenuInserted(metric, true) }
        defer { for metric in CodexMetricsModel.menuMetrics { codex.setMenuInserted(metric, false) } }
        #expect(pane.indicatorCount == 4)
        _ = try await codex.refreshQuota(codexHome: home)
        codex.setMenuInserted(.fiveHour, true)
        let items = MetricStatusItemID.inserted(monitor: monitor, codex: codex, providers: providers)
        #expect(items == [.codex(.weekly), .codex(.tps), .codex(.todayTokens)])
        #expect(pane.indicatorCount == 3 && !codex.automaticRefresh)
        #expect(Set(items.map(\.autosaveName)).count == 3)
    }

    @Test func hardwareMenuUsesFreshSnapshotsAndIndependentLabelControls() throws {
        let sampledAt = Date(timeIntervalSince1970: 1_000)
        let snapshot = SystemMetricsSnapshot(sampledAt: sampledAt, cpuUsagePercent: 27,
                                             networkUploadBytesPerSecond: 1500, networkDownloadBytesPerSecond: 3200)
        var style = DisplayOptions()
        style.cpuDisplay.showIcon = false
        style.cpuDisplay.showLabel = false
        style.showNetworkDownload = false
        let cpu = try #require(MonitorReadout.cpu.item(snapshot: snapshot, appearance: style, now: sampledAt))
        #expect(cpu.systemValue == "27%")
        #expect(cpu.symbolName == nil)
        #expect(cpu.systemLabel == nil)
        let network = try #require(MonitorReadout.network.item(snapshot: snapshot, appearance: style, now: sampledAt))
        #expect(network.networkUploadValue != nil)
        #expect(network.networkDownloadValue == nil)

        let stale = try #require(MonitorReadout.cpu.item(snapshot: snapshot, appearance: style,
                                                        now: sampledAt.addingTimeInterval(11)))
        #expect(stale.systemValue == "—")
    }

    @Test func eachConsumerStartsSamplingAndClosingLastConsumerStopsIt() {
        for source in [\MonitorDemand.page, \.hud, \.menu, \.alerts] {
            var demand = MonitorDemand()
            #expect(!demand.samples)
            demand[keyPath: source] = true
            #expect(demand.samples)
            demand.paused = true
            #expect(!demand.samples)
            demand.paused = false
            demand[keyPath: source] = false
            #expect(!demand.samples)
        }
    }

    @Test func startupDiskIsSampledIndependentlyOfOtherHardwareConsumers() {
        var demand = MonitorDemand()
        #expect(!demand.samplesDisk)
        demand.menu = true
        demand.hud = true
        demand.projection = true
        demand.alerts = true
        #expect(demand.samples)
        #expect(!demand.samplesDisk)

        demand = MonitorDemand()
        demand.diskMenu = true
        #expect(demand.samplesDisk)
        #expect(!demand.samples)
        demand.paused = true
        #expect(!demand.samplesDisk)

        demand.diskMenu = false
        demand.page = true
        demand.paused = false
        #expect(demand.samplesDisk)
        #expect(demand.samples)
        demand.page = false
        #expect(!demand.samplesDisk)
        #expect(!demand.samples)
    }

    @Test func anOpenStartupDiskDetailRetainsOnlyDiskSamplingUntilItCloses() {
        var demand = MonitorDemand()
        let first = UUID()
        let second = UUID()
        demand.diskMenu = true
        let firstOpened = demand.setDetailPopover(.disk, id: first)
        let secondOpened = demand.setDetailPopover(.disk, id: second)
        #expect(firstOpened && secondOpened)
        demand.diskMenu = false
        #expect(demand.samplesDisk)
        #expect(!demand.samples && demand.detailDemand == .init())

        demand.sleeping = true
        #expect(!demand.samplesDisk)
        demand.sleeping = false
        #expect(demand.samplesDisk)
        let firstClosed = demand.setDetailPopover(nil, id: first)
        #expect(firstClosed)
        #expect(demand.samplesDisk)
        let secondClosed = demand.setDetailPopover(nil, id: second)
        #expect(secondClosed)
        #expect(!demand.samplesDisk)
    }

    @Test func hardwareDetailCollectorsFollowOnlyVisibleConsumers() {
        let cpu = UUID()
        let memory = UUID()
        let gpu = UUID()
        let network = UUID()
        var demand = MonitorDemand()
        demand.menu = true
        #expect(demand.samples)
        #expect(demand.detailDemand == SystemMetricsDetailDemand())
        demand.menu = false

        let diskAdded = demand.setDetailPopover(.disk, id: UUID())
        #expect(diskAdded && demand.samplesDisk)
        #expect(!demand.samples)
        let cpuAdded = demand.setDetailPopover(.cpu, id: cpu)
        #expect(cpuAdded)
        #expect(demand.samples)
        #expect(demand.detailDemand == SystemMetricsDetailDemand(processes: true))
        let memoryAdded = demand.setDetailPopover(.memory, id: memory)
        let cpuRemoved = demand.setDetailPopover(nil, id: cpu)
        #expect(memoryAdded)
        #expect(cpuRemoved)
        #expect(demand.detailDemand == SystemMetricsDetailDemand(processes: true))
        let gpuAdded = demand.setDetailPopover(.gpu, id: gpu)
        let networkAdded = demand.setDetailPopover(.network, id: network)
        #expect(gpuAdded)
        #expect(networkAdded)
        #expect(demand.detailDemand == .all)
        let memoryRemoved = demand.setDetailPopover(nil, id: memory)
        let networkRemoved = demand.setDetailPopover(nil, id: network)
        #expect(memoryRemoved)
        #expect(networkRemoved)
        #expect(demand.detailDemand == SystemMetricsDetailDemand(gpuHardware: true))

        demand.page = true
        #expect(demand.detailDemand == SystemMetricsDetailDemand(gpuHardware: true))
        demand.workspaceDetails = true
        #expect(demand.detailDemand == .all)
        demand.paused = true
        #expect(!demand.samples)
        #expect(demand.detailDemand == SystemMetricsDetailDemand())
        demand.paused = false
        demand.page = false
        #expect(demand.detailDemand == SystemMetricsDetailDemand(gpuHardware: true))
        let gpuRemoved = demand.setDetailPopover(nil, id: gpu)
        #expect(gpuRemoved)
        #expect(!demand.samples)
        #expect(demand.detailDemand == SystemMetricsDetailDemand())
    }

    @Test func reopeningDetailsCannotReuseThePreviousPresentationSample() {
        let withoutNetwork = SystemMetricsDetailDemand(processes: true, gpuHardware: true)
        var sampling = MonitorDetailSampling()
        sampling.update(.all)
        let inFlight = sampling.takeDemand()
        sampling.recordSample(inFlight)
        #expect(sampling.available == .all)

        sampling.update(withoutNetwork)
        sampling.update(.all)
        sampling.recordSample(inFlight)
        #expect(sampling.available == withoutNetwork)
        #expect(sampling.needsReset)
        let resetSample = sampling.takeDemand()
        #expect(resetSample == withoutNetwork)
        #expect(!sampling.needsReset)
        sampling.recordSample(resetSample)
        #expect(sampling.available == withoutNetwork)

        let next = sampling.takeDemand()
        #expect(next == .all)
        sampling.recordSample(next)
        #expect(sampling.available == .all)
    }

    @Test func applicationMemoryNeedsVisibleMemoryDetailsAndStopsOnPauseOrSleep() {
        let cpu = UUID()
        let ram = UUID()
        var demand = MonitorDemand()
        demand.menu = true
        _ = demand.setDetailPopover(.cpu, id: cpu)
        #expect(!demand.samplesApplicationMemory)
        demand.page = true
        demand.workspaceDetails = true
        #expect(demand.samplesApplicationMemory)
        _ = demand.setDetailPopover(.memory, id: ram)
        demand.page = false
        #expect(demand.samplesApplicationMemory)
        demand.sleeping = true
        #expect(!demand.samplesApplicationMemory)
        demand.sleeping = false
        demand.paused = true
        #expect(!demand.samplesApplicationMemory)
        demand.paused = false
        #expect(demand.samplesApplicationMemory)
        _ = demand.setDetailPopover(nil, id: ram)
        #expect(!demand.samplesApplicationMemory)
    }

    @Test func networkProcessRankingDistinguishesFreshEmptyFromIndependentExpiry() {
        let now = Date(timeIntervalSince1970: 1_000)
        let process = SystemNetworkProcessUsage(pid: 42, name: "test", uploadBytesPerSecond: 1200, downloadBytesPerSecond: 0)
        let fresh = SystemMetricsSnapshot(sampledAt: now, networkTopProcesses: [process], networkProcessesUpdatedAt: now)
        #expect(HardwareDetailFormatting.networkProcesses(in: fresh, at: now) == [process])
        let empty = SystemMetricsSnapshot(sampledAt: now, networkProcessesUpdatedAt: now)
        #expect(HardwareDetailFormatting.networkProcesses(in: empty, at: now) == [])
        let pending = SystemMetricsSnapshot(sampledAt: now)
        #expect(HardwareDetailFormatting.networkProcesses(in: pending, at: now) == nil)
        let stale = SystemMetricsSnapshot(sampledAt: now, networkTopProcesses: [process],
                                          networkProcessesUpdatedAt: now.addingTimeInterval(-11))
        #expect(HardwareDetailFormatting.networkProcesses(in: stale, at: now) == nil)
        #expect(HardwareDetailFormatting.networkProcesses(in: fresh, at: now.addingTimeInterval(11)) == nil)
    }

    @Test func sleepSuppressesAllCollectorsAndWakeUsesCurrentDemand() {
        let network = UUID()
        var demand = MonitorDemand()
        demand.diskMenu = true
        demand.menu = true
        let networkAdded = demand.setDetailPopover(.network, id: network)
        #expect(networkAdded)
        #expect(demand.samples)
        #expect(demand.samplesDisk)
        #expect(demand.detailDemand.networkProcesses)

        demand.sleeping = true
        #expect(!demand.samples)
        #expect(!demand.samplesDisk)
        #expect(demand.detailDemand == SystemMetricsDetailDemand())
        let networkRemoved = demand.setDetailPopover(nil, id: network)
        #expect(networkRemoved)
        demand.menu = false
        demand.paused = true

        demand.sleeping = false
        #expect(!demand.samplesDisk)
        demand.paused = false
        #expect(demand.samplesDisk)
        #expect(!demand.samples)
        #expect(demand.detailDemand == SystemMetricsDetailDemand())
        #expect(!demand.alerts)
    }

    @Test func stoppingMonitoringOverridesOpenWindowsMenusAndAlerts() {
        var demand = MonitorDemand()
        demand.page = true
        demand.workspaceDetails = true
        demand.hud = true
        demand.projection = true
        demand.menu = true
        demand.diskMenu = true
        demand.alerts = true
        _ = demand.setDetailPopover(.network, id: UUID())
        #expect(demand.samples && demand.samplesDisk && demand.samplesApplicationMemory)

        demand.enabled = false
        #expect(!demand.samples && !demand.samplesDisk && !demand.samplesApplicationMemory)
        #expect(demand.detailDemand == SystemMetricsDetailDemand())

        demand.enabled = true
        #expect(demand.samples && demand.samplesDisk && demand.samplesApplicationMemory)
        #expect(demand.detailDemand == .all)
    }

    @MainActor @Test func devicePollingDoesNotKeepItsOwnerAliveBetweenSamples() async throws {
        let name = "naveway.monitor-release." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var observer: DeviceActivityObserver? = DeviceActivityObserver(defaults: defaults, discover: { [] })
        let released = { [weak observer] in observer == nil }
        observer?.setVisible(true)
        for _ in 0..<100 {
            if observer?.sampled == true { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(observer?.sampled == true)
        observer = nil
        #expect(released())
    }

    @MainActor @Test func releasingDeviceAndTemperatureObserversCancelsPendingReads() async throws {
        let name = "naveway.monitor-cancel." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let samples = OSAllocatedUnfairLock(initialState: (started: 0, cancelled: 0))
        @Sendable func suspendedRead() async {
            samples.withLock { $0.started += 1 }
            do { try await Task.sleep(for: .seconds(5)) }
            catch { if Task.isCancelled { samples.withLock { $0.cancelled += 1 } } }
        }
        var observer: DeviceActivityObserver? = DeviceActivityObserver(defaults: defaults, discover: {
            await suspendedRead()
            return []
        })
        var thermal: ThermalMenu? = ThermalMenu(defaults: defaults, read: {
            await suspendedRead()
            return HardwareReadings()
        })
        observer?.setVisible(true)
        thermal?.showSheet(true)
        for _ in 0..<100 {
            if samples.withLock({ $0.started }) == 2 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(samples.withLock { $0.started } == 2)
        observer = nil
        thermal = nil
        for _ in 0..<100 {
            if samples.withLock({ $0.cancelled }) == 2 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(samples.withLock { $0.cancelled } == 2)
    }

    @MainActor @Test func stopAndResumePreservePreferencesAndDiscardInFlightDeviceAndThermalSamples() async throws {
        let name = "naveway.monitor-stop." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: MonitorReadout.cpu.preferenceKey)
        defaults.set(true, forKey: ThermalMenu.enabledKey)
        defaults.set(true, forKey: DeviceActivityObserver.alertsKey)
        let deviceSamples = MonitorSampleGate()
        let thermalSamples = MonitorSampleGate()
        var notices = 0
        let activity = DeviceActivityObserver(defaults: defaults, discover: {
            let read = await deviceSamples.next()
            return [CaptureDeviceActivity(id: "fixture", name: "Read \(read)", kind: "Camera", busyInAnotherApp: read > 1)]
        }, delivery: { _ in notices += 1 })
        let thermal = ThermalMenu(defaults: defaults, read: {
            HardwareReadings(temperatures: ["Fixture": Double(40 + (await thermalSamples.next()))])
        })
        let model = MonitorModel(defaults: defaults, deviceActivity: activity, thermalMenu: thermal, clearPendingCPUAlert: {})
        model.paused = true
        activity.restore()
        defer {
            model.monitoringEnabled = false
            Task { await deviceSamples.finishFirst(); await thermalSamples.finishFirst() }
        }

        for _ in 0..<100 {
            if await deviceSamples.calls > 0, await thermalSamples.calls > 0 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await deviceSamples.calls == 1)
        #expect(await thermalSamples.calls == 1)
        #expect(model.readoutInserted(.cpu) && thermal.menuInserted && activity.alerts)
        model.monitoringEnabled = false
        model.setReadoutInserted(.cpu, false)
        thermal.setMenuInserted(false)
        #expect(!model.readoutInserted(.cpu) && !thermal.menuInserted && !activity.sampled)
        #expect(model.readoutEnabled(.cpu) && thermal.enabled && activity.alerts)

        let restoredThermal = ThermalMenu(defaults: defaults, read: { HardwareReadings() })
        let restoredActivity = DeviceActivityObserver(defaults: defaults, discover: { [] })
        let restored = MonitorModel(defaults: defaults, deviceActivity: restoredActivity, thermalMenu: restoredThermal, clearPendingCPUAlert: {})
        restoredActivity.restore()
        #expect(!restored.monitoringEnabled && !restored.readoutInserted(.cpu) && !restoredThermal.menuInserted)
        #expect(restored.readoutEnabled(.cpu) && restoredThermal.enabled && restoredActivity.alerts)

        model.monitoringEnabled = true
        try await Task.sleep(for: .milliseconds(35))
        #expect(await deviceSamples.calls == 1)
        #expect(await thermalSamples.calls == 1)
        await deviceSamples.finishFirst()
        await thermalSamples.finishFirst()
        for _ in 0..<100 {
            if activity.sampled, !thermal.readings.temperatures.isEmpty { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(activity.devices.map(\.name) == ["Read 2"] && notices == 0)
        #expect(thermal.readings.temperatures == ["Fixture": 42])
        #expect(model.paused && model.readoutInserted(.cpu) && thermal.menuInserted)
    }

    @Test func historyKeepsMeasuredZeroAndLeavesMissingOrDelayedSamplesDisconnected() {
        let end = Date(timeIntervalSince1970: 1_000)
        let fixture: [(TimeInterval, Double?)] = [(-121, 5), (-20, 0), (-18, 10), (-16, nil),
                                                (-14, 25), (-12, 30), (0, 50), (1, 60)]
        let history = fixture.map { offset, cpu in
            MonitorModel.Point(date: end.addingTimeInterval(offset), cpu: cpu, gpu: nil, memory: 40)
        }
        let cpu = MonitorHistorySeries(readout: .cpu, history: history, end: end)
        #expect(cpu.segments.map { $0.readings.map(\.value) } == [[0, 10], [25, 30], [50]])
        let gpu = MonitorHistorySeries(readout: .gpu, history: history, end: end)
        #expect(gpu.segments.isEmpty)
        let memory = MonitorHistorySeries(readout: .memory, history: history, end: end)
        #expect(memory.segments.map { $0.readings.count } == [5, 1])
    }

    @Test func historyScrollsUnderFixedTicksWithoutRoundingSampleTimes() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(MonitorHistorySeries.timeDomain == -120.0...0)
        #expect(MonitorHistorySeries.timeTicks == [-120, -60, 0])
        for shift in [0.0, 2.125, 86_400] {
            let end = start.addingTimeInterval(shift)
            let offsets: [TimeInterval] = [-120.25, -120, -62.5, -59.75, -2.125, 0, 0.25]
            let history = offsets.map { offset in
                MonitorModel.Point(date: end.addingTimeInterval(offset), cpu: 0, gpu: 10, memory: 25)
            }
            for readout in [MonitorReadout.cpu, .gpu, .memory] {
                let series = MonitorHistorySeries(readout: readout, history: history, end: end)
                #expect(series.segments.map { $0.readings.map(\.offset) } == [[-120], [-62.5, -59.75], [-2.125, 0]])
            }
        }
    }

    @Test func multicoreProcessCPUAndZeroMemoryRemainValidReadings() {
        let locale = Locale(identifier: "en_US_POSIX")
        #expect(HardwareDetailFormatting.processCPUPercent(132.5, locale: locale) == "132.5%")
        #expect(HardwareDetailFormatting.processCPUPercent(0, locale: locale) == "0.0%")
        #expect(HardwareDetailFormatting.processCPUPercent(.infinity, locale: locale) == "—")
        #expect(HardwareDetailFormatting.processCPUPercent(-1, locale: locale) == "—")
        #expect(HardwareDetailFormatting.memoryBytes(0, locale: locale) == "0 B")
        #expect(HardwareDetailFormatting.memoryBytes(1_073_741_824, locale: locale) == "1.0 GiB")
        #expect(HardwareDetailFormatting.memoryBytes(nil, locale: locale) == "—")
    }

    @Test func startupDiskSpaceRejectsInvalidAndExpiredCapacityButAllowsAFullDisk() throws {
        let now = Date(timeIntervalSince1970: 1_000)
        #expect(StartupDiskSpace(totalBytes: 0, availableBytes: 0, sampledAt: now) == nil)
        #expect(StartupDiskSpace(totalBytes: 500, availableBytes: 501, sampledAt: now) == nil)
        let fullDisk = try #require(StartupDiskSpace(totalBytes: 500, availableBytes: 0, sampledAt: now))
        #expect(fullDisk.usedBytes == 500)
        #expect(fullDisk.availableBytes == 0)
        #expect(fullDisk.fresh(at: now.addingTimeInterval(16)) == fullDisk)
        #expect(fullDisk.fresh(at: now.addingTimeInterval(36)) == nil)
        #expect(fullDisk.fresh(at: now.addingTimeInterval(-1)) == nil)
    }
}

private actor MonitorSampleGate {
    private(set) var calls = 0
    private var unblock: CheckedContinuation<Void, Never>?
    private var released = false

    func next() async -> Int {
        calls += 1
        let number = calls
        if number == 1, !released { await withCheckedContinuation { unblock = $0 } }
        return number
    }

    func finishFirst() {
        released = true
        unblock?.resume()
        unblock = nil
    }
}
