import AppKit
import Darwin
import Foundation
@testable import SwitchBladeCore

enum CaptureTimeoutTests {

    static let all: [(String, @MainActor () async throws -> Void)] = [
        ("CaptureRecovery/timedOutPrimaryUsesFallback", timedOutPrimaryUsesFallback),
        ("CaptureRecovery/exhaustedPrimaryUsesFallback", exhaustedPrimaryUsesFallback),
        ("CaptureRecovery/cancelledPrimarySkipsFallback", cancelledPrimarySkipsFallback),
        ("CaptureRecovery/retryTimeoutUsesFallback", retryTimeoutUsesFallback),
        ("CaptureRecovery/successSkipsFallback", successSkipsFallback),
        ("CaptureRecovery/blackFrameUsesFallbackButTransparentFrameDoesNot", blackFrameUsesFallbackButTransparentFrameDoesNot),
        ("CaptureRecovery/missingContentUsesFallback", missingContentUsesFallback),
        ("CaptureRecovery/missingContentRejectsPrivateFrame", missingContentRejectsPrivateFrame),
        ("CaptureRecovery/missingContentRequiresPermission", missingContentRequiresPermission),
        ("CaptureTimeout/sleepRaceFires_inBoundedTime", timeoutBounded),
        ("CaptureTimeout/softTimeoutHelper_timesOutWithoutWaitingForBlockedTask", softTimeoutHelper_timesOutWithoutWaitingForBlockedTask),
        ("CaptureTimeout/softTimeoutHelper_returnsCompletedValueForFastTask", softTimeoutHelper_returnsCompletedValueForFastTask),
        ("CaptureTimeout/softTimeoutHelper_stillTimesOutAfterParentCancellation", softTimeoutHelper_stillTimesOutAfterParentCancellation),
        ("ActivationRefresh/handleAppActivation_triggersCatalogRefresh", activationTriggersRefresh),
        ("ActivationRefresh/handleAppActivation_rewarmsPreviewCacheAfterInvalidation", activationRewarmsPreviewCacheAfterInvalidation),
        ("ActivationRefresh/doesNotUpdateMRUFromSystemActivation", activation_doesNotUpdateMRUFromSystemActivation),
        ("ActivationRefresh/selfInitiatedWindowSwitch_doesNotReorderBackgroundedSiblings", activation_selfInitiatedWindowSwitchDoesNotReorderBackgroundedSiblings),
        ("ActivationRefresh/externalActivation_upgradesToFocusedWindowRank", activation_externalActivationUpgradesToFocusedWindowRank),
        ("ActivationRefresh/backgroundedNewSibling_getsConcreteRank", activation_backgroundedNewSiblingGetsConcreteRank),
        ("ActivationRefresh/backgroundedFocus_isDiscardedAfterSuccessorChanges", activation_backgroundedFocusDiscardedAfterSuccessorChanges),
        ("ActivationRefresh/warmupDoesNotPushSameAppSiblingToTail", activation_warmupDoesNotPushSameAppSiblingToTail),
        ("ActivationRefresh/skipsRefresh_whenSwitcherIdle", activation_skipsRefreshWhenIdle),
        ("CaptureInvalidation/storeForwardsLifecycleInvalidation", storeForwardsLifecycleInvalidation),
        ("SpaceChange/retains14VerifiedPreviewsAndRespectsProtection", retains14VerifiedPreviewsAndRespectsProtection),
        ("SpaceChange/fullscreenRoundTripWithWarmupKeepsPreviews", fullscreenRoundTripWithWarmupKeepsPreviews),
        ("SpaceChange/verifiedFallbackDisplaysPreviousSpaceImage", verifiedFallbackDisplaysPreviousSpaceImage),
        ("SpaceChange/nextOpenDropsPreviousSpace", spaceChangeNextOpenDropsPreviousSpace),
        ("SpaceChange/visiblePanelReplacesPreviousSpace", spaceChangeVisiblePanelReplacesPreviousSpace),
        ("SpaceChange/releaseDuringTransitionUsesFreshTarget", spaceChangeReleaseUsesFreshTarget),
        ("SpaceChange/cancelDuringTransitionStaysCancelled", spaceChangeCancelStaysCancelled),
        ("CaptureStability/stableVisibleWindowIsAccepted", captureStability_stableVisibleWindowIsAccepted),
        ("CaptureStability/visibilityTransitionIsRejected", captureStability_visibilityTransitionIsRejected),
        ("CaptureStability/boundsTransitionIsRejected", captureStability_boundsTransitionIsRejected),
        ("CaptureStability/privacyOrIdentityTransitionIsRejected", captureStability_privacyOrIdentityTransitionIsRejected),
        ("CaptureStability/currentSpaceRejectsStableOffscreenWindow", captureStability_currentSpaceRejectsStableOffscreenWindow),
        ("CaptureStability/explicitOffscreenAllowanceIsExact", captureStability_explicitOffscreenAllowanceIsExact),
        ("CaptureStability/missingOnScreenStateRequiresExplicitAllowance", captureStability_missingOnScreenStateRequiresExplicitAllowance)
    ]

