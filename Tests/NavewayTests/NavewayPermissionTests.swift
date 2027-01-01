import AVFoundation
import Foundation
import Testing
import UserNotifications
@testable import Naveway

@MainActor
struct NavewayPermissionTests {
    @Test func selectedAppGrantMustSurviveScrollPreflightWithoutBeingPromotedToFullAccess() async {
        var requests = 0
        let permission = NavewayPermissionState(permission: .accessibility, check: { .limited },
                                                ask: { requests += 1 })
        await permission.refreshForDisplay()
        let region = CGRect(x: 0.1, y: 0.2, width: 0.6, height: 0.6)
        #expect(LiveScrollInput.automatic.canStart(in: region, accessibility: permission.access))
        let allowed = LiveScrollInput.automatic.checkAccess(permission) { .limited }
        #expect(allowed)
        #expect(permission.access == .limited)
        await permission.request()
        #expect(requests == 0)
    }

    @Test func accessibilityChecksAreScopedToTheTargetAndObserveChanges() {
        var permitted = Set(["com.apple.TextEdit"])
        var global = false
        var enabled = true
        var queried = 0
        let auth = AccessibilityAuthorization(trusted: { enabled }, permitsTarget: { id in
            queried += 1
            return global || id.map { permitted.contains($0) } == true
        })
        #expect(auth.scope == .limited)
        #expect(auth.permits(bundleID: "com.apple.TextEdit"))
        #expect(!auth.permits(bundleID: "com.example.NotApproved"))
        #expect(!auth.permits(bundleID: ""))
        #expect(!auth.permits(bundleID: nil))
        permitted.removeAll()
        #expect(!auth.permits(bundleID: "com.apple.TextEdit"))
        global = true
        #expect(auth.scope == .granted)
        #expect(auth.permits(bundleID: nil))
        #expect(auth.permits(bundleID: "com.example.NotApproved"))
        enabled = false
        let previous = queried
        #expect(auth.scope == .requestable)
        #expect(!auth.permits(bundleID: "com.apple.TextEdit"))
        #expect(queried == previous)
    }

    @Test func microphoneChecksNeverPromptAndKeepRestrictedSeparateFromDenied() async {
        var requests = 0
        var status = AVAuthorizationStatus.notDetermined
        let microphone = NavewayPermissionState(permission: .microphone, check: { .microphone(status) },
                                                 ask: { requests += 1; status = .authorized })
        let statuses: [(AVAuthorizationStatus, NavewayPermission.Access)] = [
            (.notDetermined, .requestable), (.authorized, .granted), (.denied, .denied),
            (.restricted, .restricted), (.notDetermined, .requestable)
        ]
        for (current, expected) in statuses {
            status = current
            let allowed = microphone.preflightMicrophone { status }
            #expect(allowed == (expected == .granted) && microphone.access == expected)
            if current == .denied || current == .restricted { await microphone.request() }
            #expect(requests == 0)
        }
        await microphone.request()
        #expect(microphone.access == .granted && requests == 1)
        let other = NavewayPermissionState(permission: .screenRecording)
        #expect(!other.preflightMicrophone { .authorized } && other.access == nil)
    }

    @Test func automaticScrollKeepsTheSelectionWhenAccessIsMissingOrRevoked() async {
        var granted = false
        var requests = 0
        let state = NavewayPermissionState(permission: .accessibility, check: { granted ? .granted : .requestable },
                                            ask: { requests += 1; granted = true })
        let selection = CGRect(x: 0.1, y: 0.25, width: 0.4, height: 0.5)
        let automatic = LiveScrollInput.automatic
        #expect(!automatic.canStart(in: selection, accessibility: state.access))
        for _ in 0..<5 {
            let allowed = automatic.checkAccess(state) { granted ? .granted : .requestable }
            #expect(!allowed && state.access == .requestable)
        }
        #expect(!automatic.canStart(in: selection, accessibility: state.access) && requests == 0)
        await state.request()
        #expect(automatic.canStart(in: selection, accessibility: state.access) && requests == 1)
        #expect(!automatic.canStart(in: nil, accessibility: state.access))
        granted = false
        let allowed = automatic.checkAccess(state) { granted ? .granted : .requestable }
        #expect(!allowed && state.access == .requestable && requests == 1)
        #expect(LiveScrollInput.manual.canStart(in: selection, accessibility: state.access))
        #expect(!state.preflightScreenCapture { true })
        #expect(state.access == .requestable)
    }

