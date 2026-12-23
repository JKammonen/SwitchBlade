import AppKit
import Carbon.HIToolbox
@testable import SwitchBladeCore

@MainActor
func waitUntilTrue(_ what: String, _ predicate: () -> Bool) async throws {
    for _ in 0..<400 {
        if predicate() { return }
        try await Task.sleep(nanoseconds: 2_500_000)
    }
    try expect(false, "timed out waiting: \(what)")
}

/// Flags the moment a background scan has been applied to the open panel.
func staleRefreshObserver(
    _ done: LockedValue<Bool>, _ next: (@Sendable (String, [String: PerformanceMetricValue]) -> Void)?
) -> @Sendable (String, [String: PerformanceMetricValue]) -> Void {
    { event, fields in
        next?(event, fields)
        if event == "display_order", case .string(let context)? = fields["context"],
           context.hasPrefix("stale-cache-refresh") { done.value = true }
    }
}

/// Who owns the keyboard while the panel is up and after it goes away.
/// Live 2026-12-22: 3 of 48 switches ended with SwitchBlade active and
/// windowless for 1.2-2.8 s, because the 150 ms key-window retry fired after
/// the switch had already activated its target.
enum DismissalFocusTests {
    static let all: [(String, @MainActor () async throws -> Void)] = [
        ("DismissalFocus/keyRetryNeverRunsDuringAnAction", retrySkipsAction),
        ("DismissalFocus/keyRetryStillRecoversAStalledPanel", retryRecoversStall),
        ("DismissalFocus/keyRetryStopsWithThePanel", retryCancelled),
        ("DismissalFocus/panelMayNotTakeFocusDuringASwitch", panelYieldsDuringSwitch),
        ("DismissalFocus/failedSwitchTakesFocusBack", failedSwitchTakesFocusBack),
        ("DismissalFocus/escapeReturnsFocusToTheSourceApp", escapeReturnsFocus),
        ("DismissalFocus/onlyDismissalsReturnFocus", onlyDismissalsReturnFocus),
        ("DismissalFocus/quitOrHiddenAppIsNeverReactivated", goneAppIsSkipped),
        ("DismissalFocus/escapeAfterSourceAppLeftSkipsIt", escapeAfterSourceLeft),
        ("DismissalFocus/fallbackNeverPicksAnotherDesktop", fallbackStaysOnDesktop),
        ("DismissalFocus/supersededCloseReturnsFocus", supersededClose),
        ("DismissalFocus/ownFocusReturnDoesNotRevokeANewerSwitch", focusReturnKeepsNewerSwitch)
    ]

    @MainActor private final class Probe {
        var makeKeyCount = 0
        var needsKey = true
        var mayTakeFocus = true
        lazy var verifier = KeyWindowVerifier(
            delayNanoseconds: 10_000_000, needsKey: { self.needsKey },
            mayTakeFocus: { self.mayTakeFocus }, makeKey: { self.makeKeyCount += 1 }
        )
    }

    @MainActor private static func retrySkipsAction() async throws {
        let probe = Probe()
        probe.mayTakeFocus = false
        probe.verifier.schedule()
        try await Task.sleep(nanoseconds: 60_000_000)
        try expectEqual(probe.makeKeyCount, 0, "a switch in flight already gave the keyboard to its target")
    }

    @MainActor private static func retryRecoversStall() async throws {
        let probe = Probe()
        probe.verifier.schedule()
        try await waitUntilTrue("retry") { probe.makeKeyCount == 1 }
        try await Task.sleep(nanoseconds: 40_000_000)
        try expectEqual(probe.makeKeyCount, 1, "one retry only")
    }

    @MainActor private static func retryCancelled() async throws {
        let probe = Probe()
        probe.verifier.schedule()
        probe.verifier.cancel()
        try await Task.sleep(nanoseconds: 40_000_000)
        try expectEqual(probe.makeKeyCount, 0)
    }

    @MainActor private final class Fixture {
        let store: SwitcherStore
        let catalog: MockWindowCatalog
        let activator: MockWindowActivator
        var returned: [pid_t] = []
        var focusRequests = 0
        init() {
            (store, catalog, activator, _) = makeStore(activationWarmupWindow: -1, initialFrontmostAppPID: 100)
            store.deferredModifierFlags = { [] }
            catalog.visibleItems = [makeItem(id: 1, pid: 100, appName: "A", isFrontmostApp: true),
                                    makeItem(id: 2, pid: 200, appName: "B"), makeItem(id: 3, pid: 300, appName: "C")]
            store.onReturnFocus = { [unowned self] pid in returned.append(pid); return true }
            store.onPanelNeedsFocus = { [unowned self] in focusRequests += 1 }
        }
        func press(_ key: Int, _ modifiers: NSEvent.ModifierFlags = .command) {
            _ = store.handleKeyDown(makeKeyDownEvent(keyCode: key, modifiers: modifiers))
        }
    }

    @MainActor private static func panelYieldsDuringSwitch() async throws {
        let f = Fixture(); defer { f.store.cancel() }
        await openSwitcher(f.store)
        try expect(f.store.panelMayTakeFocus)
        f.activator.actionDelayNanoseconds = 60_000_000
        f.store.handleModifierRelease()
        try expect(f.store.isVisible, "the panel stays up while the switch runs")
        try expect(!f.store.panelMayTakeFocus)
        try await waitUntilTrue("switch") { !f.store.isVisible }
        try expectEqual(f.focusRequests, 0)
        try expectEqual(f.returned, [], "a completed switch must not reactivate the source")
    }

