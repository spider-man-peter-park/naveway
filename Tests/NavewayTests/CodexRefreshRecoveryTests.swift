import CodexMeterCore
import Foundation
import Testing
@testable import Naveway

struct CodexRefreshRecoveryTests {
    @Test func backgroundReadsNeedConsentDemandAndAnAwakeSystem() {
        let policy = CodexAutomaticRefreshPolicy(optedIn: true, hasDemand: true, sleeping: false, pathAvailable: nil)
        #expect(policy.permitsAccountRead)
        var modified = policy
        modified.optedIn = false
        #expect(!modified.permitsAccountRead)
        modified = policy
        modified.hasDemand = false
        #expect(!modified.permitsAccountRead)
        modified = policy
        modified.sleeping = true
        #expect(!modified.permitsAccountRead)
        modified = policy
        modified.pathAvailable = false
        #expect(!modified.permitsAccountRead)
    }

    @Test func initialPathIsNotAReconnectAndFailuresExtendCooldown() {
        var events = RecoveryEventPolicy()
        let initial = events.pathChanged(available: true)
        #expect(!initial)
        _ = events.pathChanged(available: false)
        events.willSleep()
        let asleepReconnect = events.pathChanged(available: true)
        #expect(!asleepReconnect)
        let canRefreshOnWake = events.didWake()
        #expect(canRefreshOnWake)
        _ = events.pathChanged(available: false)
        let awakeReconnect = events.pathChanged(available: true)
        #expect(awakeReconnect)

        let now = Date(timeIntervalSince1970: 1_000)
        var gate = RecoveryRefreshGate(minimumInterval: 60, maximumBackoff: 900)
        gate.began(at: now)
        gate.finished(success: false)
        gate.finished(success: false)
        #expect(gate.delay(at: now.addingTimeInterval(75)) == 45)
        gate.finished(success: true)
        #expect(gate.delay(at: now.addingTimeInterval(75)) == 0)
    }
}
