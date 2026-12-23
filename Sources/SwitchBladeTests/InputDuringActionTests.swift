import AppKit
import Carbon.HIToolbox
@testable import SwitchBladeCore

/// Quit and hide can wait 2 s for an app that asks about unsaved work. Keys
/// pressed meanwhile used to be dropped, or left the panel up with no modifier
/// held.
enum InputDuringActionTests {
    static let all: [(String, @MainActor () async throws -> Void)] = [
        ("InputDuringAction/tabDuringQuitMovesAndKeepsPanel", tabDuringQuit),
        ("InputDuringAction/tabDuringQuitThenReleaseSwitches", tabThenRelease),
        ("InputDuringAction/releaseDuringQuitClosesPanelAtOnce", releaseDuringQuit),
        ("InputDuringAction/newSwitchDoesNotWaitForAnOldQuit", newSwitchDuringQuit),
        ("InputDuringAction/quitOfAnotherWindowOfTheAppMovesSelection", quitRemovesSiblingSelection),
        ("InputDuringAction/quittingAppComingForwardClosesPanel", quittingAppActivates),
        ("InputDuringAction/firstOfTwoQuittingAppsComingForwardClosesPanel", firstOfTwoQuits),
        ("InputDuringAction/oldQuitKeepsNewerOpenReconciling", oldQuitKeepsReconciling),
        ("InputDuringAction/scanFromBeforeQuitCannotRestoreRow", scanBeforeQuit),
        ("InputDuringAction/enterOnQuittingAppStillSwitches", enterOnQuittingApp),
        ("InputDuringAction/failedQuitKeepsPanelWhileHeld", failedQuitWhileHeld),
        ("InputDuringAction/releaseDuringCloseSwitchesAfterwards", releaseDuringClose),
        ("InputDuringAction/tabDuringCloseMovesAtOnce", tabDuringClose)
    ]

    @MainActor private final class Fixture {
        let store: SwitcherStore
        let catalog: MockWindowCatalog
        let activator: MockWindowActivator
        var returned: [pid_t] = []
        var flags: CGEventFlags = []
        init(rows: [WindowItem]? = nil) {
            (store, catalog, activator, _) = makeStore(activationWarmupWindow: -1, initialFrontmostAppPID: 100)
            store.deferredModifierFlags = { [unowned self] in flags }
            store.onReturnFocus = { [unowned self] pid in returned.append(pid); return true }
            catalog.visibleItems = rows ?? [
                makeItem(id: 1, pid: 100, appName: "A", isFrontmostApp: true),
                makeItem(id: 2, pid: 200, appName: "B"), makeItem(id: 3, pid: 300, appName: "C")
            ]
        }
        /// Opens on row 2 and starts a quit that takes `delay` nanoseconds.
        func openAndQuit(delay: UInt64 = 80_000_000) async {
            await openSwitcher(store)
            activator.actionDelayNanoseconds = delay
            press(kVK_ANSI_Q)
        }
        func press(_ key: Int, _ modifiers: NSEvent.ModifierFlags = .command) {
            _ = store.handleKeyDown(makeKeyDownEvent(keyCode: key, modifiers: modifiers))
        }
    }

    @MainActor private static func tabDuringQuit() async throws {
        let f = Fixture(); defer { f.store.cancel() }
        await f.openAndQuit()
        f.store.requestCycle(forward: true)
        try expectEqual(f.store.selectedID, 3, "navigation does not wait for the quit")
        try await waitUntilTrue("quit") { !f.store.items.contains { $0.pid == 200 } }
        try expect(f.store.isVisible, "the user moved on, so the panel stays")
        try expectEqual(f.store.items.map(\.id), [1, 3])
        try expectEqual(f.store.selectedID, 3)
    }

    @MainActor private static func tabThenRelease() async throws {
        let f = Fixture(); defer { f.store.cancel() }
        await f.openAndQuit(delay: 40_000_000)
        f.store.requestCycle(forward: true)
        f.store.handleModifierRelease()
        try await waitUntilTrue("switch") { !f.store.isVisible }
        try expectEqual(f.activator.activatedItems.map(\.id), [3])
        try await waitUntilTrue("quit") { f.activator.quitItems.count == 1 }
        await runPendingMainTasks()
        try expectEqual(f.returned, [], "the quit completing later must not pull focus from the chosen window")
    }