    @Test func manualKeyboardAndPanoramaNeverQueryAccessibilityForScrolling() {
        let region = CGRect(x: 0.2, y: 0.3, width: 0.7, height: 0.6)
        let state = NavewayPermissionState(permission: .accessibility)
        var calls = 0
        for choice in [LiveScrollInput.manual, .keyboard, .automatic.resolved(for: .panorama)] {
            #expect(choice.canStart(in: region, accessibility: .denied))
            #expect(!choice.canStart(in: CGRect(x: 0, y: 0, width: 0.01, height: 1), accessibility: .granted))
            let allowed = choice.checkAccess(state) { calls += 1; return .requestable }
            #expect(allowed)
        }
        #expect(calls == 0 && state.access == nil)
        #expect(LiveScrollInput.automatic.resolved(for: .right) == .automatic)
        #expect(LiveScrollInput.automatic.resolved(for: .panorama) == .manual)
        #expect(LiveScrollInput.keyboard.resolved(for: .panorama) == .keyboard)
    }

    @Test func staleAccessibilityRefreshCannotRestoreRevokedScrollAccess() async {
        let (started, signal) = AsyncStream<Void>.makeStream()
        var reply: CheckedContinuation<NavewayPermission.Access, Never>?
        let state = NavewayPermissionState(permission: .accessibility, check: {
            await withCheckedContinuation {
                reply = $0
                signal.yield()
            }
        })
        let update = Task { await state.refresh() }
        for await _ in started { break }
        let allowed = LiveScrollInput.automatic.checkAccess(state) { .requestable }
        reply?.resume(returning: .granted)
        let applied = await update.value
        #expect(!applied && !allowed && state.access == .requestable)
    }

    @Test func captureActionsUpdateTheNoticeWithoutPromptingForScreenAccess() async {
        var requests = 0
        var granted = false
        let state = NavewayPermissionState(permission: .screenRecording,
                                            check: { granted ? .granted : .requestable },
                                            ask: { requests += 1; granted = true })
        for _ in 0..<8 {
            let allowed = state.preflightScreenCapture { granted }
            #expect(!allowed && state.access == .requestable)
        }
        #expect(requests == 0)
        await state.request()
        #expect(requests == 1 && state.access == .granted)
        granted = false
        let revoked = state.preflightScreenCapture { granted }
        #expect(!revoked && state.access == .requestable && requests == 1)
        granted = true
        let restored = state.preflightScreenCapture { granted }
        #expect(restored && state.access == .granted && requests == 1)
    }

    @Test func freshCaptureCheckOverridesPendingPermissionRefresh() async {
        let (started, signal) = AsyncStream<Void>.makeStream()
        var reply: CheckedContinuation<NavewayPermission.Access, Never>?
        let state = NavewayPermissionState(permission: .screenRecording, check: {
            await withCheckedContinuation {
                reply = $0
                signal.yield()
            }
        })
        let update = Task { await state.refresh() }
        for await _ in started { break }
        let allowed = state.preflightScreenCapture { false }
        reply?.resume(returning: .granted)
        let applied = await update.value
        #expect(!allowed && !applied && state.access == .requestable)
    }

    @Test func screenPreflightCannotChangeOtherPermissionChoices() async {
        let state = NavewayPermissionState(permission: .microphone, check: { .denied })
        await state.refresh()
        let allowed = state.preflightScreenCapture {
            Issue.record("A different permission should not probe screen capture")
            return true
        }
        #expect(!allowed && state.access == .denied)
    }

    @Test func distinguishesNotificationDeliveryFromVisibleAlerts() {
        typealias Access = NavewayPermission.Access
        #expect(Access.notifications(.notDetermined, alerts: .disabled) == .requestable)
        #expect(Access.notifications(.denied, alerts: .disabled) == .denied)
        #expect(Access.notifications(.provisional, alerts: .enabled) == .quiet)
        #expect(Access.notifications(.authorized, alerts: .disabled) == .quiet)
        #expect(Access.notifications(.authorized, alerts: .enabled) == .granted)
    }

