import AppKit
@testable import SwitchBladeCore

/// Which row the first Cmd+Tab lands on when row 0 is not the source window.
enum OpeningSelectionTests {
    static let all: [(String, @MainActor () async throws -> Void)] = [
        ("OpeningSelection/windowlessFrontAppStepsToMostRecent", windowlessFrontApp),
        ("OpeningSelection/windowlessFrontAppQuickRelease", windowlessQuickRelease),
        ("OpeningSelection/windowlessFrontAppIgnoresAlwaysOnTopWindow", windowlessWithFloating),
        ("OpeningSelection/closedSourceWindowKeepsPreviousSelected", closedSourceDuringOpen),
        ("OpeningSelection/minimizedSourceWindowKeepsPreviousSelected", minimizedSource),
        ("OpeningSelection/oldMinimizedSiblingIsNotTheSourceWindow", oldMinimizedSibling),
        ("OpeningSelection/alwaysOnTopWindowDoesNotMoveSelection", floatingDuringHeal),
        ("OpeningSelection/leadingRowFollowsUsageHistory", leadingRow),
        ("OpeningSelection/longDeferredStepWrapsOnShortList", longStepWraps)
    ]

    /// Above the macOS PID range: history lookups must not meet a real process.
    private static let base: pid_t = 1_000_000
    private static let windowlessPID: pid_t = base + 9_000

    /// 14 rows, used in ascending ID order: window 1 is the most recent one.
    @MainActor private static func rows(front: pid_t? = nil) -> [WindowItem] {
        (1...14).map { makeItem(id: UInt32($0), pid: base + pid_t($0), appName: "App \($0)",
                                isFrontmostApp: base + pid_t($0) == front) }
    }

    @MainActor private static func makeUsedStore(front: pid_t) async -> (SwitcherStore, MockWindowCatalog, MockWindowActivator) {
        let (store, catalog, activator, _) = makeStore(activationWarmupWindow: -1, initialFrontmostAppPID: 1)
        store.deferredModifierFlags = { [] }
        catalog.visibleItems = rows()
        await store.warmPreviewCache(context: "usage")
        for item in rows().reversed() { store.handleAppActivation(pid: item.pid) }
        if front != base + 1 { store.handleAppActivation(pid: front) }
        await runPendingMainTasks()
        return (store, catalog, activator)
    }

    @MainActor private static func windowlessFrontApp() async throws {
        for (presses, forward, expected) in [(1, true, 1), (2, true, 2), (1, false, 14)] as [(Int, Bool, UInt32)] {
            let (store, catalog, _) = await makeUsedStore(front: windowlessPID)
            defer { store.cancel() }
            catalog.visibleItems = rows()
            for _ in 0..<presses { store.requestCycle(forward: forward) }
            try await waitUntilTrue("open") { store.isVisible }
            try expectEqual(store.selectedID, expected, "\(presses) presses, forward=\(forward)")
        }
    }

    @MainActor private static func windowlessQuickRelease() async throws {
        let (store, catalog, activator) = await makeUsedStore(front: windowlessPID)
        defer { store.cancel() }
        catalog.visibleItems = rows()
        store.requestCycle(forward: true)
        store.handleModifierRelease()
        try await waitUntilTrue("switch") { !activator.activatedItems.isEmpty }
        try expectEqual(activator.activatedItems.map(\.id), [1])
    }

    @MainActor private static func windowlessWithFloating() async throws {
        let (store, catalog, _) = await makeUsedStore(front: windowlessPID)
        defer { store.cancel() }
        // Window 9 stays above the others although it was used long ago.
        catalog.visibleItems = [rows()[8]] + rows().filter { $0.id != 9 }
        await openSwitcher(store)
        try expectEqual(store.selectedID, 1)
    }

    /// Live 2026-12-22 20:37:13 UTC: the cached first paint still had the
    /// source window, the scan behind it no longer did, and an old window was
    /// topmost. The second row stayed selected only because of its position.
    @MainActor private static func closedSourceDuringOpen() async throws {
        for floating in [false, true] {
            let (store, catalog, _) = await makeUsedStore(front: base + 1)
            defer { store.cancel() }
            catalog.visibleItems = rows(front: base + 1)
            await store.warmPreviewCache(context: "seed")
            let remaining = rows().filter { $0.id != 1 }
            catalog.visibleItems = floating ? [remaining[7]] + remaining.filter { $0.id != remaining[7].id } : remaining
            catalog.visibleSnapshotDelayNanoseconds = 20_000_000
            store.requestCycle(forward: true)
            try expectEqual(store.selectedID, 2, "first paint")
            try await waitUntilTrue("reconciliation") { !store.items.contains { $0.id == 1 } }
            try expectEqual(store.selectedID, 2, "floating=\(floating) order=\(store.items.prefix(3).map(\.id))")
        }
    }

    @MainActor private static func minimizedSource() async throws {
        let (store, catalog, _) = await makeUsedStore(front: base + 1)
        defer { store.cancel() }
        catalog.visibleItems = rows().filter { $0.id != 1 }
        catalog.minimizedItems = [makeItem(id: 1, pid: base + 1, appName: "App 1", isMinimized: true)]
        catalog.minimizedSnapshotDelayNanoseconds = 20_000_000
        store.handleAppActivation(pid: base + 1)
        await openSwitcher(store)
        try await waitUntilTrue("minimized merge") { store.items.contains { $0.id == 1 } }
        try expectEqual(store.selectedID, 2, "the minimized source window arriving late must not take the selection")
    }