    @MainActor private static func releaseDuringQuit() async throws {
        for succeeds in [true, false] {
            let f = Fixture(); defer { f.store.cancel() }
            f.activator.quitSucceeds = succeeds
            await f.openAndQuit()
            f.store.handleModifierRelease()
            try expect(!f.store.isVisible, "no modifier is held, so the panel must not wait for the quit")
            try expectEqual(f.returned, [100])
            try await waitUntilTrue("quit") { f.activator.quitItems.count == 1 }
            await runPendingMainTasks()
            try expect(!f.store.isVisible)
            try expectEqual(f.returned, [100])
            try expect(f.activator.activatedItems.isEmpty, "releasing after Cmd+Q is not a switch to that app")
        }
    }

    @MainActor private static func newSwitchDuringQuit() async throws {
        let f = Fixture(); defer { f.store.cancel() }
        f.activator.quitSucceeds = false
        await f.openAndQuit(delay: 1_500_000_000)
        f.store.handleModifierRelease()
        try await waitUntilTrue("quit start") { f.activator.startedActionCount == 1 }
        try await Task.sleep(nanoseconds: 20_000_000) // the mock has read its delay
        f.activator.actionDelayNanoseconds = 0
        f.store.requestCycle(forward: true)
        f.store.requestCycle(forward: true)
        f.store.handleModifierRelease()
        try await waitUntilTrue("switch") { !f.activator.activatedItems.isEmpty }
        try expectEqual(f.activator.activatedItems.map(\.id), [3])
        try expect(f.activator.quitItems.isEmpty, "the switch finished while the quit was still pending")
    }

    @MainActor private static func quitRemovesSiblingSelection() async throws {
        let f = Fixture(rows: [
            makeItem(id: 1, pid: 100, appName: "A", isFrontmostApp: true), makeItem(id: 2, pid: 200, appName: "B"),
            makeItem(id: 4, pid: 200, appName: "B", title: "Second"), makeItem(id: 3, pid: 300, appName: "C")
        ])
        defer { f.store.cancel() }
        await f.openAndQuit()
        f.store.requestCycle(forward: true)
        try expectEqual(f.store.selectedID, 4)
        try await waitUntilTrue("quit") { f.store.items.count == 2 }
        try expect(f.store.isVisible)
        try expect(f.store.items.contains { $0.id == f.store.selectedID }, "selection must point at a listed row")
    }

    /// The app shows its save dialog and activates itself.
    @MainActor private static func quittingAppActivates() async throws {
        let f = Fixture(); defer { f.store.cancel() }
        f.activator.quitSucceeds = false
        await f.openAndQuit()
        f.store.handleAppActivation(pid: 200)
        try expect(!f.store.isVisible)
        try await waitUntilTrue("quit") { f.activator.quitItems.count == 1 }
        await runPendingMainTasks()
        try expectEqual(f.returned, [], "the dialog keeps the keyboard")
    }

    @MainActor private static func firstOfTwoQuits() async throws {
        let f = Fixture(); defer { f.store.cancel() }
        f.activator.quitSucceeds = false
        await f.openAndQuit(delay: 200_000_000)
        f.store.requestCycle(forward: true)
        f.press(kVK_ANSI_Q)
        f.store.handleAppActivation(pid: 200)
        try expect(!f.store.isVisible, "the first app's save dialog owns the keyboard")
    }

    /// The first open's quit completes while the next open is reconciling.
    @MainActor private static func oldQuitKeepsReconciling() async throws {
        let f = Fixture(); defer { f.store.cancel() }
        await f.openAndQuit(delay: 120_000_000)
        f.store.handleModifierRelease()
        await f.store.warmPreviewCache(context: "seed")
        f.catalog.visibleItems = [makeItem(id: 1, pid: 100, appName: "A"), makeItem(id: 9, pid: 900, appName: "New"),
                                  makeItem(id: 3, pid: 300, appName: "C")]
        f.catalog.visibleSnapshotDelayNanoseconds = 250_000_000
        f.store.requestCycle(forward: true)
        try await waitUntilTrue("new window") { f.store.items.contains { $0.id == 9 } }
        try expect(!f.store.items.contains { $0.pid == 200 })
        try expectEqual(f.store.selectedID, f.store.items[1].id, "the default follows its position")
    }

