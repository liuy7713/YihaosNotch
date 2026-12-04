import AppKit
import EventKit
import Foundation
import Testing
@testable import YihaosNotch

/// Access granted in System Settings while the app runs: the store is reset once, so
/// events appear without a relaunch, and never on ordinary opens. EventKit's types
/// only: nothing here asks it anything.
@MainActor
struct CalendarAccessTests {
    private final class FakeStore: EventStore {
        var resets = 0
        func reset() { resets += 1 }
        func calendars(for entityType: EKEntityType) -> [EKCalendar] { [] }
        func predicateForEvents(withStart startDate: Date, end endDate: Date, calendars: [EKCalendar]?) -> NSPredicate {
            NSPredicate(value: false)
        }
        func events(matching predicate: NSPredicate) -> [EKEvent] { [] }
        func requestFullAccessToEvents(completion: @escaping @Sendable (Bool, (any Error)?) -> Void) {
            Issue.record("asked for access")
        }
    }

    @MainActor
    private final class Setup {
        let store = FakeStore()
        var status = CalendarService.Access.denied
        lazy var service = CalendarService(store: store, status: { self.status })
    }

    @Test func resetsOnceWhenAccessIsGrantedWhileRunning() {
        let setup = Setup()
        let service = setup.service
        service.start(requestingAccess: false)
        defer { service.stop() }
        #expect(service.access == .denied)
        #expect(setup.store.resets == 0)

        // Granted in System Settings, then the notch is opened.
        setup.status = .granted
        service.noteOpened()
        #expect(service.access == .granted)
        #expect(setup.store.resets == 1)

        // Ordinary opens and refreshes after that don't reset.
        service.noteOpened()
        service.noteOpened()
        service.refresh()
        #expect(setup.store.resets == 1)
    }

    /// Already allowed at launch: the first load resets (as it always has), later
    /// opens don't. Revoked and granted again: one more reset.
    @Test func grantedAtLaunchThenRevokedAndGrantedAgain() {
        let setup = Setup()
        setup.status = .granted
        let service = setup.service
        service.start(requestingAccess: false)
        defer { service.stop() }
        #expect(setup.store.resets == 1)
        service.noteOpened()
        #expect(setup.store.resets == 1)

        setup.status = .denied
        service.noteOpened()
        #expect(service.access == .denied)
        setup.status = .granted
        service.noteOpened()
        #expect(setup.store.resets == 2)
    }

    /// Settings shows the new access when the app comes back to the front, without
    /// the notch being opened.
    @Test func comingBackToTheAppPicksUpAccess() {
        let setup = Setup()
        let service = setup.service
        service.start(requestingAccess: false)
        defer { service.stop() }
        setup.status = .granted
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        #expect(service.access == .granted)
        #expect(setup.store.resets == 1)
    }
}