    static func timedOutPrimaryUsesFallback() async throws {
        let calls = LockedValue(0)
        let outcome = await WindowCatalog.captureWithRecovery(windowID: 1, primary: {
            calls.withValue { $0 += 1 }
            return .timedOut
        }, fallback: { .success(NSImage(size: NSSize(width: 10, height: 10))) })
        try expect(outcome.image != nil, "A timed-out SCKit operation must leave CG recovery reachable")
        try expectEqual(calls.value, 1, "Do not retry the blocked SCKit operation")
    }

    static func exhaustedPrimaryUsesFallback() async throws {
        let outcome = await WindowCatalog.captureWithRecovery(windowID: 1,
            primary: { .resourceLimited },
            fallback: { .success(NSImage(size: NSSize(width: 10, height: 10))) })
        try expect(outcome.image != nil, "Exhausted SCKit slots must not suppress reserved CG recovery")
    }

    static func cancelledPrimarySkipsFallback() async throws {
        let called = LockedValue(false)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await WindowCatalog.captureWithRecovery(windowID: 1,
                primary: { .timedOut }, fallback: {
                    called.withValue { $0 = true }
                    return .success(NSImage(size: NSSize(width: 10, height: 10)))
                })
        }
        let outcome = await task.value
        try expect(outcome.image == nil, "Cancelled batch must not recover a stale preview")
        try expect(!called.value, "Cancellation must skip fallback work")
    }

    static func retryTimeoutUsesFallback() async throws {
        let calls = LockedValue(0)
        let outcome = await WindowCatalog.captureWithRecovery(windowID: 1, primary: {
            calls.withValue { $0 += 1; return $0 == 1 ? .failed : .timedOut }
        }, fallback: { .success(NSImage(size: NSSize(width: 10, height: 10))) })
        try expect(outcome.image != nil, "Retry timeout must still allow CG recovery")
        try expectEqual(calls.value, 2)
    }

    static func successSkipsFallback() async throws {
        let called = LockedValue(false)
        let outcome = await WindowCatalog.captureWithRecovery(windowID: 1,
            primary: { .success(NSImage(size: NSSize(width: 10, height: 10))) },
            fallback: { called.value = true; return .failed })
        try expect(outcome.image != nil)
        try expect(!called.value, "A successful primary must not add fallback work")
    }

    static func blackFrameUsesFallbackButTransparentFrameDoesNot() async throws {
        let fallbackCalls = LockedValue(0)
        let fallback: @Sendable () async -> WindowCatalog.FallbackAttemptResult = {
            fallbackCalls.withValue { $0 += 1 }
            return .success(makeRasterPreview())
        }
        let black = await WindowCatalog.captureWithRecovery(windowID: 1,
            primary: { .success(makeRasterPreview(black: true)) }, fallback: fallback)
        try expectEqual(fallbackCalls.value, 1)
        try expect(black.image.map { !PreviewCacheStore.isUniformlyBlack($0) } ?? false)
        let transparent = await WindowCatalog.captureWithRecovery(windowID: 2,
            primary: { .success(makeRasterPreview(alpha: 0)) }, fallback: fallback)
        try expectEqual(fallbackCalls.value, 1, "protected-content signal must not trigger fallback")
        try expectEqual(transparent.image.map { PreviewCacheStore.frameQuality($0) }, .fullyTransparent)
    }

    static func missingContentCapture(sharingState: Int, permission: Bool = true) async -> [CGWindowID: NSImage] {
        let catalog = WindowCatalog(captureTestHooks: .init(
            permission: { permission },
            windows: { nil },
            states: { ids in Dictionary(uniqueKeysWithValues: ids.map { id in
                (id, PreviewCaptureWindowState(ownerPID: 123,
                    bounds: CGRect(x: 0, y: 0, width: 800, height: 600),
                    isOnScreen: true, sharingState: sharingState, alpha: 1))
            }) },
            fallback: { _ in .success(NSImage(size: NSSize(width: 10, height: 10))) }
        ))
        return await catalog.capturePreviews(for: Array(1...9), maxCount: nil,
            maxConcurrentCaptures: 4, allowedOffscreenWindowIDs: [])
    }

    static func missingContentUsesFallback() async throws {
        let images = await missingContentCapture(sharingState: 1)
        try expectEqual(images.count, 9, "Missing SC content must not suppress available fallback previews")
    }

    static func missingContentRejectsPrivateFrame() async throws {
        let images = await missingContentCapture(sharingState: 0)
        try expectEqual(images.count, 0, "Fallback must preserve the privacy acceptance gate")
    }

    static func missingContentRequiresPermission() async throws {
        let images = await missingContentCapture(sharingState: 1, permission: false)
        try expectEqual(images.count, 0, "Missing content must not bypass Screen Recording permission")
    }

    /// We can't invoke captureWithSoftTimeout against a real SCWindow from
    /// tests, but we can verify the Task.sleep timing primitive it uses for
    /// its UX bound.
    static func timeoutBounded() async throws {
        let start = Date()
        try? await Task.sleep(nanoseconds: 50_000_000)
        let elapsedMs = Date().timeIntervalSince(start) * 1000
        try expectGreaterThanOrEqual(elapsedMs, 45)
        try expectLessThan(elapsedMs, 250)
    }

    /// A blocked detached task must not hold the caller hostage past the UX
    /// timeout. This is the guard that keeps stuck SCKit / CGWindowList work
    /// from stretching a canceled preview batch into a 30 s hang.
    static func softTimeoutHelper_timesOutWithoutWaitingForBlockedTask() async throws {
        let start = Date()
        let result = await SCContentCache.awaitTaskWithSoftTimeout(
            Task.detached(priority: .userInitiated) {
                usleep(200_000)
                return 7
            },
            timeoutMs: 50
        )
        let elapsedMs = Date().timeIntervalSince(start) * 1000

        switch result {
        case .timedOut:
            break
        case .completed:
            try expect(false, "blocked task should have timed out")
        }

        try expectGreaterThanOrEqual(elapsedMs, 45)
        try expectLessThan(elapsedMs, 160)
    }

    static func softTimeoutHelper_returnsCompletedValueForFastTask() async throws {
        let start = Date()
        let result = await SCContentCache.awaitTaskWithSoftTimeout(
            Task.detached(priority: .userInitiated) {
                42
            },
            timeoutMs: 100
        )
        let elapsedMs = Date().timeIntervalSince(start) * 1000

        switch result {
        case .completed(let value):
            try expectEqual(value, 42)
        case .timedOut:
            try expect(false, "fast task should have completed")
        }

        try expectLessThan(elapsedMs, 100)
    }

    static func softTimeoutHelper_stillTimesOutAfterParentCancellation() async throws {
        let start = Date()
        let parentTask = Task {
            await SCContentCache.awaitTaskWithSoftTimeout(
                Task.detached(priority: .userInitiated) {
                    usleep(200_000)
                    return 9
                },
                timeoutMs: 50
            )
        }

        try? await Task.sleep(nanoseconds: 10_000_000)
        parentTask.cancel()
        let result = await parentTask.value
        let elapsedMs = Date().timeIntervalSince(start) * 1000

        switch result {
        case .timedOut:
            break
        case .completed:
            try expect(false, "timeout watcher should outlive parent cancellation")
        }

        try expectGreaterThanOrEqual(elapsedMs, 45)
        try expectLessThan(elapsedMs, 160)
    }

    /// Calls SwitcherStore.handleAppActivation directly (same entry point the
    /// NSWorkspace observer uses) and verifies the catalog gets an opportunistic
    /// `refreshContentCacheIfStale` kick. This is the path that keeps the SCKit
    /// cache warm whenever the user is switching between apps. The refresh is
    /// delayed briefly so the newly-active app has finished settling.
    @MainActor static func activationTriggersRefresh() async throws {
        let (store, catalog, _, _) = makeStore()
        let baseline = catalog.refreshIfStaleCallCount

        store.handleAppActivation(pid: 1234)

        // The warmup is deliberately debounced by 250 ms.
        for _ in 0 ..< 80 {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 5_000_000)
            if catalog.refreshIfStaleCallCount > baseline { break }
        }

        try expectGreaterThan(catalog.refreshIfStaleCallCount, baseline)
    }

    /// The background-preview invalidation must not strand the next switcher
    /// open in icon-only state for that app. App activation should trigger a
    /// preview warmup soon after the invalidation so the next cached open can
    /// already hydrate a real preview again.
    @MainActor static func activationRewarmsPreviewCacheAfterInvalidation() async throws {
        let settings = SwitchBladeSettings.shared
        let oldPreviewMode = settings.previewMode
        settings.previewMode = .livePreviews
        defer { settings.previewMode = oldPreviewMode }

        let preview = NSImage(size: CGSize(width: 12, height: 12))
        let (store, catalog, _, _) = makeStore(initialFrontmostAppPID: 100)
        catalog.visibleItems = [
            makeItem(id: 1, pid: 100, appName: "App A", title: "A", isFrontmostApp: true, bundleIdentifier: "com.example.a"),
            makeItem(id: 2, pid: 200, appName: "App B", title: "B", bundleIdentifier: "com.example.b")
        ]
        catalog.previewsToReturn = [1: preview]

        await store.warmPreviewCache(context: "seed")

        catalog.visibleItems = [
            makeItem(id: 2, pid: 200, appName: "App B", title: "B", isFrontmostApp: true, bundleIdentifier: "com.example.b"),
            makeItem(id: 1, pid: 100, appName: "App A", title: "A", bundleIdentifier: "com.example.a")
        ]
        let baselineCaptureCount = catalog.captureCallCount
        store.handleAppActivation(pid: 200)

        for _ in 0 ..< 120 {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 5_000_000)
            if catalog.captureCallCount > baselineCaptureCount { break }
        }
        await runPendingMainTasks()

        store.requestCycle(forward: true)
        await runPendingMainTasks()

        try expect(store.isVisible)
        try expectEqual(store.items.map(\.id), [2, 1])
        try expect(store.items.first(where: { $0.id == 1 })?.preview === preview)
    }

    /// If the user hasn't used Cmd+Tab in `activationWarmupWindow`, app
    /// activations stop triggering the SCKit warmup. Cost is genuinely zero
    /// for idle users.
    @MainActor static func activation_skipsRefreshWhenIdle() async throws {
        // 50 ms warmup window — long enough to let the constructor-set
        // `lastSwitcherUse = Date()` count as "recent", short enough to expire
        // before the test's wait.
        let (store, catalog, _, _) = makeStore(activationWarmupWindow: 0.05)
        try? await Task.sleep(nanoseconds: 80_000_000) // 80 ms — outside the window

        let baseline = catalog.refreshIfStaleCallCount
        store.handleAppActivation(pid: 1234)

        // Drain enough time for any (unwanted) detached refresh to land.
        for _ in 0 ..< 20 {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 5_000_000)
        }

        try expectEqual(catalog.refreshIfStaleCallCount, baseline,
                        "warmup gate should have blocked the refresh")
    }

    /// System activation gives us only an app PID, not a concrete window. It
    /// must not reshuffle the per-window MRU order.
    @MainActor static func activation_doesNotUpdateMRUFromSystemActivation() async throws {
        let (store, catalog, _, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, pid: 100, isFrontmostApp: true),
            makeItem(id: 2, pid: 200),
            makeItem(id: 3, pid: 300)
        ]
        await openSwitcher(store)         // becomes visible
        store.selectedID = 2
        store.commitSelection()
        await runPendingMainTasks()       // hidden again, MRU now [2, ...]

        // App activation alone should not move pid=300 ahead of id=2. It marks
        // the cache for resnapshot, so the next open re-reads fresh.
        store.handleAppActivation(pid: 300)
        await openSwitcher(store)
        try expectEqual(store.items.map(\.id), [1, 2, 3])
    }

    /// A window-targeted SwitchBlade activation already records the user's
    /// exact choice through rememberSelection. Its later app-activation
    /// notification must not treat the backgrounded app's AX focus as a new
    /// user focus event: Outlook can report a different sibling after the
    /// programmatic transition and that late lookup would reorder the MRU.
    @MainActor static func activation_selfInitiatedWindowSwitchDoesNotReorderBackgroundedSiblings() async throws {
        let tracker = MRUTracker(userDefaults: makeIsolatedUserDefaults())
        let (store, catalog, activator, _) = makeStore(
            mruTracker: tracker,
            initialFrontmostAppPID: 100
        )
        let outlookInbox = makeItem(
            id: 1,
            pid: 100,
            appName: "Outlook",
            title: "Inbox",
            isFrontmostApp: true,
            bundleIdentifier: "com.microsoft.Outlook"
        )
        let outlookCalendar = makeItem(
            id: 4,
            pid: 100,
            appName: "Outlook",
            title: "Calendar",
            bundleIdentifier: "com.microsoft.Outlook"
        )
        catalog.visibleItems = [
            outlookInbox,
            outlookCalendar,
            makeItem(id: 2, pid: 200, appName: "Browser", bundleIdentifier: "com.example.browser")
        ]
        catalog.snapshotFocusedWindow = outlookInbox
        // The fresh scan confirms Inbox before the panel activates.
        // Before the programmatic activation, Inbox is the real user focus.
        // After activation, simulate Outlook reporting a different sibling.
        // Production code must sample before the activator runs, not after.
        catalog.focusedWindowItemOverride = { pid in
            guard pid == 100 else { return nil }
            return activator.activatedItems.isEmpty ? outlookInbox : outlookCalendar
        }
        await openSwitcher(store)
        store.selectedID = 2
        store.commitSelection()
        await runPendingMainTasks()
        try expectEqual(tracker.recentWindowIDs, [2, 1])

        store.handleAppActivation(pid: 200)
        await runPendingMainTasks()

        try expectEqual(tracker.recentWindowIDs, [2, 1])
        try expectEqual(tracker.identityOnlyRankIdentities, [])
        try expectEqual(catalog.focusedWindowItemCallCount, 0,
                        "confirmed pre-panel source must not be resampled after panel activation")
    }

    /// An external activation (click, Dock) names only the app. The store
    /// records the coarse identity rank immediately, then upgrades it to the
    /// AX-resolved focused window so multi-window apps gain per-window rank.
    @MainActor static func activation_externalActivationUpgradesToFocusedWindowRank() async throws {
        let tracker = MRUTracker(userDefaults: makeIsolatedUserDefaults())
        let (store, catalog, _, _) = makeStore(mruTracker: tracker)
        let focused = makeItem(id: 31, pid: 300, appName: "Notes", title: "Plan", bundleIdentifier: "com.example.notes")
        catalog.focusedWindowItemsByPID[300] = focused

        store.handleAppActivation(pid: 300)
        await runPendingMainTasks()

        try expectEqual(tracker.recentWindowIDs.first, 31)
        try expectEqual(tracker.identityOnlyRankIdentities, [])
        try expectEqual(tracker.recentBundleIDs.first, "com.example.notes")
    }

    /// Live Outlook regression: the cache can contain only the main Outlook
    /// window when a new calendar/meeting window is created. When Outlook is
    /// backgrounded, resolve that focused sibling and rank it immediately;
    /// otherwise the later cache warmup discovers it only as snapshot fallback
    /// and it appears in the middle or at the tail of the switcher.
    @MainActor static func activation_backgroundedNewSiblingGetsConcreteRank() async throws {
        let tracker = MRUTracker(userDefaults: makeIsolatedUserDefaults())
        let (store, catalog, _, _) = makeStore(
            mruTracker: tracker,
            initialFrontmostAppPID: 100
        )
        let outlookMain = makeItem(
            id: 10,
            pid: 100,
            appName: "Outlook",
            title: "Inbox",
            isFrontmostApp: true,
            bundleIdentifier: "com.microsoft.Outlook"
        )
        let browser = makeItem(
            id: 20,
            pid: 200,
            appName: "Browser",
            bundleIdentifier: "com.example.browser"
        )
        catalog.visibleItems = [outlookMain, browser]
        try await seedOpenItemsCache(store)

        let calendar = makeItem(
            id: 11,
            pid: 100,
            appName: "Outlook",
            title: "Calendar",
            isFrontmostApp: true,
            bundleIdentifier: "com.microsoft.Outlook"
        )
        catalog.visibleItems = [calendar, outlookMain, browser]
        catalog.focusedWindowItemsByPID[100] = calendar

        let baselineSnapshots = catalog.visibleSnapshotCount
        store.requestCycle(forward: true)
        try expect(store.isVisible)
        try expectEqual(store.items.map(\.id), [10, 20])
        try expectEqual(store.selectedID, 20)
        try expectEqual(
            catalog.visibleSnapshotCount,
            baselineSnapshots,
            "a one-window Outlook cache should reproduce the live cache gap"
        )
        store.commitSelection()
        await runPendingMainTasks()

        store.handleAppActivation(pid: 200)
        await runPendingMainTasks(20)

        let nextSnapshot = [
            makeItem(
                id: 20,
                pid: 200,
                appName: "Browser",
                isFrontmostApp: true,
                bundleIdentifier: "com.example.browser"
            ),
            makeItem(
                id: 10,
                pid: 100,
                appName: "Outlook",
                title: "Inbox",
                bundleIdentifier: "com.microsoft.Outlook"
            ),
            makeItem(
                id: 11,
                pid: 100,
                appName: "Outlook",
                title: "Calendar",
                bundleIdentifier: "com.microsoft.Outlook"
            )
        ]
        let ordered = tracker.orderedForDisplay(from: nextSnapshot)

        try expectEqual(ordered.map(\.id), [20, 11, 10])
        try expectEqual(tracker.recentWindowIDs, [20, 11])
        try expectGreaterThan(catalog.focusedWindowItemCallCount, 0)
    }

    /// A rapid second app activation invalidates the first background-focus
    /// lookup. Its detached catalog work may still finish, but it must not
    /// apply a stale rank after the successor app has already changed.
    @MainActor static func activation_backgroundedFocusDiscardedAfterSuccessorChanges() async throws {
        let tracker = MRUTracker(userDefaults: makeIsolatedUserDefaults())
        let (store, catalog, _, _) = makeStore(
            mruTracker: tracker,
            initialFrontmostAppPID: 100
        )
        let staleFocusedWindow = makeItem(
            id: 11,
            pid: 100,
            appName: "Outlook",
            title: "Calendar",
            bundleIdentifier: "com.microsoft.Outlook"
        )
        catalog.focusedWindowItemsByPID[100] = staleFocusedWindow

        store.handleAppActivation(pid: 200)
        store.handleAppActivation(pid: 300)
        await runPendingMainTasks(20)

        try expect(!tracker.recentWindowIDs.contains(11))
    }

    /// Background refresh must preserve concrete per-window MRU, irrespective
    /// of a sibling's incidental position in the WindowServer snapshot.
    @MainActor static func activation_warmupDoesNotPushSameAppSiblingToTail() async throws {
        let tracker = MRUTracker(userDefaults: makeIsolatedUserDefaults())
        let (store, catalog, _, _) = makeStore(mruTracker: tracker)
        catalog.visibleItems = [
            makeItem(id: 1, pid: 100, title: "Ghostty B", isFrontmostApp: true),
            makeItem(id: 2, pid: 100, title: "Ghostty A"),
            makeItem(id: 3, pid: 200, title: "Other App")
        ]
        tracker.trackFocusedWindowActivation(catalog.visibleItems[1])
        try await seedOpenItemsCache(store)
        let baselineConcreteMRU = tracker.recentWindowIDs

        let baselineSnapshots = catalog.visibleSnapshotCount

        // Warmup snapshot drifts the sibling behind another app even though the
        // cached order from the last real open was [1, 2, 3].
        catalog.visibleItems = [
            makeItem(id: 1, pid: 100, title: "Ghostty B", isFrontmostApp: true),
            makeItem(id: 3, pid: 200, title: "Other App"),
            makeItem(id: 2, pid: 100, title: "Ghostty A")
        ]
        store.handleAppActivation(pid: 100)

        // Wait on the open-items warmup's own snapshot — the event that actually
        // stabilizes cachedOpenItems — not the content-cache refresh, which is a
        // separate task that can finish first and leave the cache un-stabilized.
        for _ in 0 ..< 120 {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 5_000_000)
            if catalog.visibleSnapshotCount > baselineSnapshots { break }
        }
        // Let the warmup task's continuation (order + stabilize + cache update)
        // run after its snapshot returned, before the open reads the cache.
        await runPendingMainTasks()
        try expectEqual(
            tracker.recentWindowIDs,
            baselineConcreteMRU,
            "background open-items warmup must not mutate concrete window MRU"
        )

        // The requirement is that this open does not show the warm cache
        // unvalidated: it must come from a fresh scan. Counting all snapshots
        // also counted unrelated post-hide warmups and was timing dependent.
        let openSources = LockedValue<[String]>([])
        let previousObserver = PerformanceDiagnostics.testObserver.value
        PerformanceDiagnostics.testObserver.value = { event, fields in
            previousObserver?(event, fields)
            if event == "cold_open", case .string(let source)? = fields["source"] {
                openSources.withValue { $0.append(source) }
            }
        }
        defer { PerformanceDiagnostics.testObserver.value = previousObserver }
        store.requestCycle(forward: true)
        for _ in 0..<300 where !store.isVisible { try await Task.sleep(nanoseconds: 10_000_000) }
        await runPendingMainTasks()

        try expect(store.isVisible)
        try expectEqual(store.items.map(\.id), [1, 2, 3])
        try expectEqual(openSources.value, ["snapshot"],
                        "current-app multi-window open should validate the warm cache before showing it")
    }

    @MainActor static func storeForwardsLifecycleInvalidation() async throws {
        let (store, catalog, _, _) = makeStore()

        await store.invalidateCaptureCache(reason: "test display change")

        try expectEqual(catalog.invalidateContentCacheCallCount, 1)
        try expectEqual(catalog.lastInvalidationReason, "test display change")
    }

    @MainActor static func retains14VerifiedPreviewsAndRespectsProtection() async throws {
        let settings = SwitchBladeSettings.shared
        let oldMode = settings.previewMode
        settings.previewMode = .livePreviews
        defer { settings.previewMode = oldMode }
        let (store, catalog, _, _) = makeStore(activationWarmupWindow: -1)
        let good = makeRasterPreview()
        catalog.visibleItems = (1...14).map { makeItem(id: UInt32($0), pid: Int32(100 + $0)) }
        catalog.previewsToReturn = Dictionary(uniqueKeysWithValues: (1...14).map { (UInt32($0), good) })
        await openSwitcher(store)
        for _ in 0..<100 where store.items.filter({ $0.preview != nil }).count < 14 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        try expectEqual(store.items.filter { $0.preview != nil }.count, 14)
        store.cancel()
        // A fresh snapshot admits thirteen old windows; one is now protected,
        // one old row disappeared, and a genuinely new window has no old image.
        catalog.visibleItems = [makeItem(id: 1, pid: 101, canCapturePreview: false)]
            + (2...13).map { makeItem(id: UInt32($0), pid: Int32(100 + $0)) }
            + [makeItem(id: 20, pid: 114)]
        catalog.previewsToReturn = [:]
        let priorCaptureCalls = catalog.captureWindowIDCalls.count
        await store.handleActiveSpaceChange()
        await openSwitcher(store)
        try expectEqual(Set(store.items.map(\.id)), Set((1...13).map(UInt32.init) + [20]))
        try expectEqual(store.items.filter { $0.preview != nil }.count, 12,
            "Fresh membership must reuse safe previous images before any new captures")
        try expectNil(store.items.first { $0.id == 1 }?.preview)
        try expectNil(store.items.first { $0.id == 20 }?.preview)
        try expect(!catalog.captureWindowIDCalls.dropFirst(priorCaptureCalls).flatMap { $0 }.contains(1),
            "Protected window must not be recaptured")
        store.cancel()
    }

    /// Live case 2026-11-05: Space change into a fullscreen app, a hidden
    /// warmup there (one window), Space change back. The first open showed
    /// 4/17 previews. Every surviving capturable window must hydrate before
    /// any new capture; a window that turned private must not.
    @MainActor static func fullscreenRoundTripWithWarmupKeepsPreviews() async throws {
        let settings = SwitchBladeSettings.shared
        let oldMode = settings.previewMode
        settings.previewMode = .livePreviews
        defer { settings.previewMode = oldMode }
        let (store, catalog, _, _) = makeStore(activationWarmupWindow: -1)
        let desktop = (1...17).map { makeItem(id: UInt32($0), pid: Int32(100 + $0)) }
        catalog.visibleItems = desktop
        catalog.previewsToReturn = Dictionary(uniqueKeysWithValues: (1...17).map { (UInt32($0), makeRasterPreview()) })
        await openSwitcher(store)
        for _ in 0..<200 where store.items.filter({ $0.preview != nil }).count < 17 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        try expectEqual(store.items.filter { $0.preview != nil }.count, 17)
        store.cancel()

        catalog.visibleItems = [makeItem(id: 40, pid: 400)]
        catalog.previewsToReturn = [40: makeRasterPreview()]
        await store.handleActiveSpaceChange()
        await store.warmPreviewCache(context: "test-fullscreen-space")
        try expect(catalog.captureWindowIDCalls.last == [40], "the warmup must have run in the fullscreen Space")

        catalog.visibleItems = [makeItem(id: 1, pid: 101, canCapturePreview: false)] + Array(desktop.dropFirst())
        catalog.previewsToReturn = [:]
        await store.handleActiveSpaceChange()
        await openSwitcher(store)
        try expectEqual(store.items.count, 17)
        try expectEqual(store.items.filter { $0.preview != nil }.count, 16,
            "previews from before the fullscreen Space must hydrate on the first open back")
        try expectNil(store.items.first { $0.id == 1 }?.preview)
        store.cancel()
    }

    @MainActor static func verifiedFallbackDisplaysPreviousSpaceImage() async throws {
        let settings = SwitchBladeSettings.shared
        let oldMode = settings.previewMode
        settings.previewMode = .livePreviews
        defer { settings.previewMode = oldMode }
        let (store, catalog, _, _) = makeStore(activationWarmupWindow: -1)
        defer { store.cancel() }
        let image = makeRasterPreview()
        catalog.visibleItems = [makeItem(id: 1, pid: 101), makeItem(id: 2, pid: 102)]
        catalog.previewsToReturn = [1: image]
        await openSwitcher(store)
        for _ in 0..<100 where !store.items.contains(where: { $0.preview === image }) {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        try expect(store.items.contains { $0.preview === image })
        store.cancel()

        var fallback = makeItem(
            id: SyntheticApplicationID.make(pid: 101, bundleIdentifier: nil, appName: "TestApp"),
            pid: 101, title: "", canCapturePreview: false
        )
        fallback.retainedPreviewKey = .init(windowID: 1, ownerPID: 101, sourceSize: CGSize(width: 1200, height: 900))
        catalog.visibleItems = [makeItem(id: 3, pid: 103), makeItem(id: 4, pid: 104)]
        catalog.minimizedItems = [fallback]
        catalog.previewsToReturn = [:]
        await store.handleActiveSpaceChange()
        await openSwitcher(store)
        for _ in 0..<100 where !store.items.contains(where: { $0.id == fallback.id }) {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        try expect(store.items.first { $0.id == fallback.id }?.preview === image)
        try expect(!catalog.captureWindowIDCalls.contains { $0.contains(fallback.id) })
    }

    @MainActor static func spaceChangeNextOpenDropsPreviousSpace() async throws {
        let (store, catalog, _, _) = makeStore()
        catalog.visibleItems = (1...8).map { makeItem(id: UInt32($0), pid: Int32($0 + 100)) }
        await openSwitcher(store)
        try expectEqual(store.items.count, 8)
        store.cancel()
        catalog.visibleItems = [makeItem(id: 20, pid: 120)]

        await store.handleActiveSpaceChange()
        await openSwitcher(store)

        try expectEqual(store.items.map(\.id), [20], "a fresh cache from the previous Space must not be reused")
        store.cancel()
    }

    @MainActor static func spaceChangeVisiblePanelReplacesPreviousSpace() async throws {
        let (store, catalog, _, _) = makeStore()
        catalog.visibleItems = (1...8).map { makeItem(id: UInt32($0), pid: Int32($0 + 100)) }
        await openSwitcher(store)
        catalog.visibleItems = [makeItem(id: 20, pid: 120)]

        await store.handleActiveSpaceChange()

        try expect(store.isVisible)
        try expectEqual(store.items.map(\.id), [20], "an open panel must refresh without another Cmd+Tab")
        try expectEqual(store.selectedID, 20)
        store.cancel()
    }

    @MainActor static func spaceChangeReleaseUsesFreshTarget() async throws {
        let (store, catalog, activator, _) = makeStore()
        catalog.visibleItems = [makeItem(id: 1), makeItem(id: 2, pid: 200)]
        await openSwitcher(store)
        catalog.visibleItems = [makeItem(id: 20, pid: 120)]
        let transition = Task { await store.handleActiveSpaceChange() }
        try? await Task.sleep(nanoseconds: 20_000_000)
        store.commitSelection()
        await transition.value
        await runPendingMainTasks()
        for _ in 0..<40 where activator.activatedItems.isEmpty {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        try expectEqual(activator.activatedItems.map(\.id), [20])
        store.cancel()
    }

    @MainActor static func spaceChangeCancelStaysCancelled() async throws {
        let (store, catalog, activator, _) = makeStore()
        catalog.visibleItems = [makeItem(id: 1), makeItem(id: 2, pid: 200)]
        await openSwitcher(store)
        let transition = Task { await store.handleActiveSpaceChange() }
        try? await Task.sleep(nanoseconds: 20_000_000)
        store.cancel()
        await transition.value
        try expect(!store.isSwitching)
        try expect(!store.isVisible)
        try expect(activator.activatedItems.isEmpty)
    }

    static func captureStability_stableVisibleWindowIsAccepted() async throws {
        let state = captureState()
        let accepted = PreviewCaptureStabilityPolicy.acceptedWindowIDs(
            capturedWindowIDs: [1],
            before: [1: state],
            after: [1: state],
            scope: .currentSpace
        )

        try expectEqual(accepted, Set([CGWindowID(1)]))
    }

    static func captureStability_visibilityTransitionIsRejected() async throws {
        let visible = captureState(isOnScreen: true)
        let offscreen = captureState(isOnScreen: false)

        let minimizing = PreviewCaptureStabilityPolicy.acceptedWindowIDs(
            capturedWindowIDs: [1],
            before: [1: visible],
            after: [1: offscreen],
            scope: .currentSpace
        )
        let restoring = PreviewCaptureStabilityPolicy.acceptedWindowIDs(
            capturedWindowIDs: [1],
            before: [1: offscreen],
            after: [1: visible],
            scope: .currentSpace
        )

        try expect(minimizing.isEmpty, "minimization transition frame must be rejected")
        try expect(restoring.isEmpty, "restore transition frame must be rejected")
    }

    static func captureStability_boundsTransitionIsRejected() async throws {
        let before = captureState(bounds: CGRect(x: 100, y: 100, width: 1200, height: 800))
        let after = captureState(bounds: CGRect(x: 140, y: 120, width: 1160, height: 760))
        let accepted = PreviewCaptureStabilityPolicy.acceptedWindowIDs(
            capturedWindowIDs: [1],
            before: [1: before],
            after: [1: after],
            scope: .currentSpace
        )

        try expect(accepted.isEmpty, "a moving or resizing window must not replace a stable preview")
    }

    static func captureStability_privacyOrIdentityTransitionIsRejected() async throws {
        let before = captureState(ownerPID: 42, sharingState: 1)
        let privateAfter = captureState(ownerPID: 42, sharingState: 0)
        let reusedIDAfter = captureState(ownerPID: 84, sharingState: 1)

        let privateCapture = PreviewCaptureStabilityPolicy.acceptedWindowIDs(
            capturedWindowIDs: [1],
            before: [1: before],
            after: [1: privateAfter],
            scope: .currentSpace
        )
        let reusedIDCapture = PreviewCaptureStabilityPolicy.acceptedWindowIDs(
            capturedWindowIDs: [1],
            before: [1: before],
            after: [1: reusedIDAfter],
            scope: .currentSpace
        )

        try expect(privateCapture.isEmpty, "a newly-private window must reject the captured frame")
        try expect(reusedIDCapture.isEmpty, "a reused window id must reject the captured frame")
    }

    static func captureStability_currentSpaceRejectsStableOffscreenWindow() async throws {
        let offscreen = captureState(isOnScreen: false)
        let currentSpace = PreviewCaptureStabilityPolicy.acceptedWindowIDs(
            capturedWindowIDs: [1],
            before: [1: offscreen],
            after: [1: offscreen],
            scope: .currentSpace
        )
        let allSpaces = PreviewCaptureStabilityPolicy.acceptedWindowIDs(
            capturedWindowIDs: [1],
            before: [1: offscreen],
            after: [1: offscreen],
            scope: .allSpaces
        )

        try expect(currentSpace.isEmpty)
        try expectEqual(allSpaces, Set([CGWindowID(1)]))
    }

    static func captureStability_explicitOffscreenAllowanceIsExact() async throws {
        let offscreen = captureState(isOnScreen: false)
        let accepted = PreviewCaptureStabilityPolicy.acceptedWindowIDs(
            capturedWindowIDs: [1, 2],
            before: [1: offscreen, 2: offscreen],
            after: [1: offscreen, 2: offscreen],
            scope: .currentSpace,
            allowedOffscreenWindowIDs: [1]
        )
        let moved = captureState(
            bounds: CGRect(x: 120, y: 100, width: 1200, height: 800),
            isOnScreen: false
        )
        let unstable = PreviewCaptureStabilityPolicy.acceptedWindowIDs(
            capturedWindowIDs: [1],
            before: [1: offscreen],
            after: [1: moved],
            scope: .currentSpace,
            allowedOffscreenWindowIDs: [1]
        )

        try expectEqual(accepted, Set([CGWindowID(1)]))
        try expect(unstable.isEmpty, "offscreen allowance must not bypass transition checks")
    }

    static func captureStability_missingOnScreenStateRequiresExplicitAllowance() async throws {
        try expectNil(PreviewCaptureStabilityPolicy.onScreenState(
            rawValue: nil,
            allowMissingAsOffscreen: false
        ))
        try expectEqual(
            PreviewCaptureStabilityPolicy.onScreenState(
                rawValue: nil,
                allowMissingAsOffscreen: true
            ),
            false
        )
        try expectEqual(
            PreviewCaptureStabilityPolicy.onScreenState(
                rawValue: true,
                allowMissingAsOffscreen: false
            ),
            true
        )
    }

    private static func captureState(
        ownerPID: pid_t = 42,
        bounds: CGRect = CGRect(x: 100, y: 100, width: 1200, height: 800),
        isOnScreen: Bool = true,
        sharingState: Int = 1
    ) -> PreviewCaptureWindowState {
        PreviewCaptureWindowState(
            ownerPID: ownerPID,
            bounds: bounds,
            isOnScreen: isOnScreen,
            sharingState: sharingState,
            alpha: 1
        )
    }
}