    @Test func alertSwitchesRespectExistingNotificationAccessWithoutAskingAgain() async throws {
        var current = NavewayPermission.Access.granted
        var prompts = 0
        let state = NavewayPermissionState(permission: .notifications, check: { current }, ask: {
            prompts += 1
            current = .denied
        })
        for value in [NavewayPermission.Access.granted, .quiet, .denied, .restricted, .granted] {
            current = value
            let allowed = try await state.authorizeNotifications()
            #expect(allowed == (value == .granted || value == .quiet))
            #expect(state.access == value && !state.requesting)
        }
        #expect(prompts == 0)
        current = .requestable
        let declined = try await state.authorizeNotifications()
        let repeated = try await state.authorizeNotifications()
        #expect(!declined && !repeated && prompts == 1 && state.access == .denied)
        let other = NavewayPermissionState(permission: .microphone, check: { .requestable }, ask: { prompts += 1 })
        let wrongPermission = try await other.authorizeNotifications()
        #expect(!wrongPermission && prompts == 1 && other.access == nil)
    }

    @Test func becomingActiveDuringNotificationPreflightPreservesExistingAccess() async throws {
        try await overlapNotificationRefresh(afterPrompt: false, result: .granted)
    }

    @Test func becomingActiveAfterConsentKeepsQuietNotificationAccessForAllSwitches() async throws {
        try await overlapNotificationRefresh(afterPrompt: true, result: .quiet)
    }

    @Test func refreshDuringNotificationDenialSharesTheDecisionAndNeverRetries() async throws {
        try await overlapNotificationRefresh(afterPrompt: true, result: .denied)
    }

    @Test func cancellingOneSwitchDoesNotHideExistingAccessFromAnotherSwitch() async throws {
        for value in [NavewayPermission.Access.granted, .quiet, .denied, .requestable] {
            try await overlapNotificationRefresh(afterPrompt: false, result: value, cancelInitial: true)
        }
    }

    private func overlapNotificationRefresh(afterPrompt: Bool, result: NavewayPermission.Access,
                                            cancelInitial: Bool = false) async throws {
        var checks = 0, prompts = 0
        var finish: CheckedContinuation<NavewayPermission.Access, Never>?
        let (events, signal) = AsyncStream<Void>.makeStream()
        let state = NavewayPermissionState(permission: .notifications, check: {
            checks += 1
            if afterPrompt && checks == 1 { return .requestable }
            if finish != nil { return result }
            return await withCheckedContinuation { finish = $0; signal.yield() }
        }, ask: { prompts += 1 })
        var updates = events.makeAsyncIterator()
        let cpu = Task { try await state.authorizeNotifications() }
        _ = await updates.next()
        let device = Task { signal.yield(); return try await state.authorizeNotifications() }
        _ = await updates.next()
        await state.refreshForDisplay()
        await state.refreshForDisplay()
        if cancelInitial { cpu.cancel() }
        finish?.resume(returning: result)
        let cpuAllowed = try await cpu.value
        let deviceAllowed = try await device.value
        let allowed = result == .granted || result == .quiet
        #expect(state.access == result && !state.requesting)
        #expect(cpuAllowed == (allowed && !cancelInitial) && deviceAllowed == allowed)
        #expect(checks == (afterPrompt ? 2 : 1))
        #expect(prompts == (afterPrompt ? 1 : 0))

        // A later status read must no longer observe the completed request.
        await state.refreshForDisplay()
        #expect(checks == (afterPrompt ? 3 : 2))
    }