    @MainActor private static func scanBeforeQuit() async throws {
        let f = Fixture(); defer { f.store.cancel() }
        await f.store.warmPreviewCache(context: "seed")
        let scans = f.catalog.visibleSnapshotCount
        f.catalog.visibleSnapshotDelayNanoseconds = 200_000_000
        let healed = LockedValue(false)
        let previousObserver = PerformanceDiagnostics.testObserver.value
        PerformanceDiagnostics.testObserver.value = staleRefreshObserver(healed, previousObserver)
        defer { PerformanceDiagnostics.testObserver.value = previousObserver }
        f.store.requestCycle(forward: true)
        try await waitUntilTrue("scan start") { f.catalog.visibleSnapshotCount > scans }
        f.press(kVK_ANSI_Q)
        f.store.requestCycle(forward: true)
        try await waitUntilTrue("reconciliation") { healed.value }
        try expectEqual(f.activator.quitItems.count, 1)
        try expectEqual(f.store.items.map(\.id), [1, 3])
    }

    @MainActor private static func enterOnQuittingApp() async throws {
        let f = Fixture(); defer { f.store.cancel() }
        f.activator.quitSucceeds = false
        await f.openAndQuit(delay: 40_000_000)
        f.press(kVK_Return)
        try await waitUntilTrue("switch") { !f.store.isVisible }
        try expectEqual(f.activator.activatedItems.map(\.id), [2], "Enter is an explicit choice")
    }

    @MainActor private static func failedQuitWhileHeld() async throws {
        let f = Fixture(); defer { f.store.cancel() }
        f.flags = SwitchBladeSettings.shared.modifier.cgFlag
        f.activator.quitSucceeds = false
        await f.openAndQuit(delay: 20_000_000)
        try await waitUntilTrue("quit") { f.activator.quitItems.count == 1 }
        await runPendingMainTasks()
        try expect(f.store.isVisible)
        try expectEqual(f.store.items.map(\.id), [1, 2, 3])
        f.store.handleModifierRelease()
        try await waitUntilTrue("switch") { !f.store.isVisible }
        try expectEqual(f.activator.activatedItems.map(\.id), [2], "after the quit gave up, release switches normally")
    }

    @MainActor private static func releaseDuringClose() async throws {
        for (succeeds, expected) in [(true, 3), (false, 2)] as [(Bool, UInt32)] {
            let f = Fixture(); defer { f.store.cancel() }
            await openSwitcher(f.store)
            f.activator.closeSucceeds = succeeds
            f.activator.actionDelayNanoseconds = 60_000_000
            f.store.close(try requireItem(2, in: f.store))
            f.store.handleModifierRelease()
            try await waitUntilTrue("switch") { !f.store.isVisible }
            try expectEqual(f.activator.closedItems.map(\.id), [2])
            try expectEqual(f.activator.activatedItems.map(\.id), [expected])
        }
        // Pressed again before the close finished: nothing is committed.
        let f = Fixture(); defer { f.store.cancel() }
        await openSwitcher(f.store)
        f.activator.actionDelayNanoseconds = 40_000_000
        f.store.close(try requireItem(3, in: f.store))
        f.store.handleModifierRelease()
        f.flags = SwitchBladeSettings.shared.modifier.cgFlag
        try await waitUntilTrue("close") { f.store.items.count == 2 }
        await runPendingMainTasks()
        try expect(f.store.isVisible && f.activator.activatedItems.isEmpty)
    }

    @MainActor private static func tabDuringClose() async throws {
        let f = Fixture(); defer { f.store.cancel() }
        await openSwitcher(f.store)
        f.activator.actionDelayNanoseconds = 40_000_000
        f.store.close(try requireItem(2, in: f.store))
        f.store.requestCycle(forward: true)
        try expectEqual(f.store.selectedID, 3)
        f.store.handleModifierRelease()
        try await waitUntilTrue("switch") { !f.store.isVisible }
        try expectEqual(f.activator.activatedItems.map(\.id), [3])
    }

    @MainActor private static func requireItem(_ id: CGWindowID, in store: SwitcherStore) throws -> WindowItem {
        guard let item = store.items.first(where: { $0.id == id }) else {
            throw TestFailure(message: "row \(id) is not listed", file: #file, line: #line)
        }
        return item
    }
}