    @MainActor private static func failedSwitchTakesFocusBack() async throws {
        let f = Fixture(); defer { f.store.cancel() }
        await openSwitcher(f.store)
        f.activator.activationSucceeds = false
        f.store.handleModifierRelease()
        try await waitUntilTrue("failure") { f.store.selectedWindowActivationFailed }
        try await waitUntilTrue("focus request") { f.focusRequests == 1 }
        try expect(f.store.isVisible && f.store.panelMayTakeFocus, "Enter and Esc must reach the recovery panel")
    }

    @MainActor private static func escapeReturnsFocus() async throws {
        let f = Fixture(); defer { f.store.cancel() }
        await openSwitcher(f.store)
        f.press(kVK_Escape)
        try expect(!f.store.isVisible)
        try expectEqual(f.returned, [100])
    }

    @MainActor private static func onlyDismissalsReturnFocus() async throws {
        let f = Fixture(); defer { f.store.cancel() }
        f.store.cancel()
        try expectEqual(f.returned, [], "no panel, nothing to give back")
        await openSwitcher(f.store)
        f.store.cancel(returningFocus: false)
        try expectEqual(f.returned, [], "a click elsewhere picks the next app itself")
        await openSwitcher(f.store)
        f.store.openSettings()
        try expectEqual(f.returned, [], "the settings window takes the keyboard")
    }

    @MainActor private static func goneAppIsSkipped() async throws {
        for key in [kVK_ANSI_Q, kVK_ANSI_H] {
            let f = Fixture(); defer { f.store.cancel() }
            await openSwitcher(f.store)
            f.store.selectedID = 1
            f.press(key)
            try await waitUntilTrue("request") { !f.store.isVisible }
            try expectEqual(f.returned, [200], "the source app is gone; the next listed app gets the keyboard")
        }
        let f = Fixture(); defer { f.store.cancel() }
        await openSwitcher(f.store)
        f.press(kVK_ANSI_Q)
        try await waitUntilTrue("quit") { !f.store.isVisible }
        try expectEqual(f.returned, [100])
    }

    @MainActor private static func escapeAfterSourceLeft() async throws {
        for key in [kVK_ANSI_Q, kVK_ANSI_H] {
            let f = Fixture(); defer { f.store.cancel() }
            await openSwitcher(f.store)
            f.store.selectedID = 1
            f.activator.actionDelayNanoseconds = 30_000_000
            f.press(key)
            f.store.requestCycle(forward: true)
            try await waitUntilTrue("request") { f.activator.quitItems.count + f.activator.hiddenItems.count == 1 }
            await runPendingMainTasks()
            try expect(f.store.isVisible)
            f.press(kVK_Escape)
            try expectEqual(f.returned, [200])
        }
    }

    @MainActor private static func fallbackStaysOnDesktop() async throws {
        let f = Fixture(); defer { f.store.cancel() }
        let fallback = makeItem(id: SyntheticApplicationID.make(pid: 200, bundleIdentifier: nil, appName: "B"), pid: 200, appName: "B")
        try expect(fallback.isApplicationFallback)
        f.catalog.visibleItems = [f.catalog.visibleItems[0], fallback, f.catalog.visibleItems[2]]
        await openSwitcher(f.store)
        f.store.selectedID = 1
        f.press(kVK_ANSI_Q)
        try await waitUntilTrue("quit") { !f.store.isVisible }
        try expectEqual(f.returned, [300], "an app without a window here could switch desktops")
    }

    /// A second click while the first close is still running revokes it.
    @MainActor private static func supersededClose() async throws {
        let f = Fixture(); defer { f.store.cancel() }
        await openSwitcher(f.store)
        f.activator.actionDelayNanoseconds = 40_000_000
        f.store.close(f.store.items[2])
        f.store.handleUserInteraction()
        try await waitUntilTrue("hidden") { !f.store.isVisible }
        try expectEqual(f.returned, [100])
    }

    @MainActor private static func focusReturnKeepsNewerSwitch() async throws {
        let f = Fixture(); defer { f.store.cancel() }
        await openSwitcher(f.store)
        f.press(kVK_Escape)
        await openSwitcher(f.store)
        let outcomes = LockedValue<[String]>([])
        let owned = LockedValue<Bool?>(nil)
        let previousObserver = PerformanceDiagnostics.testObserver.value
        PerformanceDiagnostics.testObserver.value = { event, fields in
            previousObserver?(event, fields)
            if event == "selection_action_dispatch" || event == "window_action_superseded" {
                outcomes.withValue { $0.append(event) }
            } else if event == "selection_focus_ownership", case .bool(let owns)? = fields["selection_owns_focus"] {
                owned.value = owns
            }
        }
        defer { PerformanceDiagnostics.testObserver.value = previousObserver }
        f.activator.actionDelayNanoseconds = 60_000_000
        f.store.handleModifierRelease()
        f.store.handleAppActivation(pid: 100) // late notification of our own focus return
        try await waitUntilTrue("switch") { !outcomes.value.isEmpty }
        try expectEqual(f.activator.activatedItems.map(\.id), [2])
        try expectEqual(outcomes.value, ["selection_action_dispatch"])
        try expectEqual(owned.value, true, "the switch must also reach the usage history")
    }
}