    @Test func simultaneousAlertSwitchesJoinTheSettingsRequestAndSeeTheSameResult() async throws {
        var current = NavewayPermission.Access.requestable
        var checks = 0, prompts = 0
        let (events, signal) = AsyncStream<Void>.makeStream()
        var finish: CheckedContinuation<Void, Never>?
        let state = NavewayPermissionState(permission: .notifications, check: {
            checks += 1
            return current
        }, ask: {
            prompts += 1
            await withCheckedContinuation { finish = $0; signal.yield() }
            current = .quiet
        })
        await state.refresh()
        let settings = Task { await state.request() }
        var eventsIterator = events.makeAsyncIterator()
        _ = await eventsIterator.next()
        let cpu = Task { signal.yield(); return try await state.authorizeNotifications() }
        let device = Task { signal.yield(); return try await state.authorizeNotifications() }
        _ = await eventsIterator.next()
        _ = await eventsIterator.next()
        #expect(state.requesting && prompts == 1 && checks == 2)
        finish?.resume()
        await settings.value
        let cpuAllowed = try await cpu.value
        let deviceAllowed = try await device.value
        #expect(cpuAllowed && deviceAllowed && state.access == .quiet)
        #expect(!state.requesting && prompts == 1 && checks == 3)
    }

    @Test func notificationErrorReleasesWaitingSwitchesAndAllowsAnExplicitRetry() async throws {
        var current = NavewayPermission.Access.requestable
        var attempts = 0
        let (events, signal) = AsyncStream<Void>.makeStream()
        var finish: CheckedContinuation<Void, Never>?
        let state = NavewayPermissionState(permission: .notifications, check: { current }, ask: {
            attempts += 1
            if attempts == 1 {
                await withCheckedContinuation { finish = $0; signal.yield() }
                throw CocoaError(.fileReadUnknown)
            }
            current = .granted
        })
        let first = Task { try await state.authorizeNotifications() }
        var eventsIterator = events.makeAsyncIterator()
        _ = await eventsIterator.next()
        let second = Task { signal.yield(); return try await state.authorizeNotifications() }
        _ = await eventsIterator.next()
        finish?.resume()
        await #expect(throws: CocoaError.self) { try await first.value }
        await #expect(throws: CocoaError.self) { try await second.value }
        #expect(!state.requesting && attempts == 1)
        let retried = try await state.authorizeNotifications()
        #expect(retried && attempts == 2 && state.access == .granted)
    }

    @Test func cancellingNotificationPreflightDoesNotTriggerASystemPrompt() async throws {
        var prompts = 0
        var finish: CheckedContinuation<NavewayPermission.Access, Never>?
        let (events, signal) = AsyncStream<Void>.makeStream()
        let state = NavewayPermissionState(permission: .notifications, check: {
            await withCheckedContinuation { finish = $0; signal.yield() }
        }, ask: { prompts += 1 })
        let first = Task { try await state.authorizeNotifications() }
        for await _ in events { break }
        first.cancel()
        finish?.resume(returning: .requestable)
        let allowed = try await first.value
        #expect(!allowed && !state.requesting && prompts == 0)
    }

    @Test func openingOrRefreshingNeverPromptsAndOnlyRequestableAccessCanAsk() async {
        var current = NavewayPermission.Access.requestable
        var requests = 0
        let state = NavewayPermissionState(permission: .photos, check: { current }, ask: { requests += 1 })
        await state.refresh()
        await state.refresh()
        #expect(requests == 0)
        current = .limited
        await state.request()
        #expect(state.access == .limited)
        for status in [NavewayPermission.Access.denied, .restricted, .limited, .granted] {
            current = status
            await state.refresh()
            await state.request()
            #expect(state.access == status)
        }
        #expect(requests == 0)
    }

    @Test func requestRefreshesOnlyItsOwnPermissionAndIgnoresDoubleClicks() async {
        var current = NavewayPermission.Access.requestable
        var requests = 0
        let (started, signal) = AsyncStream<Void>.makeStream()
        var finish: CheckedContinuation<Void, Never>?
        let microphone = NavewayPermissionState(permission: .microphone, check: { current }, ask: {
            requests += 1
            await withCheckedContinuation {
                finish = $0
                signal.yield()
            }
            current = .granted
        })
        let screen = NavewayPermissionState(permission: .screenRecording, check: { .requestable })
        await microphone.refresh()
        let task = Task { await microphone.request() }
        for await _ in started { break }
        #expect(microphone.requesting)
        await screen.refresh()
        await microphone.request()
        finish?.resume()
        await task.value
        #expect(requests == 1)
        #expect(!microphone.requesting)
        #expect(microphone.access == .granted)
        #expect(screen.access == .requestable)
    }