    /// The front app's last visible window closed; its only other window was
    /// minimized long ago and sits at the end of the list.
    @MainActor private static func oldMinimizedSibling() async throws {
        let (store, catalog, _, _) = makeStore(activationWarmupWindow: -1, initialFrontmostAppPID: 1)
        defer { store.cancel() }
        store.deferredModifierFlags = { [] }
        let a = makeItem(id: 1, pid: base + 1, appName: "A", isFrontmostApp: true)
        let b = makeItem(id: 2, pid: base + 2, appName: "B"), c = makeItem(id: 3, pid: base + 3, appName: "C")
        catalog.visibleItems = [a, b, c]
        catalog.minimizedItems = [makeItem(id: 4, pid: base + 1, appName: "A", title: "Old", isMinimized: true)]
        for id in [4, 3, 2, 1] as [CGWindowID] {
            await openSwitcher(store)
            try await waitUntilTrue("minimized row") { store.items.contains { $0.id == 4 } }
            guard let item = store.items.first(where: { $0.id == id }) else { continue }
            store.choose(item)
            try await waitUntilTrue("switch") { !store.isVisible }
            store.handleAppActivation(pid: item.pid)
        }
        catalog.visibleItems = [b, c]
        await store.warmPreviewCache(context: "closed")
        await openSwitcher(store)
        try await waitUntilTrue("minimized row") { store.items.contains { $0.id == 4 } }
        try expectEqual(store.items.map(\.id), [2, 3, 4])
        try expectEqual(store.selectedID, 2)
    }

    /// Production scans behind a cached open run while SwitchBlade is active,
    /// so no row carries the frontmost flag (38 of 38 in the live log).
    @MainActor private static func floatingDuringHeal() async throws {
        let (store, catalog, _) = await makeUsedStore(front: base + 1)
        defer { store.cancel() }
        catalog.visibleItems = rows(front: base + 1)
        await store.warmPreviewCache(context: "seed")
        catalog.visibleItems = [rows()[8]] + rows().filter { $0.id != 9 }
        catalog.visibleSnapshotDelayNanoseconds = 20_000_000
        let healed = LockedValue(false)
        let previousObserver = PerformanceDiagnostics.testObserver.value
        PerformanceDiagnostics.testObserver.value = staleRefreshObserver(healed, previousObserver)
        defer { PerformanceDiagnostics.testObserver.value = previousObserver }
        store.requestCycle(forward: true)
        try expectEqual(store.selectedID, 2, "first paint")
        try await waitUntilTrue("reconciliation") { healed.value }
        try expectEqual(store.items.first?.id, 1)
        try expectEqual(store.selectedID, 2)
    }

    @MainActor private static func leadingRow() async throws {
        func tracker() -> MRUTracker { MRUTracker(userDefaults: makeIsolatedUserDefaults()) }
        let a = makeItem(id: 1, pid: 100, appName: "A"), b = makeItem(id: 2, pid: 200, appName: "B")
        let b2 = makeItem(id: 3, pid: 200, appName: "B", title: "Second"), top = makeItem(id: 9, pid: 900, appName: "Top")
        try expectEqual(tracker().orderedForDisplay(from: [top, a]).first?.id, 9, "no history: z-order")
        let concrete = tracker()
        for item in [top, b, a] { concrete.rememberSelection(item.id, in: [top, a, b]) }
        try expectEqual(concrete.orderedForDisplay(from: [top, b, a]).map(\.id), [1, 2, 9])
        let flagged = top.withFrontmostState(true)
        try expectEqual(concrete.orderedForDisplay(from: [b, flagged, a]).first?.id, 9, "a real frontmost row still leads")
        let coarse = tracker()
        coarse.rememberSelection(a.id, in: [a])
        coarse.trackSystemActivation(200, in: [b, b2])
        try expectEqual(coarse.orderedForDisplay(from: [top, b2, b, a]).first?.id, 3,
                        "an app-level rank picks that app's topmost window")
        let recreated = makeItem(id: 77, pid: 100, appName: "A", title: "New title")
        try expectEqual(concrete.orderedForDisplay(from: [top, b, recreated]).first?.id, 77)
    }

    /// Crashed with "Index out of range": four Shift+Tab presses queued behind
    /// a failing switch arrived as one step of -4 on a two-row list.
    @MainActor private static func longStepWraps() async throws {
        for presses in 1...7 {
            let (store, catalog, activator, _) = makeStore(activationWarmupWindow: -1, initialFrontmostAppPID: 100)
            defer { store.cancel() }
            store.deferredModifierFlags = { SwitchBladeSettings.shared.modifier.cgFlag }
            catalog.visibleItems = [makeItem(id: 1, pid: 100, isFrontmostApp: true), makeItem(id: 2, pid: 200)]
            await openSwitcher(store)
            activator.activationSucceeds = false
            activator.actionDelayNanoseconds = 30_000_000
            store.commitSelection()
            for _ in 0..<presses { store.requestCycle(forward: false) }
            try await waitUntilTrue("failure") { store.selectedWindowActivationFailed || store.selectedID == 1 }
            await runPendingMainTasks()
            try expectEqual(store.selectedID, presses.isMultiple(of: 2) ? 2 : 1, "\(presses) presses from row 2")
        }
    }
}