    @Test func oldStatusCannotReplaceANewerCheck() async {
        let (started, signal) = AsyncStream<Void>.makeStream()
        var finish: CheckedContinuation<NavewayPermission.Access, Never>?
        let state = NavewayPermissionState(permission: .notifications, check: {
            if finish != nil { return .granted }
            return await withCheckedContinuation {
                finish = $0
                signal.yield()
            }
        })
        let task = Task { await state.refresh() }
        for await _ in started { break }
        await state.refresh()
        finish?.resume(returning: .denied)
        let accepted = await task.value
        #expect(!accepted)
        #expect(state.access == .granted)
    }

    @Test func staleRequestPreflightCannotPromptWhileANewerCheckIsPending() async {
        let (started, signal) = AsyncStream<Void>.makeStream()
        var pending: [CheckedContinuation<NavewayPermission.Access, Never>] = []
        var observe = false
        var requests = 0
        let state = NavewayPermissionState(permission: .notifications, check: {
            guard observe else { return .requestable }
            return await withCheckedContinuation {
                pending.append($0)
                signal.yield()
            }
        }, ask: { requests += 1 })
        await state.refresh()
        observe = true
        let request = Task { await state.request() }
        var iterator = started.makeAsyncIterator()
        _ = await iterator.next()
        let update = Task { await state.refresh() }
        _ = await iterator.next()
        observe = false
        pending[0].resume(returning: .requestable)
        await request.value
        pending[1].resume(returning: .granted)
        _ = await update.value
        #expect(requests == 0)
        #expect(state.access == .granted && !state.requesting)
    }

    @Test func windowSetOnlyLoadsWithAccessAndDropsReusedWindowIDs() async {
        var status = NavewayPermission.Access.requestable
        let permission = NavewayPermissionState(permission: .screenRecording, check: { status })
        let first = WindowSetWindow(id: 1, processID: 11, label: "First")
        let second = WindowSetWindow(id: 2, processID: 22, label: "Second")
        let replacement = WindowSetWindow(id: 2, processID: 33, label: "Replacement")
        var loads = 0
        let picker = WindowSetPicker(permission: permission) {
            loads += 1
            return loads == 1 ? [first, second] : [first, replacement]
        }
        await permission.refresh()
        await picker.refresh()
        #expect(picker.windows.isEmpty && loads == 0)
        status = .granted
        await permission.refresh()
        await picker.refresh()
        #expect(picker.windows.count == 2)
        picker.selection = [first.identity, second.identity]
        await picker.refresh()
        #expect(picker.selection == [first.identity])
        status = .requestable
        await permission.refresh()
        await picker.refresh()
        #expect(picker.selection.isEmpty && picker.windows.isEmpty)
        #expect(loads == 2)
    }

    @Test func lateWindowListCannotReappearAfterRevocationAndRegrant() async {
        var status = NavewayPermission.Access.granted
        let permission = NavewayPermissionState(permission: .screenRecording, check: { status })
        let (started, signal) = AsyncStream<Void>.makeStream()
        var finish: CheckedContinuation<[WindowSetWindow], Never>?
        let fresh = WindowSetWindow(id: 3, processID: 55, label: "Current")
        let picker = WindowSetPicker(permission: permission) {
            if finish != nil { return [fresh] }
            return await withCheckedContinuation {
                finish = $0
                signal.yield()
            }
        }
        await permission.refresh()
        let task = Task { await picker.refresh() }
        for await _ in started { break }
        status = .requestable
        await permission.refresh()
        await picker.refresh()
        #expect(!picker.loading && picker.windows.isEmpty)
        status = .granted
        await permission.refresh()
        await picker.refresh()
        finish?.resume(returning: [WindowSetWindow(id: 4, processID: 99, label: "Old")])
        await task.value
        #expect(picker.windows.map(\.identity) == [fresh.identity])
        #expect(picker.error == nil && !picker.loading)
    }
}
