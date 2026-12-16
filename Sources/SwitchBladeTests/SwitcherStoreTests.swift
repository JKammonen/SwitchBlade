import AppKit
import Carbon.HIToolbox
@testable import SwitchBladeCore

enum SwitcherStoreTests {

    static let all: [(String, @MainActor () async throws -> Void)] = [
        ("Store/transparentCaptureClearsDisplayedAndReopenedPreview", transparentCaptureClearsDisplayedAndReopenedPreview),
        ("Store/freshOpenUsesMRUBeforeEmptyMerge", freshOpenUsesMRUBeforeEmptyMerge),
        ("SpaceOrder/transitionReleaseUsesOtherSpace", transitionReleaseUsesOtherSpace),
        ("SpaceOrder/cachedReopenRevalidatesFallback", cachedReopenRevalidatesFallback),
        ("SpaceOrder/lateFallbackSelectsSecondInBothDirections", lateFallbackSelectsSecond),
        ("SpaceOrder/explicitChoiceSurvivesLateFallback", explicitChoiceSurvivesLateFallback),
        ("SpaceOrder/quickReleaseAndReverseUseVerifiedRows", quickReleaseAndReverseUseVerifiedRows),
        ("Store/minimizedMergePreservesVisibleOrderAndSelection", minimizedMergePreservesVisibleOrderAndSelection),
        ("Store/minimizedOnlyPanelRetainsUnavailableThenClosesWhenEmpty", minimizedOnlyPanelRetainsUnavailableThenClosesWhenEmpty),
        ("Store/warmupDoesNotRetainRecreatedSingleWindow", warmupDoesNotRetainRecreatedSingleWindow),
        // cycle / show
        ("Store/cycle_whenNotVisible_showsPanel", cycle_showsPanel),
        ("Store/cycle_whenNotVisible_emptySnapshot_doesNotShow", cycle_emptyNoShow),
        ("Store/cycle_whenNotVisible_preselectsSecondItem", cycle_preselectsSecond),
        ("Store/cycle_whenNotVisible_singleItem_selectsIt", cycle_singleItem),
        ("Store/cycle_whenVisible_movesForward", cycle_visibleForward),
        ("Store/cycle_whenVisible_movesBackward_wraps", cycle_visibleBackwardWraps),
        ("Store/cycle_selectionWrapsAtEnd", cycle_selectionWraps),
        ("Store/requestCycle_marksSwitchingSynchronously", requestCycle_marksSwitchingSynchronously),
        ("Store/requestCycle_fastReleaseCommitsWithoutShowingPanel", requestCycle_fastReleaseCommitsWithoutShowingPanel),
        ("Store/requestCycle_fastReleaseActivationFailure_showsPanel", requestCycle_fastReleaseActivationFailureShowsPanel),
        ("Store/requestCycle_rapidInputQueuesWhileResolving", requestCycleRapidInputQueuesWhileResolving),
        ("Store/requestCycle_mixedDirectionsCanReturnToFrontmost", requestCycleMixedDirectionsCanReturnToFrontmost),
        ("Store/requestCycle_backwardColdOpenWrapsToLast", requestCycleBackwardColdOpenWrapsToLast),
        ("Store/requestCycle_usesCachedItemsWithoutSnapshot", requestCycle_usesCachedItemsWithoutSnapshot),
        ("Store/cachedOpenIgnoresUnrelatedWorkspaceNotifications", cachedOpenIgnoresUnrelatedWorkspaceNotifications),
        ("Store/requestCycle_bypassesFreshCacheAfterExternalActivation", requestCycle_bypassesFreshCacheAfterExternalActivation),
        ("Store/requestCycle_rebasesFreshCacheAfterSingleWindowExternalActivation", requestCycle_rebasesFreshCacheAfterSingleWindowExternalActivation),
        ("Store/requestCycle_backgroundedAppKeepsCachedPreviewAfterExternalActivation", requestCycle_backgroundedAppKeepsCachedPreviewAfterExternalActivation),
        ("Store/requestCycle_cachedSecondTabMovesSelectionBeforePanelShows", requestCycle_cachedSecondTabMovesSelectionBeforePanelShows),
        ("Store/requestCycle_cachedSecondTabAfterSlowCacheSeed", requestCycle_cachedSecondTabAfterSlowCacheSeed),
        ("Store/requestCycle_immediateReopenAfterCommitUsesUpdatedCachedOrder", requestCycle_immediateReopenAfterCommitUsesUpdatedCachedOrder),
        ("Store/requestCycle_doesNotReusePreOpenWarmupSnapshot", requestCycle_reusesInFlightWarmupSnapshot),
        ("Store/requestCycle_slowSnapshotDoesNotPaySecondPanelDelay", requestCycle_slowSnapshotDoesNotPaySecondPanelDelay),
        ("Store/requestCycle_usesStaleCachedItemsImmediatelyThenRefreshes", requestCycle_usesStaleCachedItemsImmediatelyThenRefreshes),
        ("Store/requestCycle_currentAppMultiWindowCacheUsesFreshSnapshot", requestCycle_currentAppMultiWindowCacheUsesFreshSnapshot),
        ("Store/requestCycle_currentAppFocusedSiblingKeepsConcreteMRURank", requestCycle_currentAppFocusedSiblingKeepsConcreteMRURank),
        ("Store/requestCycle_warmCurrentAppCacheTracksFocusedSibling", requestCycle_warmCurrentAppCacheTracksFocusedSibling),
        ("Store/requestCycle_staleCacheHealTracksFocusedSiblingWhileOpen", requestCycle_staleCacheHealTracksFocusedSiblingWhileOpen),
        ("Store/requestCycle_focusRankRejectsAmbiguousSnapshots", requestCycle_focusRankRejectsAmbiguousSnapshots),
        ("Store/requestCycle_staleRefreshDoesNotShowVisiblePanelAgain", requestCycle_staleRefreshDoesNotShowVisiblePanelAgain),
        ("Store/requestCycle_staleCachedOpenHealsCacheEvenAfterImmediateCommit", requestCycle_staleCachedOpenHealsCacheEvenAfterImmediateCommit),
        ("Store/requestCycle_staleSameAppQuickReleaseWaitsForFreshSnapshot", requestCycle_staleSameAppQuickReleaseWaitsForFreshSnapshot),
        ("Store/cachedDelayPath_mergesMinimizedAfterPanelShow", cachedDelayPath_mergesMinimized),
        ("Store/requestCycle_cachedOpenIncludesRememberedMinimizedBeforeAXMerge", requestCycle_cachedOpenIncludesRememberedMinimizedBeforeAXMerge),
        ("Store/minimizedMerge_clearsRememberedMinimizedWhenAXSnapshotEmpty", minimizedMerge_clearsRememberedMinimizedWhenAXSnapshotEmpty),
        ("Store/minimizedMerge_doesNotReuseAppFallbackOnQuickReopen", minimizedMergeDoesNotReuseAppFallbackOnQuickReopen),
        ("Store/minimizedMerge_partialScanReplacesAppFallbackWithConcreteWindow", minimizedMergePartialScanReplacesAppFallbackWithConcreteWindow),
        ("Store/minimizedMerge_incompleteSnapshotKeepsRememberedMinimized", minimizedMergeIncompleteSnapshotKeepsRememberedMinimized),
        ("Store/minimizedMerge_keepsSyntheticWindowAtMRURank", minimizedMerge_keepsSyntheticWindowAtMRURank),
        ("Store/minimizedMerge_redactedTitleShowsAppOnly", minimizedMerge_redactedTitleShowsAppOnly),
        ("Store/minimizedMerge_windowServerIDReplacesTransitioningVisibleRowAndKeepsPreview", minimizedMergeWindowServerIDReplacesTransitioningVisibleRowAndKeepsPreview),
        ("Store/minimizedMerge_capturesShareableWindowServerRow", minimizedMergeCapturesShareableWindowServerRow),
        ("Store/minimizedMerge_limitsCaptureBatch", minimizedMergeLimitsCaptureBatch),
        ("Store/appFallback_activatesApplicationWithoutWindowActions", appFallbackActivatesApplicationWithoutWindowActions),
        ("Store/minimizedMerge_replacesMatchingAppFallback", minimizedMergeReplacesMatchingAppFallback),
        ("Store/minimizedMerge_reflowsPanelForVisibleItemCount", minimizedMergeReflowsPanelForVisibleItemCount),
        ("Store/minimizedMerge_cancellationStopsUnderlyingAXWork", minimizedMergeCancellationStopsUnderlyingWork),
        // ordering
        ("Store/ordering_putsFrontmostAppFirst", ordering_frontmost),
        ("Store/ordering_recentlyUsedAfterFrontmost", ordering_recent),
        ("Store/ordering_alphabeticalKeepsFrontmostFirst", ordering_alphabeticalKeepsFrontmostFirst),
        ("Store/ordering_appGroupedKeepsFrontmostFirst", ordering_appGroupedKeepsFrontmostFirst),
        // preview modes
        ("Store/previewMode_iconsOnlySkipsCaptures", previewMode_iconsOnlySkipsCaptures),
        ("Store/previewMode_iconsOnlyDropsCachedPreviews", previewModeIconsOnlyDropsCachedPreviews),
        ("Store/filterSettingChange_invalidatesCachedWindowList", filterSettingChangeInvalidatesCachedWindowList),
        ("Store/filterSettingChange_rejectsInFlightWarmupSnapshot", filterSettingChangeRejectsInFlightWarmupSnapshot),
        ("Store/previewCapture_skipsUncapturableItems", previewCapture_skipsUncapturableItems),
        ("Store/previewCapture_rejectsUniformBlackFrame", previewCaptureRejectsUniformBlackFrame),
        ("Store/previewCapture_limitsDeferredBatch", previewCapture_limitsDeferredBatch),
        ("Store/previewCapture_slowPriorityDoesNotDelayOtherWindows", previewCaptureSlowPriorityDoesNotDelayOtherWindows),
        ("Store/previewCapture_skipsCachedDeferredItems", previewCapture_skipsCachedDeferredItems),
        ("Store/offSpaceSiblingStaysSelectable", offSpaceSiblingStaysSelectable),
        ("Store/launchWarmsVerifiedOffSpacePreview", launchWarmsVerifiedOffSpacePreview),
        ("Store/warmPreviewCache_populatesFirstOpen", warmPreviewCache_populatesFirstOpen),
        ("Store/warmPreviewCache_primesHiddenDisplayItems", warmPreviewCache_primesHiddenDisplayItems),
        ("Store/warmPreviewCache_limitsBackgroundCaptureBatch", warmPreviewCache_limitsBackgroundCaptureBatch),
        ("Store/warmPreviewCache_iconsOnlySkipsCaptures", warmPreviewCache_iconsOnlySkipsCaptures),
        // handleKeyDown
        ("Store/handleKeyDown_whenNotVisible_false", handleKeyDown_notVisible),
        ("Store/handleKeyDown_tab_forward", handleKeyDown_tabForward),
        ("Store/handleKeyDown_shiftTab_backward", handleKeyDown_shiftTabBackward),
        ("Store/handleKeyDown_arrows_move", handleKeyDown_arrows),
        ("Store/handleKeyDown_return_commits", handleKeyDown_returnCommits),
        ("Store/handleKeyDown_escape_cancels", handleKeyDown_escape),
        ("Store/handleKeyDown_unknownKey_false", handleKeyDown_unknown),
        ("Store/handleKeyDown_home_selectsFirst", handleKeyDown_home),
        ("Store/handleKeyDown_end_selectsLast", handleKeyDown_end),
        ("Store/handleKeyDown_cmdQ_quitsSelectedApp", handleKeyDown_cmdQ),
        ("Store/handleKeyDown_cmdH_hidesSelectedApp", handleKeyDown_cmdH),
        ("Store/handleKeyDown_cmdComma_opensSettings", handleKeyDown_cmdComma),
        ("Store/permissionRecovery_opensRelevantCapability", permissionRecoveryOpensRelevantCapability),
        ("Store/handleKeyDown_optionArrow_snapsSelectedWindow", handleKeyDown_optionArrowSnaps),
        ("Store/handleKeyDown_companionModifiers_rejected", handleKeyDown_companionModifiersRejected),
        ("Store/handleKeyDown_voiceOverChordsPassThroughForEveryModifier", handleKeyDownVoiceOverChordsPassThroughForEveryModifier),
        ("Store/handleKeyDown_controlModifierUsesShiftSnapWithoutStealingVoiceOver", controlModifierUsesShiftForSnapWithoutStealingVoiceOver),
        ("Store/gridNavigation_matchesRenderedColumns", gridNavigationMatchesRenderedColumns),
        ("Store/updatePanelLayout_tracksRenderedColumnsAndTileWidth", updatePanelLayoutTracksRenderedColumnsAndTileWidth),
        ("Store/quit_removesAllWindowsOfThatPid", quit_removesAllPidWindows),
        ("Store/quit_failure_keepsPanelState", quit_failureKeepsPanelState),
        ("Store/hide_failure_keepsPanelVisible", hide_failureKeepsPanelVisible),
        ("Store/switchToPreviousApplication_activatesPreviousPid", switchToPreviousApplication_activatesPreviousPid),
        ("Store/switchToPreviousApplication_disabledSetting_skipsActivation", switchToPreviousApplication_disabledSetting),
        ("Store/switchToPreviousApplication_infersPreviousPidWhenUntracked", switchToPreviousApplication_infersPreviousPid),
        ("Store/switchToPreviousApplication_sameAppWindowsBounceInsteadOfPickingOtherApp", switchToPreviousApplication_sameAppWindowsBounceInsteadOfPickingOtherApp),
        ("Store/switchToPreviousApplication_usesSnapshotCurrentPidWhenTrackedPidIsStale", switchToPreviousApplication_usesSnapshotCurrentPidWhenTrackedPidIsStale),
        ("Store/switchToPreviousApplication_repeatedCallsCanBounceBetweenTwoApps", switchToPreviousApplication_bouncesBetweenTwoApps),
        ("Store/switchToPreviousApplication_concurrentGestureDropped", switchToPreviousApplication_concurrentGestureDropped),
        ("Store/switchToPreviousApplication_singleWindowCachedPreviousPidSkipsSnapshot", switchToPreviousApplication_singleWindowCachedPreviousPidSkipsSnapshot),
        ("Store/switchToPreviousApplication_failure_preservesHistory", switchToPreviousApplication_failurePreservesHistory),
        ("Store/handleModifierMouseSwitch_visible_commitsSelection", handleModifierMouseSwitch_visibleCommitsSelection),
        ("Store/snap_item_hidesAndRoutesToActivator", snap_itemRoutesToActivator),
        ("Store/snap_failure_keepsPanelVisible", snap_failureKeepsPanelVisible),
        // commit / cancel
        ("Store/commitSelection_activatesAndHides", commit_activates),
        ("Store/commitSelection_hidesAfterDelayedActivationCompletes", commit_hidesAfterDelayedActivationCompletes),
        ("Store/commitSelection_reopenDuringActivationIsIgnored", commit_reopenDuringActivationIsIgnored),
        ("Store/commitSelection_activationFailure_keepsPanelOpen", commit_activationFailureKeepsPanelOpen),
        ("Store/commitSelection_withNoSelection_hides", commit_noSelection),
        ("Store/cancel_hidesWithoutActivating", cancel_hides),
        // close
        ("Store/close_callsActivator_removesFromItems", close_callsActivator),
        ("Store/close_failureKeepsItemVisible", close_failureKeepsItemVisible),
        ("Store/close_lastItem_hidesPanel", close_lastItem),
        ("Store/close_selectedItem_picksNeighbor", close_picksNeighbor),
        // hover
        ("Store/hover_isIgnoredImmediatelyAfterShow", hover_ignoredInitially),
        // choose
        ("Store/choose_setsSelectionAndCommits", choose_commits)
    ]

    // MARK: cycle / show

    @MainActor static func transparentCaptureClearsDisplayedAndReopenedPreview() async throws {
        let settings = SwitchBladeSettings.shared
        let oldMode = settings.previewMode
        settings.previewMode = .livePreviews
        defer { settings.previewMode = oldMode }
        let (store, catalog, _, _) = makeStore(activationWarmupWindow: -1)
        let good = makeRasterPreview()
        catalog.visibleItems = [makeItem(id: 1, pid: 100)]
        catalog.previewsToReturn = [1: good]
        await store.warmPreviewCache(context: "seed")
        catalog.previewsToReturn = [1: makeRasterPreview(alpha: 0)]
        store.requestCycle(forward: true)
        await runPendingMainTasks()
        try expect(store.isVisible)
        try expectNil(store.items.first?.preview, "A protected/empty capture must remove even an already displayed good frame")
        store.cancel()
        await runPendingMainTasks()
        catalog.previewsToReturn = [:]
        store.requestCycle(forward: true)
        await runPendingMainTasks()
        try expectNil(store.items.first?.preview, "Cached reopen must not resurrect the rejected frame")
        store.cancel()
    }

    @MainActor static func cycle_showsPanel() async throws {
        let (store, catalog, _, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2),
            makeItem(id: 3)
        ]
        var onShowCalls = 0
        store.onShow = { onShowCalls += 1 }

        await openSwitcher(store)

        try expect(store.isVisible)
        try expectEqual(store.items.count, 3)
        try expectEqual(catalog.visibleSnapshotCount, 1)
        try expectEqual(onShowCalls, 1)
    }

    @MainActor static func cycle_emptyNoShow() async throws {
        let (store, catalog, _, _) = makeStore()
        catalog.visibleItems = []
        var onShowCalls = 0
        store.onShow = { onShowCalls += 1 }

        store.requestCycle(forward: true)
        await runPendingMainTasks()

        try expect(!store.isVisible)
        try expect(store.items.isEmpty)
        try expectEqual(onShowCalls, 0)
    }

    @MainActor static func cycle_preselectsSecond() async throws {
        let (store, catalog, _, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2),
            makeItem(id: 3)
        ]
        await openSwitcher(store)
        try expectEqual(store.selectedID, 2)
    }

    @MainActor static func cycle_singleItem() async throws {
        let (store, catalog, _, _) = makeStore()
        catalog.visibleItems = [makeItem(id: 1, isFrontmostApp: true)]
        await openSwitcher(store)
        try expectEqual(store.selectedID, 1)
    }

    @MainActor static func cycle_visibleForward() async throws {
        let (store, catalog, _, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2),
            makeItem(id: 3)
        ]
        await openSwitcher(store)               // selected = 2
        store.cycle(forward: true)
        try expectEqual(store.selectedID, 3)
    }

    @MainActor static func cycle_visibleBackwardWraps() async throws {
        let (store, catalog, _, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2),
            makeItem(id: 3)
        ]
        await openSwitcher(store)               // selected = 2
        store.cycle(forward: false)             // → 1
        store.cycle(forward: false)             // wraps → 3
        try expectEqual(store.selectedID, 3)
    }

    @MainActor static func cycle_selectionWraps() async throws {
        let (store, catalog, _, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2)
        ]
        await openSwitcher(store)               // selected = 2
        store.cycle(forward: true)              // wraps → 1
        try expectEqual(store.selectedID, 1)
        store.cycle(forward: true)              // → 2
        try expectEqual(store.selectedID, 2)
    }

    @MainActor static func requestCycle_marksSwitchingSynchronously() async throws {
        let (store, catalog, _, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2)
        ]

        store.requestCycle(forward: true)

        try expect(store.isSwitching, "event-tap path should mark release tracking before async open work runs")
        try expect(!store.isVisible, "cache-miss path should not synchronously show before the off-main snapshot returns")
        try expectEqual(catalog.visibleSnapshotCount, 0)
        await runPendingMainTasks()
    }

    @MainActor static func requestCycle_fastReleaseCommitsWithoutShowingPanel() async throws {
        let (store, catalog, activator, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2)
        ]
        var onShowCalls = 0
        store.onShow = { onShowCalls += 1 }

        store.requestCycle(forward: true)
        store.commitSelection()
        await runPendingMainTasks()

        try expectEqual(activator.activatedItems.map(\.id), [2])
        try expect(!store.isVisible)
        try expectEqual(onShowCalls, 0)
        try expectEqual(catalog.captureCallCount, 0)
    }

    @MainActor static func requestCycle_fastReleaseActivationFailureShowsPanel() async throws {
        let (store, catalog, activator, _) = makeStore()
        activator.activationSucceeds = false
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2)
        ]
        var onShowCalls = 0
        store.onShow = { onShowCalls += 1 }

        store.requestCycle(forward: true)
        store.commitSelection()
        await runPendingMainTasks()

        try expectEqual(activator.activatedItems.map(\.id), [2])
        try expect(store.isVisible)
        try expectEqual(onShowCalls, 1)
        try expectEqual(store.selectedID, 2)
    }

    @MainActor static func requestCycleRapidInputQueuesWhileResolving() async throws {
        let (store, catalog, _, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2),
            makeItem(id: 3)
        ]
        catalog.visibleSnapshotDelayNanoseconds = 100_000_000

        store.requestCycle(forward: true)
        store.requestCycle(forward: true)

        await runPendingMainTasks()
        try? await Task.sleep(nanoseconds: 150_000_000)
        await runPendingMainTasks()

        try expect(store.isVisible)
        try expectEqual(store.selectedID, 3)
        try expectEqual(catalog.visibleSnapshotCount, 1)
    }

    @MainActor static func requestCycleBackwardColdOpenWrapsToLast() async throws {
        let (store, catalog, _, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2),
            makeItem(id: 3)
        ]

        store.requestCycle(forward: false)
        await runPendingMainTasks()

        try expect(store.isVisible)
        try expectEqual(store.selectedID, 3)
    }

    @MainActor static func requestCycleMixedDirectionsCanReturnToFrontmost() async throws {
        for directions in [[true, false], [false, true]] {
            let (store, catalog, _, _) = makeStore()
            catalog.visibleItems = [
                makeItem(id: 1, isFrontmostApp: true),
                makeItem(id: 2),
                makeItem(id: 3)
            ]
            catalog.visibleSnapshotDelayNanoseconds = 80_000_000

            for forward in directions {
                store.requestCycle(forward: forward)
            }
            try? await Task.sleep(nanoseconds: 120_000_000)
            await runPendingMainTasks()

            try expect(store.isVisible)
            try expectEqual(store.selectedID, 1)
            store.cancel()
        }
    }

    @MainActor static func cachedOpenIgnoresUnrelatedWorkspaceNotifications() async throws {
        let center = NotificationCenter()
        let (store, catalog, _, _) = makeStore(workspaceNotificationCenter: center,
                                              initialFrontmostAppPID: 100, switchBladePID: 999)
        defer { store.cancel() }
        catalog.visibleItems = [makeItem(id: 1, pid: 100, isFrontmostApp: true),
                                makeItem(id: 2, pid: NSRunningApplication.current.processIdentifier)]
        try await seedOpenItemsCache(store)
        let snapshots = catalog.visibleSnapshotCount
        // This is process-local notification delivery, not real app activation.
        // Fixture stores must not receive the user's unrelated workspace events.
        NSWorkspace.shared.notificationCenter.post(
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            userInfo: [NSWorkspace.applicationUserInfoKey: NSRunningApplication.current]
        )
        store.requestCycle(forward: true)
        try expect(store.isVisible, "live workspace notifications must not invalidate a fixture's seeded cache")
        try expectEqual(catalog.visibleSnapshotCount, snapshots)
        store.cancel()
        center.post(name: NSWorkspace.didActivateApplicationNotification, object: nil,
                    userInfo: [NSWorkspace.applicationUserInfoKey: NSRunningApplication.current])
        store.requestCycle(forward: true)
        try expectEqual(store.items.first?.id, 2, "the explicitly injected workspace must still deliver activations")
    }

    @MainActor static func requestCycle_usesCachedItemsWithoutSnapshot() async throws {
        let (store, catalog, _, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2)
        ]
        try await seedOpenItemsCache(store)

        let baselineSnapshots = catalog.visibleSnapshotCount
        catalog.visibleItems = [
            makeItem(id: 3, isFrontmostApp: true),
            makeItem(id: 4)
        ]

        store.requestCycle(forward: true)

        try expect(store.isSwitching)
        try expect(store.isVisible, "cached request should show immediately once the warm item list is ready")
        try expectEqual(catalog.visibleSnapshotCount, baselineSnapshots)

        try expectEqual(store.items.map(\.id), [1, 2])
        try expectEqual(catalog.visibleSnapshotCount, baselineSnapshots)
    }

    @MainActor static func requestCycle_bypassesFreshCacheAfterExternalActivation() async throws {
        let (store, catalog, _, _) = makeStore(activationWarmupWindow: -1)
        catalog.visibleItems = [
            makeItem(id: 1, pid: 100, isFrontmostApp: true),
            makeItem(id: 2, pid: 200)
        ]
        try await seedOpenItemsCache(store)

        let baselineSnapshots = catalog.visibleSnapshotCount
        catalog.visibleItems = [
            makeItem(id: 3, pid: 300, isFrontmostApp: true),
            makeItem(id: 4, pid: 100)
        ]
        store.handleAppActivation(pid: 300)

        store.requestCycle(forward: true)

        try expect(store.isSwitching)
        try expect(!store.isVisible, "fresh snapshot path should still keep the quick-release window hidden at first")

        try? await Task.sleep(nanoseconds: 130_000_000)
        await runPendingMainTasks()

        try expect(store.isVisible)
        try expectEqual(store.items.map(\.id), [3, 4])
        try expectEqual(catalog.visibleSnapshotCount, baselineSnapshots + 1)
    }

    @MainActor static func requestCycle_rebasesFreshCacheAfterSingleWindowExternalActivation() async throws {
        let (store, catalog, _, _) = makeStore(
            activationWarmupWindow: -1,
            initialFrontmostAppPID: 100
        )
        catalog.visibleItems = [
            makeItem(id: 1, pid: 100, isFrontmostApp: true),
            makeItem(id: 2, pid: 200)
        ]
        try await seedOpenItemsCache(store)

        catalog.visibleSnapshotDelayNanoseconds = 200_000_000
        let baselineSnapshots = catalog.visibleSnapshotCount
        store.handleAppActivation(pid: 200)

        store.requestCycle(forward: true)

        try expect(store.isVisible, "single-window rebased cache should show without waiting for a fresh snapshot")
        try expectEqual(store.items.map(\.id), [2, 1])
        try expectEqual(store.items.map(\.isFrontmostApp), [true, false])
        try expectEqual(store.selectedID, 1)
        try expect(
            catalog.visibleSnapshotCount <= baselineSnapshots + 1,
            "background cache healing may start, but the panel must not wait for it"
        )
    }

    @MainActor static func requestCycle_backgroundedAppKeepsCachedPreviewAfterExternalActivation() async throws {
        let settings = SwitchBladeSettings.shared
        let oldPreviewMode = settings.previewMode
        settings.previewMode = .livePreviews
        defer { settings.previewMode = oldPreviewMode }

        let preview = NSImage(size: CGSize(width: 10, height: 10))
        let (store, catalog, _, _) = makeStore(
            activationWarmupWindow: -1,
            initialFrontmostAppPID: 100
        )
        catalog.visibleItems = [
            makeItem(id: 1, pid: 100, appName: "Safari", title: "Tab A", isFrontmostApp: true, bundleIdentifier: "com.apple.Safari"),
            makeItem(id: 2, pid: 200, appName: "Notes", title: "Note", bundleIdentifier: "com.apple.Notes")
        ]
        catalog.previewsToReturn = [1: preview]

        await store.warmPreviewCache(context: "seed")
        store.requestCycle(forward: true)
        await runPendingMainTasks()
        try expect(store.items.first(where: { $0.id == 1 })?.preview === preview)

        store.cancel()
        await runPendingMainTasks()

        catalog.previewsToReturn = [:]
        catalog.visibleItems = [
            makeItem(id: 2, pid: 200, appName: "Notes", title: "Note", isFrontmostApp: true, bundleIdentifier: "com.apple.Notes"),
            makeItem(id: 1, pid: 100, appName: "Safari", title: "Tab A", bundleIdentifier: "com.apple.Safari")
        ]
        store.handleAppActivation(pid: 200)
        store.requestCycle(forward: true)
        await runPendingMainTasks()

        try expect(store.isVisible)
        try expectEqual(store.items.map(\.id), [2, 1])
        // Stale-while-revalidate: the backgrounded app keeps its cached preview so
        // the next open shows it instantly instead of flashing an icon. With warmup
        // disabled and no fresh capture available, the cached image must still be
        // present (a later capture would replace it in place).
        try expect(
            store.items.first(where: { $0.id == 1 })?.preview === preview,
            "backgrounded app should keep showing its cached preview, not blank to an icon"
        )
    }

    /// Outlook-style repro: focus moves to a sibling window while the app is
    /// already frontmost, so macOS sends no application-activation notification.
    /// The fresh open must still give that exact focused window a concrete rank;
    /// otherwise it falls to snapshot fallback as soon as another app is frontmost.
    @MainActor static func requestCycle_currentAppFocusedSiblingKeepsConcreteMRURank() async throws {
        let tracker = MRUTracker(userDefaults: makeIsolatedUserDefaults())
        let (store, catalog, _, _) = makeStore(mruTracker: tracker)
        let initialItems = [
            makeItem(id: 10, pid: 100, appName: "Outlook", title: "Inbox", bundleIdentifier: "com.microsoft.Outlook"),
            makeItem(id: 20, pid: 200, appName: "Browser", title: "Docs", bundleIdentifier: "com.example.browser"),
            makeItem(id: 30, pid: 300, appName: "Editor", title: "Code", bundleIdentifier: "com.example.editor")
        ]
        tracker.rememberSelection(10, in: initialItems)
        tracker.rememberSelection(20, in: initialItems)
        tracker.rememberSelection(30, in: initialItems)

        catalog.visibleItems = [
            makeItem(id: 11, pid: 100, appName: "Outlook", title: "Message", isFrontmostApp: true, bundleIdentifier: "com.microsoft.Outlook"),
            makeItem(id: 10, pid: 100, appName: "Outlook", title: "Inbox", isFrontmostApp: true, bundleIdentifier: "com.microsoft.Outlook"),
            initialItems[2],
            initialItems[1]
        ]
        await openSwitcher(store)

        let afterAnotherAppBecomesFrontmost = [
            makeItem(id: 30, pid: 300, appName: "Editor", title: "Code", isFrontmostApp: true, bundleIdentifier: "com.example.editor"),
            makeItem(id: 11, pid: 100, appName: "Outlook", title: "Message", bundleIdentifier: "com.microsoft.Outlook"),
            makeItem(id: 10, pid: 100, appName: "Outlook", title: "Inbox", bundleIdentifier: "com.microsoft.Outlook"),
            initialItems[1]
        ]
        let ordered = tracker.orderedForDisplay(from: afterAnotherAppBecomesFrontmost)

        try expectEqual(ordered.map(\.id), [30, 11, 20, 10])
    }

    /// The production Outlook path normally starts with a warm multi-window
    /// cache. That cache must force a fresh snapshot, and stabilizing its order
    /// must not undo the focused sibling's new concrete rank.
    @MainActor static func requestCycle_warmCurrentAppCacheTracksFocusedSibling() async throws {
        let tracker = MRUTracker(userDefaults: makeIsolatedUserDefaults())
        let (store, catalog, _, _) = makeStore(
            mruTracker: tracker,
            initialFrontmostAppPID: 100
        )
        let initialItems = [
            makeItem(id: 10, pid: 100, appName: "Outlook", title: "Inbox", bundleIdentifier: "com.microsoft.Outlook"),
            makeItem(id: 20, pid: 200, appName: "Browser", title: "Docs", bundleIdentifier: "com.example.browser"),
            makeItem(id: 30, pid: 300, appName: "Editor", title: "Code", bundleIdentifier: "com.example.editor")
        ]
        tracker.rememberSelection(10, in: initialItems)
        tracker.rememberSelection(20, in: initialItems)
        tracker.rememberSelection(30, in: initialItems)

        catalog.visibleItems = [
            makeItem(id: 10, pid: 100, appName: "Outlook", title: "Inbox", isFrontmostApp: true, bundleIdentifier: "com.microsoft.Outlook"),
            makeItem(id: 12, pid: 100, appName: "Outlook", title: "Calendar", isFrontmostApp: true, bundleIdentifier: "com.microsoft.Outlook"),
            initialItems[2],
            initialItems[1]
        ]
        try await seedOpenItemsCache(store)

        let baselineSnapshots = catalog.visibleSnapshotCount
        catalog.visibleItems = [
            makeItem(id: 11, pid: 100, appName: "Outlook", title: "Message", isFrontmostApp: true, bundleIdentifier: "com.microsoft.Outlook"),
            makeItem(id: 10, pid: 100, appName: "Outlook", title: "Inbox", isFrontmostApp: true, bundleIdentifier: "com.microsoft.Outlook"),
            initialItems[2],
            initialItems[1]
        ]

        store.requestCycle(forward: true)
        try expect(!store.isVisible, "warm multi-window cache must wait for the focused-window snapshot")
        await runPendingMainTasks()

        try expect(store.isVisible)
        try expectEqual(catalog.visibleSnapshotCount, baselineSnapshots + 1)
        try expectEqual(tracker.recentWindowIDs.first, 11)

        let afterAnotherAppBecomesFrontmost = [
            makeItem(id: 30, pid: 300, appName: "Editor", title: "Code", isFrontmostApp: true, bundleIdentifier: "com.example.editor"),
            makeItem(id: 10, pid: 100, appName: "Outlook", title: "Inbox", bundleIdentifier: "com.microsoft.Outlook"),
            initialItems[1],
            makeItem(id: 11, pid: 100, appName: "Outlook", title: "Message", bundleIdentifier: "com.microsoft.Outlook")
        ]
        let ordered = tracker.orderedForDisplay(from: afterAnotherAppBecomesFrontmost)
        try expectEqual(ordered.map(\.id), [30, 11, 10, 20])
    }

    /// A stale cache can be shown immediately while a fresh snapshot heals it.
    /// While the switcher is still open, that authoritative snapshot must record
    /// the focused sibling just like the direct fresh-open path does.
    @MainActor static func requestCycle_staleCacheHealTracksFocusedSiblingWhileOpen() async throws {
        let tracker = MRUTracker(userDefaults: makeIsolatedUserDefaults())
        let (store, catalog, _, _) = makeStore(
            mruTracker: tracker,
            cachedOpenItemsMaxAge: -1
        )
        catalog.visibleItems = [
            makeItem(id: 10, pid: 100, appName: "Outlook", title: "Inbox", isFrontmostApp: true, bundleIdentifier: "com.microsoft.Outlook"),
            makeItem(id: 20, pid: 200, appName: "Browser", title: "Docs", bundleIdentifier: "com.example.browser")
        ]
        try await seedOpenItemsCache(store)

        catalog.visibleItems = [
            makeItem(id: 11, pid: 100, appName: "Outlook", title: "Message", isFrontmostApp: true, bundleIdentifier: "com.microsoft.Outlook"),
            makeItem(id: 10, pid: 100, appName: "Outlook", title: "Inbox", isFrontmostApp: true, bundleIdentifier: "com.microsoft.Outlook"),
            makeItem(id: 20, pid: 200, appName: "Browser", title: "Docs", bundleIdentifier: "com.example.browser")
        ]

        store.requestCycle(forward: true)
        try expect(store.isVisible, "stale cache should be visible while its fresh snapshot heals")
        await runPendingMainTasks()

        try expectEqual(tracker.recentWindowIDs.first, 11)
        let ordered = tracker.orderedForDisplay(from: [
            makeItem(id: 20, pid: 200, appName: "Browser", title: "Docs", isFrontmostApp: true, bundleIdentifier: "com.example.browser"),
            makeItem(id: 10, pid: 100, appName: "Outlook", title: "Inbox", bundleIdentifier: "com.microsoft.Outlook"),
            makeItem(id: 11, pid: 100, appName: "Outlook", title: "Message", bundleIdentifier: "com.microsoft.Outlook")
        ])
        try expectEqual(ordered.map(\.id), [20, 11, 10])
    }

    /// Focus rank is safe only when the snapshot names a concrete focused row
    /// and proves that its app has more than one window. Ambiguous, single-window,
    /// and app-fallback snapshots must leave concrete MRU history untouched.
    @MainActor static func requestCycle_focusRankRejectsAmbiguousSnapshots() async throws {
        do {
            let tracker = MRUTracker(userDefaults: makeIsolatedUserDefaults())
            let (store, catalog, _, _) = makeStore(mruTracker: tracker)
            catalog.visibleItems = [
                makeItem(id: 1, pid: 100, isFrontmostApp: true),
                makeItem(id: 2, pid: 200)
            ]
            await openSwitcher(store)
            try expectEqual(tracker.recentWindowIDs, [], "single-window app must not gain a concrete focus rank")
            store.cancel()
        }

        do {
            let tracker = MRUTracker(userDefaults: makeIsolatedUserDefaults())
            let (store, catalog, _, _) = makeStore(mruTracker: tracker)
            catalog.visibleItems = [
                makeItem(id: 3, pid: 300),
                makeItem(id: 4, pid: 300)
            ]
            await openSwitcher(store)
            try expectEqual(tracker.recentWindowIDs, [], "snapshot without a frontmost row must fail closed")
            store.cancel()
        }

        do {
            let tracker = MRUTracker(userDefaults: makeIsolatedUserDefaults())
            let (store, catalog, _, _) = makeStore(mruTracker: tracker)
            let fallbackID = SyntheticApplicationID.make(
                pid: 400,
                bundleIdentifier: "com.example.fallback",
                appName: "Fallback"
            )
            catalog.visibleItems = [
                makeItem(id: fallbackID, pid: 400, appName: "Fallback", title: "", isFrontmostApp: true),
                makeItem(id: 5, pid: 400, appName: "Fallback", isFrontmostApp: true)
            ]
            await openSwitcher(store)
            try expectEqual(tracker.recentWindowIDs, [], "application fallback must not gain a concrete window rank")
            store.cancel()
        }
    }

    // Regression guard for "minimized windows do not appear in the switcher":
    // the cached open path delays panel show by initialPanelShowDelayNanoseconds.
    // Previously, mergeGeneration was captured BEFORE showWithPreviews ran
    // (in the delay path), so the eventual merge-guard `previewGeneration ==
    // generation` always failed and minimized never merged. Now the merge is
    // scheduled inside showWithPreviews so the captured generation matches.
    @MainActor static func cachedDelayPath_mergesMinimized() async throws {
        let (store, catalog, _, _) = makeStore(initialPanelShowDelayNanoseconds: 120_000_000)
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2)
        ]
        catalog.minimizedItems = [
            makeItem(id: 99, isMinimized: true)
        ]
        // Prime cachedOpenItems via a full open + cancel cycle.
        try await seedOpenItemsCache(store)

        // requestCycle now uses the cached path with delayPanelShow=true.
        store.requestCycle(forward: true)

        // Wait past the panel-show delay so showWithPreviews has fired and
        // scheduleMinimizedMerge has captured the post-increment generation.
        try? await Task.sleep(nanoseconds: 200_000_000)
        await runPendingMainTasks()

        try expect(store.isVisible)
        try expect(
            store.items.contains(where: { $0.id == 99 }),
            "minimized window must merge into items after the delayed cached open"
        )
    }

    @MainActor static func requestCycle_cachedOpenIncludesRememberedMinimizedBeforeAXMerge() async throws {
        let (store, catalog, _, _) = makeStore()
        let frontmost = makeItem(
            id: 1,
            pid: 100,
            appName: "Codex",
            title: "Work",
            isFrontmostApp: true,
            bundleIdentifier: "com.openai.codex"
        )
        let finder = makeItem(
            id: 2,
            pid: 200,
            appName: "Finder",
            title: "Desktop",
            bundleIdentifier: "com.apple.finder"
        )
        let remindersID = SyntheticWindowID.make(pid: 300, index: 0, title: "Today")
        let reminders = makeItem(
            id: remindersID,
            pid: 300,
            appName: "Reminders",
            title: "Today",
            isMinimized: true,
            canCapturePreview: false,
            bundleIdentifier: "com.apple.reminders"
        )
        catalog.visibleItems = [frontmost, finder]
        catalog.minimizedItems = [reminders]

        await openSwitcher(store)
        for _ in 0 ..< 60 where !store.items.contains(where: { $0.id == remindersID }) {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        try expect(store.items.contains(where: { $0.id == remindersID }))

        store.cancel()
        await runPendingMainTasks()

        store.scheduleOpenItemsCacheWarmup(context: "test")
        await runPendingMainTasks()

        catalog.minimizedSnapshotDelayNanoseconds = 200_000_000
        store.requestCycle(forward: true)

        try expect(store.isVisible)
        try expect(
            store.items.contains(where: { $0.id == remindersID }),
            "remembered minimized row should be present on initial cached paint, before the delayed AX merge returns"
        )
    }

    @MainActor static func warmupDoesNotRetainRecreatedSingleWindow() async throws {
        let (store, catalog, _, _) = makeStore(initialFrontmostAppPID: 100)
        defer { store.cancel() }
        catalog.visibleItems = [makeItem(id: 1, pid: 100, isFrontmostApp: true)]
        try await seedOpenItemsCache(store)
        catalog.visibleItems = [makeItem(id: 2, pid: 100, isFrontmostApp: true)]
        store.scheduleOpenItemsCacheWarmup(context: "test-recreated-single-window")
        await runPendingMainTasks()
        try expectEqual(store.items.map(\.id), [2])
    }

    @MainActor static func minimizedOnlyPanelRetainsUnavailableThenClosesWhenEmpty() async throws {
        let (store, catalog, _, _) = makeStore(initialFrontmostAppPID: 100)
        defer { store.cancel() }
        catalog.visibleItems = [makeItem(id: 1, pid: 100, isFrontmostApp: true),
                                makeItem(id: 3, pid: 100, isFrontmostApp: true)]
        catalog.minimizedItems = [makeItem(id: 2, pid: 200, isMinimized: true)]
        await openSwitcher(store)
        for _ in 0..<60 where !store.items.contains(where: { $0.id == 2 }) {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        try expect(store.items.contains { $0.id == 2 })
        store.cancel()
        catalog.visibleItems = []
        catalog.minimizedItems = []
        catalog.unresolvedMinimizedProcessIDs = [200]
        catalog.minimizedSnapshotDelayNanoseconds = 50_000_000
        await openSwitcher(store)
        try? await Task.sleep(nanoseconds: 100_000_000)
        try expect(store.isVisible)
        try expectEqual(store.items.map(\.id), [2], "unavailable AX must retain the only minimized window")
        store.cancel()
        catalog.unresolvedMinimizedProcessIDs = []
        await openSwitcher(store)
        try? await Task.sleep(nanoseconds: 100_000_000)
        try expect(!store.isVisible, "confirmed empty minimized scan must dismiss the empty panel")
        try expect(store.items.isEmpty)
    }

    @MainActor static func minimizedMerge_clearsRememberedMinimizedWhenAXSnapshotEmpty() async throws {
        let (store, catalog, _, _) = makeStore()
        let frontmost = makeItem(id: 1, pid: 100, isFrontmostApp: true)
        let second = makeItem(id: 2, pid: 200)
        let minimizedID = SyntheticWindowID.make(pid: 300, index: 0, title: "Today")
        let minimized = makeItem(
            id: minimizedID,
            pid: 300,
            appName: "Reminders",
            title: "Today",
            isMinimized: true,
            canCapturePreview: false,
            bundleIdentifier: "com.apple.reminders"
        )
        catalog.visibleItems = [frontmost, second]
        catalog.minimizedItems = [minimized]

        await openSwitcher(store)
        for _ in 0 ..< 60 where !store.items.contains(where: { $0.id == minimizedID }) {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        try expect(store.items.contains(where: { $0.id == minimizedID }))

        store.cancel()
        await runPendingMainTasks()

        catalog.minimizedItems = []
        catalog.minimizedSnapshotDelayNanoseconds = 120_000_000
        store.requestCycle(forward: true)
        try expect(
            store.items.contains(where: { $0.id == minimizedID }),
            "remembered minimized row should cover the delay before the fresh minimized snapshot returns"
        )

        for _ in 0 ..< 60 where store.items.contains(where: { $0.id == minimizedID }) {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        try expect(
            !store.items.contains(where: { $0.id == minimizedID }),
            "empty AX minimized snapshot should remove the remembered minimized row instead of keeping a ghost tile"
        )
    }

    @MainActor static func minimizedMergeDoesNotReuseAppFallbackOnQuickReopen() async throws {
        let (store, catalog, activator, _) = makeStore()
        defer { store.cancel() }
        let fallback = makeItem(
            id: SyntheticApplicationID.make(pid: 300, bundleIdentifier: "com.apple.mail", appName: "Mail"),
            pid: 300, appName: "Mail", title: "", canCapturePreview: false, bundleIdentifier: "com.apple.mail"
        )
        let frontmost = makeItem(id: 1, pid: 100, isFrontmostApp: true)
        let otherWindow = makeItem(id: 2, pid: 200)
        catalog.visibleItems = [frontmost, otherWindow]
        catalog.minimizedItems = [fallback]
        await openSwitcher(store)
        for _ in 0 ..< 60 where !store.items.contains(where: { $0.id == fallback.id }) {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        try expect(store.items.contains { $0.id == fallback.id }, "the first scan should add Mail's fallback")
        store.cancel()

        catalog.minimizedItems = []
        catalog.minimizedSnapshotDelayNanoseconds = 100_000_000
        store.requestCycle(forward: true)
        try expectEqual(store.selectedID, otherWindow.id, "the initial selection must use a real window")
        try expect(!store.items.contains { $0.id == fallback.id }, "the old fallback must not be selectable before the scan")
        store.commitSelection()
        for _ in 0 ..< 60 where activator.activatedItems.isEmpty {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        try expectEqual(activator.activatedItems.map(\.id), [otherWindow.id])
        try expect(activator.reopenedApplicationPIDs.isEmpty)
    }

    @MainActor static func minimizedMergePartialScanReplacesAppFallbackWithConcreteWindow() async throws {
        let (store, catalog, _, _) = makeStore()
        defer { store.cancel() }
        let fallback = makeItem(
            id: SyntheticApplicationID.make(pid: 300, bundleIdentifier: "com.apple.mail", appName: "Mail"),
            pid: 300, appName: "Mail", title: "", canCapturePreview: false, bundleIdentifier: "com.apple.mail"
        )
        let concrete = makeItem(id: 30, pid: 300, appName: "Mail", isMinimized: true,
                                canCapturePreview: false, bundleIdentifier: "com.apple.mail")
        catalog.visibleItems = [makeItem(id: 1, pid: 100, isFrontmostApp: true), makeItem(id: 2, pid: 200)]
        catalog.minimizedItems = [fallback]
        await openSwitcher(store)
        for _ in 0 ..< 60 where !store.items.contains(where: { $0.id == fallback.id }) {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        try expect(store.items.contains { $0.id == fallback.id })
        store.cancel()
        catalog.minimizedItems = [concrete]
        catalog.minimizedSnapshotIsComplete = false
        catalog.minimizedSnapshotDelayNanoseconds = 100_000_000
        store.requestCycle(forward: true)
        for _ in 0 ..< 60 where !store.items.contains(where: { $0.id == concrete.id }) {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        try expectEqual(store.items.filter { $0.pid == fallback.pid }.map(\.id), [concrete.id])
    }

    @MainActor static func minimizedMergeIncompleteSnapshotKeepsRememberedMinimized() async throws {
        let (store, catalog, _, _) = makeStore()
        let frontmost = makeItem(id: 1, pid: 100, isFrontmostApp: true)
        let second = makeItem(id: 2, pid: 200)
        let minimizedID = SyntheticWindowID.make(pid: 300, index: 0, title: "Today")
        let minimized = makeItem(
            id: minimizedID,
            pid: 300,
            appName: "Reminders",
            title: "Today",
            isMinimized: true,
            canCapturePreview: false,
            bundleIdentifier: "com.apple.reminders"
        )
        catalog.visibleItems = [frontmost, second]
        catalog.minimizedItems = [minimized]

        await openSwitcher(store)
        for _ in 0 ..< 60 where !store.items.contains(where: { $0.id == minimizedID }) {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        try expect(store.items.contains(where: { $0.id == minimizedID }))

        store.cancel()
        await runPendingMainTasks()

        catalog.minimizedItems = []
        catalog.minimizedSnapshotIsComplete = false
        catalog.minimizedSnapshotDelayNanoseconds = 120_000_000
        store.requestCycle(forward: true)
        try? await Task.sleep(nanoseconds: 180_000_000)
        await runPendingMainTasks()

        try expect(
            store.items.contains(where: { $0.id == minimizedID }),
            "an incomplete AX scan must not replace the last complete minimized snapshot"
        )
    }

    @MainActor static func minimizedMerge_keepsSyntheticWindowAtMRURank() async throws {
        let userDefaults = makeIsolatedUserDefaults()
        let catalog = MockWindowCatalog()
        let activator = MockWindowActivator()
        let permissions = MockPermissionService()
        let mruTracker = MRUTracker(userDefaults: userDefaults)

        let frontmost = makeItem(
            id: 1,
            pid: 100,
            appName: "Safari",
            title: "Docs",
            isFrontmostApp: true,
            bundleIdentifier: "com.apple.Safari"
        )
        let teamsVisible = makeItem(
            id: 10,
            pid: 81772,
            appName: "Microsoft Teams",
            title: "Daily",
            bundleIdentifier: "com.microsoft.teams2"
        )
        let codex = makeItem(
            id: 2,
            pid: 200,
            appName: "Codex",
            title: "Work",
            bundleIdentifier: "com.openai.codex"
        )
        let claude = makeItem(
            id: 3,
            pid: 300,
            appName: "Claude",
            title: "Notes",
            bundleIdentifier: "com.anthropic.claude"
        )
        mruTracker.rememberSelection(teamsVisible.id, in: [frontmost, teamsVisible, codex, claude])

        let store = SwitcherStore(
            catalog: catalog,
            activator: activator,
            permissionService: permissions,
            userDefaults: userDefaults,
            mruTracker: mruTracker,
            workspaceNotificationCenter: NotificationCenter(),
            initialFrontmostAppPID: frontmost.pid,
            switchBladePID: 999
        )
        let syntheticTeamsID = SyntheticWindowID.make(pid: teamsVisible.pid, index: 0, title: teamsVisible.title)
        let minimizedTeams = makeItem(
            id: syntheticTeamsID,
            pid: teamsVisible.pid,
            appName: teamsVisible.appName,
            title: teamsVisible.title,
            isMinimized: true,
            canCapturePreview: false,
            bundleIdentifier: teamsVisible.bundleIdentifier
        )

        catalog.visibleItems = [frontmost, codex, claude]
        catalog.minimizedItems = [minimizedTeams]

        await openSwitcher(store)
        for _ in 0 ..< 60 where !store.items.contains(where: { $0.id == syntheticTeamsID }) {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 5_000_000)
        }

        try expectEqual(
            store.items.map(\.id),
            [frontmost.id, syntheticTeamsID, codex.id, claude.id],
            "a synthetic minimized row with an existing MRU signature must not append to the tail"
        )
        try expectEqual(
            store.selectedID,
            codex.id,
            "late minimized rows must preserve the already displayed selection"
        )
    }

    @MainActor static func minimizedMerge_redactedTitleShowsAppOnly() async throws {
        let (store, catalog, _, _) = makeStore()
        let frontmost = makeItem(
            id: 1,
            pid: 100,
            appName: "Safari",
            title: "Docs",
            isFrontmostApp: true,
            bundleIdentifier: "com.apple.Safari"
        )
        let syntheticMailID = SyntheticWindowID.make(pid: 200, index: 0, title: "Private Subject")
        let minimizedMail = makeItem(
            id: syntheticMailID,
            pid: 200,
            appName: "Mail",
            title: "Private Subject",
            isMinimized: true,
            canCapturePreview: false,
            isTitleRedacted: true,
            bundleIdentifier: "com.apple.mail"
        )
        catalog.visibleItems = [frontmost]
        catalog.minimizedItems = [minimizedMail]

        await openSwitcher(store)
        for _ in 0 ..< 60 where !store.items.contains(where: { $0.id == syntheticMailID }) {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 5_000_000)
        }

        guard let merged = store.items.first(where: { $0.id == syntheticMailID }) else {
            try expect(false, "redacted minimized window must merge into switcher")
            return
        }
        try expectEqual(merged.title, "Private Subject")
        try expectEqual(merged.displayTitle, "Mail")
        try expectEqual(merged.subtitle, "App")
        try expect(!merged.canCapturePreview)
        try expectNil(merged.preview)
    }

    @MainActor static func minimizedMergeWindowServerIDReplacesTransitioningVisibleRowAndKeepsPreview() async throws {
        let settings = SwitchBladeSettings.shared
        let oldPreviewMode = settings.previewMode
        settings.previewMode = .livePreviews
        defer { settings.previewMode = oldPreviewMode }

        let (store, catalog, _, _) = makeStore(cachedOpenItemsMaxAge: -1)
        let frontmost = makeItem(
            id: 1,
            pid: 100,
            appName: "Safari",
            title: "Docs",
            isFrontmostApp: true,
            bundleIdentifier: "com.apple.Safari"
        )
        let visibleExcel = makeItem(
            id: 4561,
            pid: 67035,
            appName: "Microsoft Excel",
            title: "Book",
            bundleIdentifier: "com.microsoft.Excel"
        )
        let preview = NSImage(size: CGSize(width: 10, height: 10))
        catalog.visibleItems = [frontmost, visibleExcel]
        catalog.previewsToReturn = [visibleExcel.id: preview]
        await store.warmPreviewCache(context: "seed-visible-excel")

        catalog.minimizedItems = [makeItem(
            id: visibleExcel.id,
            pid: visibleExcel.pid,
            appName: visibleExcel.appName,
            title: visibleExcel.title,
            isMinimized: true,
            // Production shape: a concrete minimized row with a shareable
            // matched window. `false` here would mean sharingState 0.
            canCapturePreview: true,
            bundleIdentifier: visibleExcel.bundleIdentifier
        )]
        catalog.previewsToReturn = [:]

        // Model the real transition: CG still exposes the visible row while AX
        // already exposes the same WindowServer ID as minimized.
        await openSwitcher(store)
        for _ in 0 ..< 60 where store.items.first(where: { $0.id == visibleExcel.id })?.isMinimized != true {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 5_000_000)
        }

        let excelRows = store.items.filter { $0.id == visibleExcel.id }
        try expectEqual(excelRows.count, 1)
        try expect(excelRows.first?.isMinimized == true)
        try expect(excelRows.first?.preview === preview)
    }

    @MainActor static func minimizedMergeCapturesShareableWindowServerRow() async throws {
        let settings = SwitchBladeSettings.shared
        let oldPreviewMode = settings.previewMode
        settings.previewMode = .livePreviews
        defer { settings.previewMode = oldPreviewMode }

        let (store, catalog, _, _) = makeStore(cachedOpenItemsMaxAge: -1)
        let frontmost = makeItem(
            id: 1,
            pid: 100,
            isFrontmostApp: true,
            canCapturePreview: false
        )
        let minimizedMail = makeItem(
            id: 4561,
            pid: 200,
            appName: "Mail",
            title: "Inbox",
            isMinimized: true,
            canCapturePreview: true,
            bundleIdentifier: "com.apple.mail"
        )
        let preview = NSImage(size: CGSize(width: 10, height: 10))
        catalog.visibleItems = [frontmost]
        catalog.minimizedItems = [minimizedMail]
        catalog.previewsToReturn = [minimizedMail.id: preview]

        await openSwitcher(store)
        for _ in 0 ..< 60 where store.items.first(where: { $0.id == minimizedMail.id })?.preview !== preview {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 5_000_000)
        }

        try expect(store.items.first(where: { $0.id == minimizedMail.id })?.preview === preview)
        try expect(catalog.allowedOffscreenWindowIDCalls.contains(Set([minimizedMail.id])))
    }

    @MainActor static func minimizedMergeLimitsCaptureBatch() async throws {
        let settings = SwitchBladeSettings.shared
        let oldPreviewMode = settings.previewMode
        settings.previewMode = .livePreviews
        defer { settings.previewMode = oldPreviewMode }

        let (store, catalog, _, _) = makeStore(
            cachedOpenItemsMaxAge: -1,
            deferredPreviewCaptureBudget: 2
        )
        catalog.visibleItems = [makeItem(
            id: 1,
            pid: 100,
            isFrontmostApp: true,
            canCapturePreview: false
        )]
        catalog.minimizedItems = (10 ... 12).map { windowID in
            makeItem(
                id: CGWindowID(windowID),
                pid: pid_t(200 + windowID),
                appName: "Minimized \(windowID)",
                title: "Window \(windowID)",
                isMinimized: true,
                canCapturePreview: true
            )
        }

        await openSwitcher(store)
        for _ in 0 ..< 60 where !catalog.allowedOffscreenWindowIDCalls.contains(where: { !$0.isEmpty }) {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 5_000_000)
        }

        let scheduled = catalog.allowedOffscreenWindowIDCalls.first(where: { !$0.isEmpty })
        try expectEqual(scheduled?.count, 2)
    }

    @MainActor static func appFallbackActivatesApplicationWithoutWindowActions() async throws {
        let (store, catalog, activator, _) = makeStore()
        let frontmost = makeItem(id: 1, pid: 100, isFrontmostApp: true)
        let fallback = makeItem(
            id: SyntheticApplicationID.make(
                pid: 200,
                bundleIdentifier: "com.example.app-only",
                appName: "App Only"
            ),
            pid: 200,
            appName: "App Only",
            title: "",
            canCapturePreview: false,
            bundleIdentifier: "com.example.app-only"
        )
        catalog.visibleItems = [frontmost, fallback]

        await openSwitcher(store)
        store.snap(fallback, to: .left)
        store.close(fallback)
        await runPendingMainTasks()
        try expect(activator.snapCalls.isEmpty)
        try expect(activator.closedItems.isEmpty)

        store.choose(fallback)
        for _ in 0 ..< 60 where activator.reopenedApplicationPIDs.isEmpty {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 5_000_000)
        }

        try expectEqual(activator.reopenedApplicationPIDs, [200])
        try expect(activator.activatedApplicationPIDs.isEmpty)
        try expect(activator.activatedItems.isEmpty)
    }

    @MainActor static func minimizedMergeReplacesMatchingAppFallback() async throws {
        let (store, catalog, _, _) = makeStore()
        let frontmost = makeItem(id: 1, pid: 100, isFrontmostApp: true)
        let fallback = makeItem(
            id: SyntheticApplicationID.make(
                pid: 200,
                bundleIdentifier: "com.example.app",
                appName: "Example"
            ),
            pid: 200,
            appName: "Example",
            title: "",
            canCapturePreview: false,
            bundleIdentifier: "com.example.app"
        )
        let minimized = makeItem(
            id: SyntheticWindowID.make(pid: 200, index: 0, title: "Document"),
            pid: 200,
            appName: "Example",
            title: "Document",
            isMinimized: true,
            canCapturePreview: false,
            bundleIdentifier: "com.example.app"
        )
        catalog.visibleItems = [frontmost, fallback]
        catalog.minimizedItems = [minimized]

        await openSwitcher(store)
        for _ in 0 ..< 60 where !store.items.contains(where: { $0.id == minimized.id }) {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 5_000_000)
        }

        let exampleRows = store.items.filter { $0.pid == 200 }
        try expectEqual(exampleRows.count, 1)
        try expectEqual(exampleRows.first?.id, minimized.id)
        try expect(exampleRows.first?.isMinimized == true)
        try expect(!store.items.contains(where: { $0.id == fallback.id }))
    }

    @MainActor static func minimizedMergeReflowsPanelForVisibleItemCount() async throws {
        let (store, catalog, _, _) = makeStore()
        catalog.visibleItems = (1...12).map { index in
            makeItem(
                id: CGWindowID(index),
                pid: pid_t(100 + index),
                appName: "App \(index)",
                title: "Window \(index)",
                isFrontmostApp: index == 1
            )
        }
        let minimizedID = SyntheticWindowID.make(pid: 500, index: 0, title: "Minimized")
        catalog.minimizedItems = [makeItem(
            id: minimizedID,
            pid: 500,
            appName: "Minimized App",
            title: "Minimized",
            isMinimized: true,
            canCapturePreview: false
        )]
        catalog.minimizedSnapshotDelayNanoseconds = 120_000_000

        var visibleCountChanges: [Int] = []
        store.onVisibleItemCountChanged = { visibleCountChanges.append($0) }

        await openSwitcher(store)
        try expect(store.isVisible)
        try expectEqual(store.items.count, 12)
        try expectEqual(visibleCountChanges, [])

        for _ in 0 ..< 60 where !store.items.contains(where: { $0.id == minimizedID }) {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 5_000_000)
        }

        try expectEqual(store.items.count, 13)
        try expectEqual(
            visibleCountChanges,
            [13],
            "a minimized row merged after show must trigger panel reflow for the new count"
        )
    }

    @MainActor static func minimizedMergeCancellationStopsUnderlyingWork() async throws {
        let (store, catalog, _, _) = makeStore()
        catalog.visibleItems = [makeItem(id: 1, isFrontmostApp: true)]
        catalog.minimizedSnapshotDelayNanoseconds = 200_000_000
        await openSwitcher(store)
        for _ in 0 ..< 50 where catalog.minimizedSnapshotStartCount == 0 {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        try expectGreaterThanOrEqual(catalog.minimizedSnapshotStartCount, 1)

        store.cancel()
        for _ in 0 ..< 50 where catalog.minimizedSnapshotCancellationCount == 0 {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 2_000_000)
        }

        try expectGreaterThanOrEqual(catalog.minimizedSnapshotCancellationCount, 1)
        try expectEqual(catalog.minimizedSnapshotCount, 0)
    }

    @MainActor static func requestCycle_cachedSecondTabMovesSelectionBeforePanelShows() async throws {
        try await cachedSecondTabMovesSelection(snapshotDelay: 0)
    }

    @MainActor static func requestCycle_cachedSecondTabAfterSlowCacheSeed() async throws {
        try await cachedSecondTabMovesSelection(snapshotDelay: 75_000_000)
    }

    @MainActor private static func cachedSecondTabMovesSelection(snapshotDelay: UInt64) async throws {
        let (store, catalog, _, _) = makeStore(initialPanelShowDelayNanoseconds: 120_000_000)
        defer { store.cancel() }
        catalog.visibleSnapshotDelayNanoseconds = snapshotDelay
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2),
            makeItem(id: 3)
        ]
        try await seedOpenItemsCache(store)

        let baselineSnapshots = catalog.visibleSnapshotCount

        store.requestCycle(forward: true)
        try expect(!store.isVisible)
        try expectEqual(store.selectedID, 2)

        store.requestCycle(forward: true)
        try expectEqual(store.selectedID, 3)
        try expect(store.isVisible, "second Tab while panel show is delayed should force the panel visible")
        try expectEqual(catalog.visibleSnapshotCount, baselineSnapshots)

        try? await Task.sleep(nanoseconds: 130_000_000)
        await runPendingMainTasks()

        try expect(store.isVisible)
        try expectEqual(store.selectedID, 3)
    }

    @MainActor static func requestCycle_immediateReopenAfterCommitUsesUpdatedCachedOrder() async throws {
        let (store, catalog, activator, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, pid: 100, isFrontmostApp: true),
            makeItem(id: 2, pid: 200),
            makeItem(id: 3, pid: 300)
        ]

        await openSwitcher(store)
        store.selectedID = 3

        store.commitSelection()
        await runPendingMainTasks()

        try expectEqual(activator.activatedItems.map(\.id), [3])
        try expect(!store.isVisible)

        catalog.visibleItems = catalog.visibleItems.map { $0.withFrontmostState($0.id == 3) }
        let baselineSnapshots = catalog.visibleSnapshotCount
        store.requestCycle(forward: true)
        await runPendingMainTasks()

        try expect(store.isVisible)
        try expectEqual(
            store.items.map(\.id),
            [3, 1, 2],
            "a rapid reopen should not replay the pre-commit cached order and leave the newly selected app at the tail"
        )
        try expectGreaterThan(catalog.visibleSnapshotCount, baselineSnapshots,
                              "a cached reopen still reconciles membership with a post-open scan")
    }

    @MainActor static func requestCycle_reusesInFlightWarmupSnapshot() async throws {
        let (store, catalog, _, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2)
        ]
        catalog.visibleSnapshotDelayNanoseconds = 150_000_000

        store.scheduleOpenItemsCacheWarmup(context: "test warmup")
        // Wait until the warmup's off-main snapshot has actually begun (it bumps
        // the count, then sleeps 150 ms inside snapshotVisibleOnly). A fixed yield
        // count raced the detached task's start under suite load; poll instead so
        // the in-flight task is live when requestCycle below tries to reuse it.
        for _ in 0 ..< 100 where catalog.visibleSnapshotCount == 0 {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 2_000_000)
        }

        try expectEqual(catalog.visibleSnapshotCount, 1)

        store.requestCycle(forward: true)
        for _ in 0..<100 where catalog.visibleSnapshotCount < 2 {
            try await Task.sleep(nanoseconds: 2_000_000)
        }

        try expectEqual(catalog.visibleSnapshotCount, 2,
                        "open must resnapshot: the older warmup may predate a new window")

        for _ in 0 ..< 40 {
            if store.isVisible { break }
            await Task.yield()
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        if !store.isVisible {
            try? await Task.sleep(nanoseconds: 130_000_000)
        }
        await runPendingMainTasks()

        try expect(store.isVisible)
        try expectEqual(store.items.map(\.id), [1, 2])
    }

    @MainActor static func requestCycle_slowSnapshotDoesNotPaySecondPanelDelay() async throws {
        let (store, catalog, _, _) = makeStore(initialPanelShowDelayNanoseconds: 120_000_000)
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2)
        ]
        catalog.visibleSnapshotDelayNanoseconds = 180_000_000

        store.requestCycle(forward: true)

        try? await Task.sleep(nanoseconds: 220_000_000)
        await runPendingMainTasks()

        try expect(
            store.isVisible,
            "panel should appear as soon as the slow snapshot is ready instead of paying the full panel delay again"
        )
        try expectEqual(store.items.map(\.id), [1, 2])
    }

    @MainActor static func requestCycle_usesStaleCachedItemsImmediatelyThenRefreshes() async throws {
        let (store, catalog, _, _) = makeStore(cachedOpenItemsMaxAge: -1)
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2)
        ]
        try await seedOpenItemsCache(store)

        let baselineSnapshots = catalog.visibleSnapshotCount
        catalog.visibleItems = [
            makeItem(id: 3, isFrontmostApp: true),
            makeItem(id: 4)
        ]

        store.requestCycle(forward: true)

        try expect(store.isVisible, "stale cached request should show cached items immediately while the refresh runs")
        try expectEqual(catalog.visibleSnapshotCount, baselineSnapshots)
        try expectEqual(store.items.map(\.id), [1, 2])

        await runPendingMainTasks()

        try expect(store.isVisible)
        try expectEqual(store.items.map(\.id), [3, 4])
        try expectEqual(catalog.visibleSnapshotCount, baselineSnapshots + 1)
    }

    @MainActor static func requestCycle_currentAppMultiWindowCacheUsesFreshSnapshot() async throws {
        let (store, catalog, _, _) = makeStore(initialFrontmostAppPID: 100)
        catalog.visibleItems = [
            makeItem(id: 1, pid: 100, title: "Main", isFrontmostApp: true),
            makeItem(id: 2, pid: 100, title: "Dialog", isFrontmostApp: true),
            makeItem(id: 3, pid: 200, title: "Other")
        ]
        try await seedOpenItemsCache(store)

        let baselineSnapshots = catalog.visibleSnapshotCount
        catalog.visibleItems = [
            makeItem(id: 1, pid: 100, title: "Main", isFrontmostApp: true),
            makeItem(id: 3, pid: 200, title: "Other")
        ]

        store.requestCycle(forward: true)

        try expect(!store.isVisible, "current-app multi-window cache should wait for a fresh snapshot")
        try expectEqual(catalog.visibleSnapshotCount, baselineSnapshots)

        await runPendingMainTasks()

        try expect(store.isVisible)
        try expectEqual(store.items.map(\.id), [1, 3])
        try expectEqual(catalog.visibleSnapshotCount, baselineSnapshots + 1)
    }

    @MainActor static func requestCycle_staleRefreshDoesNotShowVisiblePanelAgain() async throws {
        let (store, catalog, _, _) = makeStore(cachedOpenItemsMaxAge: -1)
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2)
        ]
        try await seedOpenItemsCache(store)

        var onShowCalls = 0
        store.onShow = { onShowCalls += 1 }
        catalog.visibleItems = [
            makeItem(id: 3, isFrontmostApp: true),
            makeItem(id: 4)
        ]

        store.requestCycle(forward: true)

        try expect(store.isVisible)
        try expectEqual(onShowCalls, 1)
        try expectEqual(store.items.map(\.id), [1, 2])

        await runPendingMainTasks()

        try expect(store.isVisible)
        try expectEqual(store.items.map(\.id), [3, 4])
        try expectEqual(
            onShowCalls,
            1,
            "stale-cache refresh should update the visible panel without ordering it front again"
        )
    }

    @MainActor static func requestCycle_staleCachedOpenHealsCacheEvenAfterImmediateCommit() async throws {
        let tracker = MRUTracker(userDefaults: makeIsolatedUserDefaults())
        let (store, catalog, activator, _) = makeStore(
            mruTracker: tracker,
            cachedOpenItemsMaxAge: -1,
            initialPanelShowDelayNanoseconds: 120_000_000
        )
        catalog.visibleItems = [
            makeItem(id: 1, pid: 100, isFrontmostApp: true),
            makeItem(id: 2, pid: 200)
        ]
        try await seedOpenItemsCache(store)

        catalog.visibleItems = [
            makeItem(id: 3, pid: 300, isFrontmostApp: true),
            makeItem(id: 5, pid: 300, isFrontmostApp: true),
            makeItem(id: 4, pid: 400)
        ]
        catalog.visibleSnapshotDelayNanoseconds = 100_000_000

        store.requestCycle(forward: true)

        try expect(store.isSwitching)
        try expect(!store.isVisible, "stale cached request should stay hidden long enough for quick release to commit directly")

        store.commitSelection()
        await runPendingMainTasks()

        try expect(!store.isVisible)
        try expectEqual(activator.activatedItems.map(\.id), [2])

        catalog.visibleSnapshotDelayNanoseconds = 0
        try? await Task.sleep(nanoseconds: 150_000_000)
        await runPendingMainTasks()

        try expectEqual(tracker.recentWindowIDs.first, 2)
        try expect(
            !tracker.recentWindowIDs.contains(3),
            "late stale-cache healing must not rank the old focused app after the switcher has closed"
        )

        store.requestCycle(forward: true)

        try expect(!store.isVisible)
        try? await Task.sleep(nanoseconds: 130_000_000)
        await runPendingMainTasks()

        try expect(store.isVisible)
        try expectEqual(store.items.map(\.id), [3, 5, 4])
    }

    @MainActor static func requestCycle_staleSameAppQuickReleaseWaitsForFreshSnapshot() async throws {
        let (store, catalog, activator, _) = makeStore(
            cachedOpenItemsMaxAge: -1,
            initialPanelShowDelayNanoseconds: 120_000_000
        )
        catalog.visibleItems = [
            makeItem(id: 1, pid: 100, title: "A", isFrontmostApp: true),
            makeItem(id: 2, pid: 100, title: "B", isFrontmostApp: true)
        ]
        try await seedOpenItemsCache(store)

        catalog.visibleItems = [
            makeItem(id: 3, pid: 100, title: "A", isFrontmostApp: true),
            makeItem(id: 4, pid: 100, title: "B", isFrontmostApp: true)
        ]
        catalog.visibleSnapshotDelayNanoseconds = 100_000_000

        store.requestCycle(forward: true)
        store.commitSelection()
        await runPendingMainTasks()

        try expect(
            activator.activatedItems.isEmpty,
            "same-app stale quick release must not activate the old cached window before the fresh snapshot returns"
        )

        catalog.visibleSnapshotDelayNanoseconds = 0
        try? await Task.sleep(nanoseconds: 150_000_000)
        await runPendingMainTasks()

        try expect(!store.isVisible)
        try expectEqual(activator.activatedItems.map(\.id), [4])
    }

    @MainActor static func freshOpenUsesMRUBeforeEmptyMerge() async throws {
        let tracker = MRUTracker(userDefaults: makeIsolatedUserDefaults())
        let (store, catalog, _, _) = makeStore(mruTracker: tracker, initialFrontmostAppPID: 100)
        defer { store.cancel() }
        catalog.visibleItems = (1...12).map { id in
            makeItem(id: UInt32(id), pid: id <= 2 ? 100 : pid_t(id * 100),
                     title: "Window \(id)", isFrontmostApp: id <= 2)
        }
        try await seedOpenItemsCache(store)
        tracker.trackFocusedWindowActivation(catalog.visibleItems[11])
        catalog.minimizedSnapshotDelayNanoseconds = 150_000_000
        var firstPaint: [UInt32] = []
        var firstSelection: UInt32?
        store.onShow = { firstPaint = store.items.map(\.id); firstSelection = store.selectedID }
        await openSwitcher(store)
        try? await Task.sleep(nanoseconds: 200_000_000)
        try expectEqual(Array(firstPaint.prefix(2)), [1, 12], "fresh MRU must win before first paint")
        try expectEqual(store.items.map(\.id), firstPaint, "empty merge must not reorder existing rows")
        try expectEqual(store.selectedID, firstSelection)
    }

    private static func spaceApp(_ pid: pid_t) -> WindowItem {
        let name = "App-\(pid)"
        return makeItem(id: SyntheticApplicationID.make(pid: pid, bundleIdentifier: nil, appName: name),
                        pid: pid, appName: name, title: "", canCapturePreview: false)
    }

    @MainActor static func transitionReleaseUsesOtherSpace() async throws {
        let (store, catalog, activator, _) = makeStore()
        defer { store.cancel() }
        catalog.visibleItems = [makeItem(id: 1, pid: 100), makeItem(id: 2, pid: 200)]
        await openSwitcher(store)
        catalog.visibleItems = [makeItem(id: 3, pid: 300, isFrontmostApp: true)]
        catalog.offSpaceCandidates = true
        catalog.openingFallbacks = [spaceApp(100)]
        let transition = Task { await store.handleActiveSpaceChange() }
        for _ in 0..<50 where store.isVisible { try await Task.sleep(nanoseconds: 2_000_000) }
        store.commitSelection()
        await transition.value
        for _ in 0..<100 where activator.reopenedApplicationPIDs.isEmpty {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        try expectEqual(activator.reopenedApplicationPIDs, [100])
        try expect(activator.activatedItems.isEmpty)
    }

    @MainActor static func cachedReopenRevalidatesFallback() async throws {
        let tracker = MRUTracker(userDefaults: makeIsolatedUserDefaults())
        let (store, catalog, _, _) = makeStore(mruTracker: tracker)
        defer { store.cancel() }
        let previous = spaceApp(900)
        catalog.visibleItems = [makeItem(id: 1, pid: 100, isFrontmostApp: true), makeItem(id: 2, pid: 200)]
        tracker.trackFocusedWindowActivation(previous)
        await openSwitcher(store)
        store.cancel()
        catalog.offSpaceCandidates = true
        catalog.openingFallbacks = [previous]
        catalog.minimizedItems = [previous]
        catalog.minimizedSnapshotDelayNanoseconds = 200_000_000
        await openSwitcher(store)
        try expectEqual(store.items.map(\.id), [1, previous.id, 2])
        try expectEqual(store.selectedID, previous.id)
        store.cancel()
        catalog.openingFallbacks = []
        catalog.minimizedItems = []
        await openSwitcher(store)
        try expectEqual(store.items.map(\.id), [1, 2])
        try expectEqual(store.selectedID, 2)
    }

    @MainActor static func lateFallbackSelectsSecond() async throws {
        for count in [1, 3] {
            let tracker = MRUTracker(userDefaults: makeIsolatedUserDefaults())
            let (store, catalog, _, _) = makeStore(mruTracker: tracker)
            defer { store.cancel() }
            let previous = spaceApp(900)
            catalog.visibleItems = (1...count).map {
                makeItem(id: UInt32($0), pid: pid_t(100 * $0), isFrontmostApp: $0 == 1)
            }
            tracker.trackFocusedWindowActivation(previous)
            catalog.minimizedItems = [previous]
            catalog.minimizedSnapshotDelayNanoseconds = 60_000_000
            await openSwitcher(store)
            for _ in 0..<100 where store.items.count == count {
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            try expectEqual(store.items.dropFirst().first?.id, previous.id)
            try expectEqual(store.selectedID, previous.id, "default follows row two for \(count) original rows")
        }
    }

    @MainActor static func explicitChoiceSurvivesLateFallback() async throws {
        let tracker = MRUTracker(userDefaults: makeIsolatedUserDefaults())
        let (store, catalog, _, _) = makeStore(mruTracker: tracker)
        defer { store.cancel() }
        let previous = spaceApp(900)
        catalog.visibleItems = [makeItem(id: 1, pid: 100, isFrontmostApp: true), makeItem(id: 2, pid: 200)]
        tracker.trackFocusedWindowActivation(previous)
        catalog.minimizedItems = [previous]
        catalog.minimizedSnapshotDelayNanoseconds = 150_000_000
        await openSwitcher(store)
        store.cycle(forward: true)
        store.cycle(forward: false)
        for _ in 0..<100 where store.items.count < 3 { try await Task.sleep(nanoseconds: 5_000_000) }
        try expectEqual(store.items.count, 3)
        try expectEqual(store.selectedID, 2)
    }

    @MainActor static func quickReleaseAndReverseUseVerifiedRows() async throws {
        for forward in [true, false] {
            let (store, catalog, activator, _) = makeStore(initialPanelShowDelayNanoseconds: 300_000_000)
            defer { store.cancel() }
            catalog.visibleItems = [makeItem(id: 1, pid: 100, isFrontmostApp: true)]
            let others = [spaceApp(200), spaceApp(300)]
            catalog.offSpaceCandidates = true
            catalog.openingFallbacks = others
            catalog.minimizedItems = others
            store.requestCycle(forward: forward)
            store.commitSelection()
            for _ in 0..<100 where activator.reopenedApplicationPIDs.isEmpty && activator.activatedItems.isEmpty {
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            try expectEqual(activator.reopenedApplicationPIDs, [forward ? 200 : 300])
            try expect(activator.activatedItems.isEmpty)
            try expect(!store.isVisible)
        }
    }

    @MainActor static func minimizedMergePreservesVisibleOrderAndSelection() async throws {
        let tracker = MRUTracker(userDefaults: makeIsolatedUserDefaults())
        let (store, catalog, _, _) = makeStore(mruTracker: tracker)
        defer { store.cancel() }
        catalog.visibleItems = (1...12).map {
            makeItem(id: UInt32($0), pid: pid_t($0 * 100), title: "Window \($0)", isFrontmostApp: $0 == 1)
        }
        let minimized = makeItem(id: 50, pid: 5000, title: "Minimized", isMinimized: true)
        tracker.trackFocusedWindowActivation(minimized)
        catalog.minimizedItems = [minimized]
        catalog.minimizedSnapshotDelayNanoseconds = 200_000_000
        await openSwitcher(store)
        let displayedIDs = store.items.map(\.id)
        let selection = store.selectedID
        store.cycle(forward: true)
        store.cycle(forward: false) // Explicitly return to the default row.
        tracker.trackFocusedWindowActivation(catalog.visibleItems[11])
        // Wait for the delayed minimized merge itself, not a fixed interval:
        // under load 240 ms after a 200 ms snapshot delay was not enough.
        for _ in 0..<300 where !store.items.contains(where: { $0.id == 50 }) {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try expect(store.items.contains { $0.id == 50 }, "the minimized merge completed")
        try expectEqual(store.items.filter { $0.id != 50 }.map(\.id), displayedIDs)
        try expectEqual(store.selectedID, selection, "late additions must not retarget the user's selection")
    }

    // MARK: ordering

    @MainActor static func ordering_frontmost() async throws {
        let (store, catalog, _, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, appName: "Other"),
            makeItem(id: 2, appName: "Front", isFrontmostApp: true),
            makeItem(id: 3, appName: "Another")
        ]
        await openSwitcher(store)
        try expectEqual(store.items.first?.id, 2)
    }

    @MainActor static func ordering_recent() async throws {
        let (store, catalog, activator, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, pid: 1, isFrontmostApp: true),
            makeItem(id: 2, pid: 2),
            makeItem(id: 3, pid: 3)
        ]
        await openSwitcher(store)
        store.selectedID = 3
        store.commitSelection()
        await runPendingMainTasks()
        try expectEqual(activator.activatedItems.last?.id, 3)

        catalog.visibleItems = [
            makeItem(id: 1, pid: 1, isFrontmostApp: true),
            makeItem(id: 2, pid: 2),
            makeItem(id: 3, pid: 3)
        ]
        // Selection succeeded in app 3. Model the external activation that
        // makes app 1 frontmost again, matching the next catalog snapshot.
        store.handleAppActivation(pid: 1)
        await openSwitcher(store)
        try expectEqual(store.items.map(\.id), [1, 3, 2])
    }

    @MainActor static func ordering_alphabeticalKeepsFrontmostFirst() async throws {
        let settings = SwitchBladeSettings.shared
        let oldSortOrder = settings.sortOrder
        settings.sortOrder = .alphabetical
        defer { settings.sortOrder = oldSortOrder }

        let (store, catalog, _, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, appName: "Front", title: "Zulu", isFrontmostApp: true),
            makeItem(id: 2, appName: "Beta", title: "Charlie"),
            makeItem(id: 3, appName: "Alpha", title: "Bravo"),
            makeItem(id: 4, appName: "Gamma", title: "Alpha")
        ]

        await openSwitcher(store)

        try expectEqual(store.items.map(\.id), [1, 4, 3, 2])
    }

    @MainActor static func ordering_appGroupedKeepsFrontmostFirst() async throws {
        let settings = SwitchBladeSettings.shared
        let oldSortOrder = settings.sortOrder
        settings.sortOrder = .appGrouped
        defer { settings.sortOrder = oldSortOrder }

        let (store, catalog, _, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, appName: "Front", title: "Zulu", isFrontmostApp: true),
            makeItem(id: 2, appName: "Beta", title: "Window B"),
            makeItem(id: 3, appName: "Alpha", title: "Window C"),
            makeItem(id: 4, appName: "Alpha", title: "Window A")
        ]

        await openSwitcher(store)

        try expectEqual(store.items.map(\.id), [1, 4, 3, 2])
    }

    // MARK: preview modes

    @MainActor static func previewMode_iconsOnlySkipsCaptures() async throws {
        let settings = SwitchBladeSettings.shared
        let oldPreviewMode = settings.previewMode
        settings.previewMode = .iconsOnly
        defer { settings.previewMode = oldPreviewMode }

        let (store, catalog, _, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2),
            makeItem(id: 3)
        ]

        await openSwitcher(store)
        await runPendingMainTasks()

        try expect(store.isVisible)
        try expectEqual(catalog.captureCallCount, 0)
        try expect(store.items.allSatisfy { $0.preview == nil })
    }

    @MainActor static func previewCapture_skipsUncapturableItems() async throws {
        let settings = SwitchBladeSettings.shared
        let oldPreviewMode = settings.previewMode
        settings.previewMode = .livePreviews
        defer { settings.previewMode = oldPreviewMode }

        let (store, catalog, _, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2, canCapturePreview: false),
            makeItem(id: 3)
        ]

        await openSwitcher(store)
        await runPendingMainTasks()

        let capturedIDs = catalog.captureWindowIDCalls.flatMap { $0 }
        try expectEqual(Set(capturedIDs), Set<CGWindowID>([1, 3]))
        try expect(!capturedIDs.contains(2), "uncapturable item should not be requested")
    }

    @MainActor static func previewCaptureRejectsUniformBlackFrame() async throws {
        let settings = SwitchBladeSettings.shared
        let oldPreviewMode = settings.previewMode
        settings.previewMode = .livePreviews
        defer { settings.previewMode = oldPreviewMode }

        let black = NSImage(size: NSSize(width: 16, height: 16))
        black.lockFocus()
        NSColor.black.setFill()
        NSRect(x: 0, y: 0, width: 16, height: 16).fill()
        black.unlockFocus()

        let (store, catalog, _, _) = makeStore()
        catalog.visibleItems = [makeItem(id: 1, isFrontmostApp: true)]
        catalog.previewsToReturn = [1: black]

        await openSwitcher(store)
        await runPendingMainTasks(20)

        try expectGreaterThan(catalog.captureCallCount, 0)
        try expectNil(store.items.first?.preview)
    }

    @MainActor static func previewModeIconsOnlyDropsCachedPreviews() async throws {
        let settings = SwitchBladeSettings.shared
        let oldPreviewMode = settings.previewMode
        settings.previewMode = .livePreviews
        defer { settings.previewMode = oldPreviewMode }

        let preview = NSImage(size: CGSize(width: 10, height: 10))
        let (store, catalog, _, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2)
        ]
        catalog.previewsToReturn = [1: preview, 2: preview]
        await store.warmPreviewCache(context: "seed-live-preview")
        try expect(store.items.contains(where: { $0.preview != nil }))

        settings.previewMode = .iconsOnly
        await openSwitcher(store)
        await runPendingMainTasks()

        try expect(store.items.allSatisfy { $0.preview == nil })
    }

    @MainActor static func filterSettingChangeInvalidatesCachedWindowList() async throws {
        let settings = SwitchBladeSettings.shared
        let oldHiddenAppsText = settings.hiddenAppsText
        settings.hiddenAppsText = ""
        defer { settings.hiddenAppsText = oldHiddenAppsText }

        let (store, catalog, _, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, appName: "Front", isFrontmostApp: true),
            makeItem(id: 2, appName: "Slack")
        ]
        try await seedOpenItemsCache(store)
        let baselineSnapshots = catalog.visibleSnapshotCount

        settings.hiddenAppsText = "=Slack"
        catalog.visibleItems = [makeItem(id: 1, appName: "Front", isFrontmostApp: true)]
        await openSwitcher(store)

        try expectGreaterThan(catalog.visibleSnapshotCount, baselineSnapshots)
        try expectEqual(store.items.map(\.id), [1])
    }

    @MainActor static func filterSettingChangeRejectsInFlightWarmupSnapshot() async throws {
        let settings = SwitchBladeSettings.shared
        let oldHiddenAppsText = settings.hiddenAppsText
        settings.hiddenAppsText = ""
        defer { settings.hiddenAppsText = oldHiddenAppsText }

        let (store, catalog, _, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, appName: "Front", isFrontmostApp: true),
            makeItem(id: 2, appName: "Slack")
        ]
        catalog.visibleSnapshotDelayNanoseconds = 120_000_000
        store.scheduleOpenItemsCacheWarmup(context: "pre-filter")
        for _ in 0 ..< 50 where catalog.visibleSnapshotCount == 0 {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        try expectEqual(catalog.visibleSnapshotCount, 1)

        settings.hiddenAppsText = "=Slack"
        catalog.visibleItems = [makeItem(id: 1, appName: "Front", isFrontmostApp: true)]
        await openSwitcher(store)
        try? await Task.sleep(nanoseconds: 140_000_000)
        await runPendingMainTasks()

        try expectGreaterThanOrEqual(catalog.visibleSnapshotCount, 2)
        try expectEqual(store.items.map(\.id), [1])
    }

    @MainActor static func previewCaptureSlowPriorityDoesNotDelayOtherWindows() async throws {
        let settings = SwitchBladeSettings.shared
        let oldPreviewMode = settings.previewMode
        settings.previewMode = .livePreviews
        defer { settings.previewMode = oldPreviewMode }
        let (store, catalog, _, _) = makeStore()
        let (priorityGate, releasePriority) = AsyncStream<Void>.makeStream()
        defer {
            releasePriority.finish()
            store.cancel()
        }
        let priorityStarted = LockedValue(false)
        catalog.beforeCapturePreviews = { ids in
            guard ids.contains(2) else { return }
            priorityStarted.value = true
            for await _ in priorityGate { break }
        }
        catalog.visibleItems = [makeItem(id: 1, pid: 100, isFrontmostApp: true),
                                makeItem(id: 2, pid: 200), makeItem(id: 3, pid: 300)]
        let preview = NSImage(size: CGSize(width: 8, height: 8))
        catalog.previewsToReturn = [2: preview, 3: preview]

        await openSwitcher(store)
        for _ in 0 ..< 60 where !store.items.contains(where: { $0.id == 3 && $0.preview === preview }) {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        try expect(priorityStarted.value)
        try expectNil(store.items.first(where: { $0.id == 2 })?.preview)
        try expect(store.items.contains { $0.id == 3 && $0.preview === preview },
                   "the other preview should be applied before the priority capture completes")
    }

    @MainActor static func previewCapture_limitsDeferredBatch() async throws {
        let settings = SwitchBladeSettings.shared
        let oldPreviewMode = settings.previewMode
        settings.previewMode = .livePreviews
        defer { settings.previewMode = oldPreviewMode }

        let (store, catalog, _, _) = makeStore(deferredPreviewCaptureBudget: 3)
        let image = NSImage(size: CGSize(width: 8, height: 8))
        catalog.visibleItems = (1...16).map { index in
            makeItem(id: CGWindowID(index), title: "Window \(index)", isFrontmostApp: index == 1)
        }
        catalog.previewsToReturn = Dictionary(uniqueKeysWithValues: (1...10).map { (CGWindowID($0), image) })

        await openSwitcher(store)
        await runPendingMainTasks(20)

        try expectEqual(catalog.captureWindowIDCalls.count, 3)
        try expectEqual(Set(catalog.captureWindowIDCalls.prefix(2)), Set([
            [CGWindowID(2), CGWindowID(1)], (3...10).map(CGWindowID.init)
        ]))
        try expectEqual(catalog.captureWindowIDCalls[2], [CGWindowID(11), CGWindowID(12), CGWindowID(13)])
    }

    @MainActor static func previewCapture_skipsCachedDeferredItems() async throws {
        let settings = SwitchBladeSettings.shared
        let oldPreviewMode = settings.previewMode
        settings.previewMode = .livePreviews
        defer { settings.previewMode = oldPreviewMode }

        let image = NSImage(size: CGSize(width: 8, height: 8))
        let (store, catalog, _, _) = makeStore(deferredPreviewCaptureBudget: 4)
        catalog.visibleItems = [
            makeItem(id: 11, title: "Window 11", isFrontmostApp: true),
            makeItem(id: 12, title: "Window 12")
        ]
        catalog.previewsToReturn = [11: image, 12: image]

        await store.warmPreviewCache(context: "test")
        catalog.previewsToReturn = Dictionary(uniqueKeysWithValues: (1...10).map { (CGWindowID($0), image) })
        catalog.visibleItems = (1...14).map { index in
            makeItem(id: CGWindowID(index), title: "Window \(index)", isFrontmostApp: index == 1)
        }
        // The window list changed after the warm pass; an app activation marks the
        // cache for resnapshot so the open re-reads fresh instead of replaying the
        // warmed [11, 12] list — while still reusing their warmed previews.
        store.handleAppActivation(pid: 1)
        await openSwitcher(store)
        await runPendingMainTasks(20)

        try expectEqual(catalog.captureWindowIDCalls.count, 4)
        try expectEqual(catalog.captureWindowIDCalls[0], [CGWindowID(11), CGWindowID(12)])
        try expectEqual(Set(catalog.captureWindowIDCalls.dropFirst().prefix(2)), Set([
            [CGWindowID(2), CGWindowID(1)], (3...10).map(CGWindowID.init)
        ]))
        try expectEqual(catalog.captureWindowIDCalls[3], [CGWindowID(13), CGWindowID(14)])
    }

    @MainActor static func offSpaceSiblingStaysSelectable() async throws {
        let settings = SwitchBladeSettings.shared
        let oldMode = settings.previewMode
        settings.previewMode = .livePreviews
        defer { settings.previewMode = oldMode }
        let (store, catalog, activator, _) = makeStore()
        defer { store.cancel() }
        let meeting = makeItem(id: 20, pid: 100, isFrontmostApp: true)
        var remote = makeItem(id: 11, pid: 100, canCapturePreview: false)
        remote.retainedPreviewKey = .init(windowID: 11, ownerPID: 100, sourceSize: remote.bounds.size)
        catalog.visibleItems = [meeting, remote]
        let image = NSImage(size: NSSize(width: 10, height: 10))
        catalog.previewsToReturn = [11: image]
        await store.warmPreviewCache(context: "launch", limit: nil)
        await openSwitcher(store)
        try expectEqual(Set(store.items.map(\.id)), [11, 20])
        try expect(store.items.first(where: { $0.id == 11 })?.preview === image)
        store.choose(remote)
        for _ in 0..<100 where activator.activatedItems.isEmpty {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        try expectEqual(activator.activatedItems.map(\.windowID), [11])
        try expect(activator.reopenedApplicationPIDs.isEmpty)
        try expect(activator.activatedItems.first?.isOffSpaceSibling == true)
    }

    @MainActor static func launchWarmsVerifiedOffSpacePreview() async throws {
        let settings = SwitchBladeSettings.shared
        let oldMode = settings.previewMode
        settings.previewMode = .livePreviews
        defer { settings.previewMode = oldMode }
        let (store, catalog, _, _) = makeStore()
        defer { store.cancel() }
        var remote = spaceApp(200)
        remote.retainedPreviewKey = .init(windowID: 22, ownerPID: 201, sourceSize: CGSize(width: 1200, height: 900))
        catalog.visibleItems = [makeItem(id: 1, pid: 100, isFrontmostApp: true)]
        catalog.offSpaceCandidates = true
        catalog.openingFallbacks = [remote, spaceApp(300)]
        catalog.minimizedItems = catalog.openingFallbacks
        catalog.minimizedSnapshotDelayNanoseconds = 200_000_000
        let image = NSImage(size: NSSize(width: 10, height: 10))
        catalog.previewsToReturn = [22: image]
        await store.warmPreviewCache(context: "launch", limit: nil)
        try expectEqual(catalog.allowedOffscreenWindowIDCalls.filter { !$0.isEmpty }, [Set([22])])
        try expect(!catalog.captureWindowIDCalls.flatMap { $0 }.contains(remote.windowID))
        await openSwitcher(store)
        try expect(store.items.first(where: { $0.pid == 200 })?.preview === image)
        try expectNil(store.items.first(where: { $0.pid == 300 })?.preview)
    }

    @MainActor static func warmPreviewCache_populatesFirstOpen() async throws {
        let settings = SwitchBladeSettings.shared
        let oldPreviewMode = settings.previewMode
        settings.previewMode = .livePreviews
        defer { settings.previewMode = oldPreviewMode }

        let preview = NSImage(size: CGSize(width: 10, height: 10))
        let (store, catalog, _, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2)
        ]
        catalog.previewsToReturn = [1: preview]

        await store.warmPreviewCache(context: "test")
        // The warm pass populated the cache, so requestCycle takes the cached
        // path synchronously: items hydrate from the cache (no new capture yet —
        // the preview pass is deferred until the panel shows).
        store.requestCycle(forward: true)

        try expectEqual(catalog.captureCallCount, 1)
        try expect(store.items.first(where: { $0.id == 1 })?.preview === preview)
    }

    @MainActor static func warmPreviewCache_primesHiddenDisplayItems() async throws {
        let settings = SwitchBladeSettings.shared
        let oldPreviewMode = settings.previewMode
        settings.previewMode = .livePreviews
        defer { settings.previewMode = oldPreviewMode }

        let preview = NSImage(size: CGSize(width: 10, height: 10))
        let (store, catalog, _, _) = makeStore()
        var preparedCounts: [Int] = []
        store.onPreparePanel = { preparedCounts.append($0) }
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2)
        ]
        catalog.previewsToReturn = [1: preview]

        await store.warmPreviewCache(context: "test")

        try expect(!store.isVisible)
        try expect(!store.isSwitching)
        try expectEqual(store.items.map(\.id), [1, 2])
        try expectEqual(store.selectedID, 2)
        try expect(store.items.first(where: { $0.id == 1 })?.preview === preview)
        try expectEqual(preparedCounts, [2, 2])
    }

    @MainActor static func warmPreviewCache_limitsBackgroundCaptureBatch() async throws {
        let settings = SwitchBladeSettings.shared
        let oldPreviewMode = settings.previewMode
        settings.previewMode = .livePreviews
        defer { settings.previewMode = oldPreviewMode }

        let image = NSImage(size: CGSize(width: 8, height: 8))
        let (store, catalog, _, _) = makeStore()
        catalog.visibleItems = (1...8).map { index in
            makeItem(id: CGWindowID(index), title: "Window \(index)", isFrontmostApp: index == 1)
        }
        catalog.previewsToReturn = Dictionary(uniqueKeysWithValues: (1...8).map { (CGWindowID($0), image) })

        await store.warmPreviewCache(context: "test")

        try expectEqual(catalog.captureCallCount, 1)
        try expectEqual(catalog.lastCaptureWindowIDs, [1, 2, 3, 4].map(CGWindowID.init))
    }

    @MainActor static func warmPreviewCache_iconsOnlySkipsCaptures() async throws {
        let settings = SwitchBladeSettings.shared
        let oldPreviewMode = settings.previewMode
        settings.previewMode = .iconsOnly
        defer { settings.previewMode = oldPreviewMode }

        let (store, catalog, _, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2)
        ]

        await store.warmPreviewCache(context: "test")

        try expectEqual(catalog.captureCallCount, 0)
    }

    // MARK: handleKeyDown

    @MainActor static func handleKeyDown_notVisible() async throws {
        let (store, _, _, _) = makeStore()
        try expect(store.handleKeyDown(makeKeyDownEvent(keyCode: kVK_Tab)) == false)
    }

    @MainActor static func handleKeyDown_tabForward() async throws {
        let (store, catalog, _, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2),
            makeItem(id: 3)
        ]
        await openSwitcher(store)
        let handled = store.handleKeyDown(makeKeyDownEvent(keyCode: kVK_Tab))
        try expect(handled)
        try expectEqual(store.selectedID, 3)
    }

    @MainActor static func handleKeyDown_shiftTabBackward() async throws {
        let (store, catalog, _, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2),
            makeItem(id: 3)
        ]
        await openSwitcher(store)
        let handled = store.handleKeyDown(makeKeyDownEvent(keyCode: kVK_Tab, modifiers: .shift))
        try expect(handled)
        try expectEqual(store.selectedID, 1)
    }

    @MainActor static func handleKeyDown_arrows() async throws {
        let (store, catalog, _, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2),
            makeItem(id: 3),
            makeItem(id: 4),
            makeItem(id: 5),
            makeItem(id: 6)
        ]
        await openSwitcher(store)
        store.updatePanelColumnCount(3)
        _ = store.handleKeyDown(makeKeyDownEvent(keyCode: kVK_RightArrow))
        try expectEqual(store.selectedID, 3)
        _ = store.handleKeyDown(makeKeyDownEvent(keyCode: kVK_LeftArrow))
        try expectEqual(store.selectedID, 2)
        _ = store.handleKeyDown(makeKeyDownEvent(keyCode: kVK_DownArrow))
        try expectEqual(store.selectedID, 5)
        _ = store.handleKeyDown(makeKeyDownEvent(keyCode: kVK_UpArrow))
        try expectEqual(store.selectedID, 2)
    }

    @MainActor static func handleKeyDown_returnCommits() async throws {
        let (store, catalog, activator, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2),
            makeItem(id: 3)
        ]
        await openSwitcher(store)
        let handled = store.handleKeyDown(makeKeyDownEvent(keyCode: kVK_Return))
        try expect(handled)
        await runPendingMainTasks()
        try expect(!store.isVisible)
        try expectEqual(activator.activatedItems.last?.id, 2)
    }

    @MainActor static func handleKeyDown_escape() async throws {
        let (store, catalog, activator, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2)
        ]
        await openSwitcher(store)
        let handled = store.handleKeyDown(makeKeyDownEvent(keyCode: kVK_Escape))
        try expect(handled)
        try expect(!store.isVisible)
        try expect(activator.activatedItems.isEmpty)
    }

    @MainActor static func handleKeyDown_unknown() async throws {
        let (store, catalog, _, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2)
        ]
        await openSwitcher(store)
        try expect(store.handleKeyDown(makeKeyDownEvent(keyCode: 0)) == false)
    }

    @MainActor static func handleKeyDown_home() async throws {
        let (store, catalog, _, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2),
            makeItem(id: 3)
        ]
        await openSwitcher(store)              // selected = 2
        let handled = store.handleKeyDown(makeKeyDownEvent(keyCode: kVK_Home))
        try expect(handled)
        try expectEqual(store.selectedID, store.items.first?.id)
    }

    @MainActor static func handleKeyDown_end() async throws {
        let (store, catalog, _, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2),
            makeItem(id: 3)
        ]
        await openSwitcher(store)              // selected = 2
        let handled = store.handleKeyDown(makeKeyDownEvent(keyCode: kVK_End))
        try expect(handled)
        try expectEqual(store.selectedID, store.items.last?.id)
    }

    @MainActor static func handleKeyDown_cmdQ() async throws {
        let (store, catalog, activator, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2, pid: 200)
        ]
        await openSwitcher(store)
        store.selectedID = 2

        let handled = store.handleKeyDown(makeKeyDownEvent(keyCode: kVK_ANSI_Q, modifiers: .command))
        try expect(handled)
        await runPendingMainTasks()
        try expectEqual(activator.quitItems.map(\.id), [2])
        try expect(!store.isVisible)
    }

    @MainActor static func handleKeyDown_cmdH() async throws {
        let (store, catalog, activator, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2, pid: 200)
        ]
        await openSwitcher(store)
        store.selectedID = 2

        let handled = store.handleKeyDown(makeKeyDownEvent(keyCode: kVK_ANSI_H, modifiers: .command))
        try expect(handled)
        await runPendingMainTasks()
        try expectEqual(activator.hiddenItems.map(\.id), [2])
        try expect(!store.isVisible)
    }

    @MainActor static func handleKeyDown_cmdComma() async throws {
        let (store, catalog, _, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2)
        ]
        var openSettingsCalls = 0
        store.onOpenSettings = { openSettingsCalls += 1 }
        await openSwitcher(store)

        let handled = store.handleKeyDown(makeKeyDownEvent(keyCode: kVK_ANSI_Comma, modifiers: .command))

        try expect(handled)
        try expect(!store.isVisible)
        try expectEqual(openSettingsCalls, 1)
    }

    @MainActor static func permissionRecoveryOpensRelevantCapability() async throws {
        let settings = SwitchBladeSettings.shared
        let oldPreviewMode = settings.previewMode
        defer { settings.previewMode = oldPreviewMode }

        settings.previewMode = .livePreviews
        let permissions = MockPermissionService()
        permissions.state = PermissionState(hasAccessibility: true, hasScreenRecording: false)
        let (store, _, _, _) = makeStore(permissions: permissions)
        var opened: [PermissionKind] = []
        store.onOpenPermissionSettings = { opened.append($0) }

        store.openPrimaryPermissionSettings()
        try expectEqual(opened, [.screenRecording])

        settings.previewMode = .iconsOnly
        store.openPrimaryPermissionSettings()
        try expectEqual(opened, [.screenRecording], "icons-only mode must not request Screen Recording")
    }

    @MainActor static func handleKeyDown_optionArrowSnaps() async throws {
        let (store, catalog, activator, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2),
            makeItem(id: 3)
        ]
        await openSwitcher(store)

        let handled = store.handleKeyDown(makeKeyDownEvent(keyCode: kVK_LeftArrow, modifiers: .option))

        try expect(handled)
        await runPendingMainTasks()
        try expect(!store.isVisible)
        try expectEqual(activator.snapCalls, [.init(id: 2, edge: .left)])
    }

    @MainActor static func handleKeyDown_companionModifiersRejected() async throws {
        let settings = SwitchBladeSettings.shared
        let oldModifier = settings.modifier
        settings.modifier = .command
        defer { settings.modifier = oldModifier }

        let (store, catalog, activator, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2, pid: 200)
        ]
        await openSwitcher(store)
        store.selectedID = 2

        let handled = store.handleKeyDown(
            makeKeyDownEvent(keyCode: kVK_ANSI_Q, modifiers: [.command, .shift])
        )

        try expect(!handled)
        try expect(activator.quitItems.isEmpty)
        try expect(store.isVisible)
        try expect(
            SwitcherStore.panelShortcutMatches(
                flags: [.command, .option],
                required: .option,
                switcherModifier: .command
            )
        )
        try expect(
            !SwitcherStore.panelShortcutMatches(
                flags: [.command, .option, .shift],
                required: .option,
                switcherModifier: .command
            )
        )
    }

    @MainActor static func handleKeyDownVoiceOverChordsPassThroughForEveryModifier() async throws {
        let settings = SwitchBladeSettings.shared
        let oldModifier = settings.modifier
        defer { settings.modifier = oldModifier }

        for modifier in SBModifier.allCases {
            settings.modifier = modifier
            let (store, catalog, activator, _) = makeStore()
            catalog.visibleItems = [
                makeItem(id: 1, isFrontmostApp: true),
                makeItem(id: 2, pid: 200),
                makeItem(id: 3)
            ]
            await openSwitcher(store)
            let selectedBefore = store.selectedID
            let voiceOverFlags: NSEvent.ModifierFlags = [.control, .option]

            for keyCode in [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow, kVK_Space, kVK_Tab] {
                let handled = store.handleKeyDown(
                    makeKeyDownEvent(keyCode: keyCode, modifiers: voiceOverFlags)
                )
                try expect(!handled, "VoiceOver chord was consumed with switcher modifier \(modifier)")
                try expectEqual(store.selectedID, selectedBefore)
                try expect(store.isVisible)
            }
            try expect(activator.snapCalls.isEmpty)
            try expect(activator.activatedItems.isEmpty)
        }
    }

    @MainActor static func controlModifierUsesShiftForSnapWithoutStealingVoiceOver() async throws {
        let settings = SwitchBladeSettings.shared
        let oldModifier = settings.modifier
        defer { settings.modifier = oldModifier }
        settings.modifier = .control

        let (store, catalog, activator, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2, pid: 200)
        ]
        await openSwitcher(store)

        let voiceOverHandled = store.handleKeyDown(
            makeKeyDownEvent(keyCode: kVK_LeftArrow, modifiers: [.control, .option])
        )
        try expect(!voiceOverHandled)
        try expect(activator.snapCalls.isEmpty)

        let snapHandled = store.handleKeyDown(
            makeKeyDownEvent(keyCode: kVK_LeftArrow, modifiers: [.control, .shift])
        )
        try expect(snapHandled)
        await runPendingMainTasks()
        try expectEqual(activator.snapCalls, [.init(id: 2, edge: .left)])
    }

    @MainActor static func gridNavigationMatchesRenderedColumns() throws {
        try expectEqual(
            SwitcherStore.gridNavigationIndex(from: 1, itemCount: 8, columns: 4, direction: .down),
            5
        )
        try expectEqual(
            SwitcherStore.gridNavigationIndex(from: 5, itemCount: 8, columns: 4, direction: .up),
            1
        )
        try expectEqual(
            SwitcherStore.gridNavigationIndex(from: 3, itemCount: 8, columns: 4, direction: .right),
            3
        )
        try expectEqual(
            SwitcherStore.gridNavigationIndex(from: 4, itemCount: 8, columns: 4, direction: .left),
            4
        )
        try expectEqual(
            SwitcherStore.gridNavigationIndex(from: 6, itemCount: 7, columns: 4, direction: .down),
            6
        )
    }

    @MainActor static func updatePanelLayoutTracksRenderedColumnsAndTileWidth() throws {
        let (store, _, _, _) = makeStore()

        store.updatePanelLayout(columns: 0, tileWidth: 312)
        try expectEqual(store.panelColumnCount, 1)
        try expectEqual(store.panelTileWidth, 312)

        store.updatePanelLayout(columns: 4, tileWidth: .infinity)
        try expectEqual(store.panelColumnCount, 4)
        try expectEqual(store.panelTileWidth, 220)
    }

    @MainActor static func quit_removesAllPidWindows() async throws {
        let (store, catalog, activator, _) = makeStore()
        // Two windows of the same app (pid 200) + one of another app (pid 300)
        catalog.visibleItems = [
            makeItem(id: 1, pid: 100, isFrontmostApp: true),
            makeItem(id: 2, pid: 200),
            makeItem(id: 3, pid: 200, title: "Other window"),
            makeItem(id: 4, pid: 300)
        ]
        await openSwitcher(store)
        store.selectedID = 2

        _ = store.handleKeyDown(makeKeyDownEvent(keyCode: kVK_ANSI_Q, modifiers: .command))
        await runPendingMainTasks()

        // Both pid-200 windows are gone; other apps remain in the list state.
        try expectEqual(activator.quitItems.map(\.pid), [200])
        try expect(!store.items.contains(where: { $0.pid == 200 }))
    }

    @MainActor static func quit_failureKeepsPanelState() async throws {
        let (store, catalog, activator, _) = makeStore()
        activator.quitSucceeds = false
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2, pid: 200),
            makeItem(id: 3, pid: 200)
        ]
        await openSwitcher(store)
        store.selectedID = 2

        _ = store.handleKeyDown(makeKeyDownEvent(keyCode: kVK_ANSI_Q, modifiers: .command))

        try expectEqual(store.items.map(\.id), [1, 2, 3])
        try expect(store.isVisible)
    }

    @MainActor static func hide_failureKeepsPanelVisible() async throws {
        let (store, catalog, activator, _) = makeStore()
        activator.hideSucceeds = false
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2, pid: 200)
        ]
        await openSwitcher(store)
        store.selectedID = 2

        _ = store.handleKeyDown(makeKeyDownEvent(keyCode: kVK_ANSI_H, modifiers: .command))
        await runPendingMainTasks()

        try expectEqual(activator.hiddenItems.map(\.id), [2])
        try expect(store.isVisible)
    }

    @MainActor static func switchToPreviousApplication_activatesPreviousPid() async throws {
        let settings = SwitchBladeSettings.shared
        let oldValue = settings.doubleModifierSwitchEnabled
        settings.doubleModifierSwitchEnabled = true
        defer { settings.doubleModifierSwitchEnabled = oldValue }

        let (store, _, activator, _) = makeStore(initialFrontmostAppPID: 101, switchBladePID: 999)
        store.handleAppActivation(pid: 202)

        store.switchToPreviousApplication()
        await runPendingMainTasks()

        try expectEqual(activator.activatedApplicationPIDs, [101])
    }

    @MainActor static func switchToPreviousApplication_disabledSetting() async throws {
        let settings = SwitchBladeSettings.shared
        let oldValue = settings.doubleModifierSwitchEnabled
        settings.doubleModifierSwitchEnabled = false
        defer { settings.doubleModifierSwitchEnabled = oldValue }

        let (store, _, activator, _) = makeStore(initialFrontmostAppPID: 101, switchBladePID: 999)
        store.handleAppActivation(pid: 202)

        store.switchToPreviousApplication()

        try expect(activator.activatedApplicationPIDs.isEmpty)
    }

    @MainActor static func switchToPreviousApplication_infersPreviousPid() async throws {
        let settings = SwitchBladeSettings.shared
        let oldValue = settings.doubleModifierSwitchEnabled
        settings.doubleModifierSwitchEnabled = true
        defer { settings.doubleModifierSwitchEnabled = oldValue }

        let catalog = MockWindowCatalog()
        catalog.visibleItems = [
            makeItem(id: 1, pid: 202, isFrontmostApp: true),
            makeItem(id: 2, pid: 101)
        ]
        let (store, _, activator, _) = makeStore(catalog: catalog, initialFrontmostAppPID: 202, switchBladePID: 999)

        store.switchToPreviousApplication()
        await runPendingMainTasks()

        try expectEqual(activator.activatedApplicationPIDs, [101])
        try expectEqual(catalog.visibleSnapshotCount, 1)
    }

    @MainActor static func switchToPreviousApplication_sameAppWindowsBounceInsteadOfPickingOtherApp() async throws {
        let settings = SwitchBladeSettings.shared
        let oldValue = settings.doubleModifierSwitchEnabled
        settings.doubleModifierSwitchEnabled = true
        defer { settings.doubleModifierSwitchEnabled = oldValue }

        let userDefaults = makeIsolatedUserDefaults()
        let catalog = MockWindowCatalog()
        let activator = MockWindowActivator()
        let permissions = MockPermissionService()
        let mruTracker = MRUTracker(userDefaults: userDefaults)
        // Seed MRU so that position 1 is a same-app sibling (A before Other App).
        mruTracker.rememberSelection(2, in: [
            makeItem(id: 2, pid: 100, title: "B", isFrontmostApp: true),
            makeItem(id: 1, pid: 100, title: "A"),
            makeItem(id: 3, pid: 200, title: "Other App")
        ])
        let store = SwitcherStore(
            catalog: catalog,
            activator: activator,
            permissionService: permissions,
            userDefaults: userDefaults,
            mruTracker: mruTracker,
            workspaceNotificationCenter: NotificationCenter(),
            initialFrontmostAppPID: 100,
            switchBladePID: 999
        )

        // Snapshot: B frontmost. orderedForDisplay → [B, A, Other]. Position 1 = A (same pid).
        catalog.visibleItems = [
            makeItem(id: 2, pid: 100, title: "B", isFrontmostApp: true),
            makeItem(id: 1, pid: 100, title: "A"),
            makeItem(id: 3, pid: 200, title: "Other App")
        ]

        store.switchToPreviousApplication()
        await runPendingMainTasks()

        // Position 1 = A (same pid 100) → window-level switch to A.
        try expectEqual(activator.activatedItems.map(\.id), [1])
        try expect(activator.activatedApplicationPIDs.isEmpty)

        catalog.visibleItems = [
            makeItem(id: 1, pid: 100, title: "A", isFrontmostApp: true),
            makeItem(id: 2, pid: 100, title: "B"),
            makeItem(id: 3, pid: 200, title: "Other App")
        ]

        store.switchToPreviousApplication()
        await runPendingMainTasks()

        // Position 1 = B (same pid 100) → window-level bounce back to B.
        try expectEqual(activator.activatedItems.map(\.id), [1, 2])
        try expect(activator.activatedApplicationPIDs.isEmpty)

        catalog.visibleItems = [
            makeItem(id: 2, pid: 100, title: "B", isFrontmostApp: true),
            makeItem(id: 1, pid: 100, title: "A"),
            makeItem(id: 3, pid: 200, title: "Other App")
        ]

        store.switchToPreviousApplication()
        await runPendingMainTasks()

        // Third press: still bouncing within the same-app pair (A↔B cycling is sticky).
        // Cross-app fallback is not triggered while a same-app sibling sits at position 1.
        try expectEqual(activator.activatedItems.map(\.id), [1, 2, 1])
        try expect(activator.activatedApplicationPIDs.isEmpty)
    }

    @MainActor static func switchToPreviousApplication_usesSnapshotCurrentPidWhenTrackedPidIsStale() async throws {
        let settings = SwitchBladeSettings.shared
        let oldValue = settings.doubleModifierSwitchEnabled
        settings.doubleModifierSwitchEnabled = true
        defer { settings.doubleModifierSwitchEnabled = oldValue }

        let userDefaults = makeIsolatedUserDefaults()
        let catalog = MockWindowCatalog()
        let activator = MockWindowActivator()
        let permissions = MockPermissionService()
        let mruTracker = MRUTracker(userDefaults: userDefaults)
        // Seed MRU so position 1 is a same-app sibling (A before Other App).
        mruTracker.rememberSelection(2, in: [
            makeItem(id: 2, pid: 100, title: "B", isFrontmostApp: true),
            makeItem(id: 1, pid: 100, title: "A"),
            makeItem(id: 3, pid: 200, title: "Other App")
        ])
        // initialFrontmostAppPID is 200 (stale — store hasn't received the activation
        // notification yet). The snapshot already shows B (pid=100) as frontmost.
        let store = SwitcherStore(
            catalog: catalog,
            activator: activator,
            permissionService: permissions,
            userDefaults: userDefaults,
            mruTracker: mruTracker,
            workspaceNotificationCenter: NotificationCenter(),
            initialFrontmostAppPID: 200,
            switchBladePID: 999
        )

        // Snapshot pid 100 must win over stale currentAppPID 200.
        // orderedForDisplay → [B, A, Other]. effectiveCurrentPID = 100 (from snapshot).
        // Position 1 = A (pid 100) → window-level switch to A.
        catalog.visibleItems = [
            makeItem(id: 2, pid: 100, title: "B", isFrontmostApp: true),
            makeItem(id: 1, pid: 100, title: "A"),
            makeItem(id: 3, pid: 200, title: "Other App")
        ]

        store.switchToPreviousApplication()
        await runPendingMainTasks()

        try expectEqual(activator.activatedItems.map(\.id), [1])
        try expect(activator.activatedApplicationPIDs.isEmpty)
    }

    @MainActor static func switchToPreviousApplication_bouncesBetweenTwoApps() async throws {
        let settings = SwitchBladeSettings.shared
        let oldValue = settings.doubleModifierSwitchEnabled
        settings.doubleModifierSwitchEnabled = true
        defer { settings.doubleModifierSwitchEnabled = oldValue }

        let (store, _, activator, _) = makeStore(initialFrontmostAppPID: 101, switchBladePID: 999)
        store.handleAppActivation(pid: 202)

        store.switchToPreviousApplication()
        await runPendingMainTasks()
        store.handleAppActivation(pid: 101)
        store.switchToPreviousApplication()
        await runPendingMainTasks()

        try expectEqual(activator.activatedApplicationPIDs, [101, 202])
    }

    /// Two gestures before the first's off-main snapshot resolves: the second
    /// is dropped, so the PID the first mutates can't drive a second unintended
    /// switch. Exactly one activation results.
    @MainActor static func switchToPreviousApplication_concurrentGestureDropped() async throws {
        let settings = SwitchBladeSettings.shared
        let oldValue = settings.doubleModifierSwitchEnabled
        settings.doubleModifierSwitchEnabled = true
        defer { settings.doubleModifierSwitchEnabled = oldValue }

        let (store, _, activator, _) = makeStore(initialFrontmostAppPID: 101, switchBladePID: 999)
        store.handleAppActivation(pid: 202)

        store.switchToPreviousApplication()
        store.switchToPreviousApplication()
        await runPendingMainTasks()

        try expectEqual(activator.activatedApplicationPIDs, [101])
    }

    @MainActor static func switchToPreviousApplication_singleWindowCachedPreviousPidSkipsSnapshot() async throws {
        let settings = SwitchBladeSettings.shared
        let oldValue = settings.doubleModifierSwitchEnabled
        settings.doubleModifierSwitchEnabled = true
        defer { settings.doubleModifierSwitchEnabled = oldValue }

        let catalog = MockWindowCatalog()
        catalog.visibleItems = [
            makeItem(id: 1, pid: 101, isFrontmostApp: true),
            makeItem(id: 2, pid: 202)
        ]
        let (store, _, activator, _) = makeStore(
            catalog: catalog,
            activationWarmupWindow: -1,
            initialFrontmostAppPID: 101,
            switchBladePID: 999
        )
        try await seedOpenItemsCache(store)
        let baselineSnapshots = catalog.visibleSnapshotCount
        catalog.visibleSnapshotDelayNanoseconds = 200_000_000
        store.handleAppActivation(pid: 202)

        store.switchToPreviousApplication()
        await runPendingMainTasks()

        try expectEqual(activator.activatedApplicationPIDs, [101])
        try expectEqual(catalog.visibleSnapshotCount, baselineSnapshots)
    }

    @MainActor static func switchToPreviousApplication_failurePreservesHistory() async throws {
        let settings = SwitchBladeSettings.shared
        let oldValue = settings.doubleModifierSwitchEnabled
        settings.doubleModifierSwitchEnabled = true
        defer { settings.doubleModifierSwitchEnabled = oldValue }

        let (store, _, activator, _) = makeStore(initialFrontmostAppPID: 101, switchBladePID: 999)
        store.handleAppActivation(pid: 202)
        activator.applicationActivationSucceeds = false

        store.switchToPreviousApplication()
        await runPendingMainTasks()
        activator.applicationActivationSucceeds = true
        store.switchToPreviousApplication()
        await runPendingMainTasks()

        try expectEqual(activator.activatedApplicationPIDs, [101, 101])
    }

    @MainActor static func handleModifierMouseSwitch_visibleCommitsSelection() async throws {
        let settings = SwitchBladeSettings.shared
        let oldValue = settings.doubleModifierSwitchEnabled
        settings.doubleModifierSwitchEnabled = true
        defer { settings.doubleModifierSwitchEnabled = oldValue }

        let (store, catalog, activator, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, pid: 100, isFrontmostApp: true),
            makeItem(id: 2, pid: 200),
            makeItem(id: 3, pid: 300)
        ]
        await openSwitcher(store)

        try expect(store.isVisible)
        try expectEqual(store.selectedID, 2)

        store.handleModifierMouseSwitch()
        await runPendingMainTasks()

        try expectEqual(activator.activatedItems.map(\.id), [2])
        try expect(!store.isVisible)
    }

    @MainActor static func snap_itemRoutesToActivator() async throws {
        let (store, catalog, activator, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2),
            makeItem(id: 3)
        ]
        await openSwitcher(store)

        store.snap(makeItem(id: 3), to: .bottom)

        await runPendingMainTasks()
        try expect(!store.isVisible)
        try expectEqual(activator.snapCalls, [.init(id: 3, edge: .bottom)])
    }

    @MainActor static func snap_failureKeepsPanelVisible() async throws {
        let (store, catalog, activator, _) = makeStore()
        activator.snapSucceeds = false
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2),
            makeItem(id: 3)
        ]
        await openSwitcher(store)

        store.snap(store.items[1], to: .bottom)
        await runPendingMainTasks()

        try expectEqual(activator.snapCalls, [.init(id: 2, edge: .bottom)])
        try expect(store.isVisible)
    }

    // MARK: commit / cancel

    @MainActor static func commit_activates() async throws {
        let (store, catalog, activator, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2)
        ]
        await openSwitcher(store)
        store.selectedID = 1

        store.commitSelection()
        await runPendingMainTasks()
        try expect(!store.isVisible)
        try expectEqual(activator.activatedItems.map(\.id), [1])
    }

    @MainActor static func commit_hidesAfterDelayedActivationCompletes() async throws {
        let (store, catalog, activator, _) = makeStore()
        activator.actionDelayNanoseconds = 100_000_000
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2)
        ]
        await openSwitcher(store)
        store.selectedID = 1

        store.commitSelection()

        // While AX resolves the selection, the UI stays responsive and visible.
        var mainActorProgressed = false
        Task { @MainActor in mainActorProgressed = true }
        await Task.yield()
        try expect(mainActorProgressed)
        try expect(store.isVisible)
        try expect(activator.activatedItems.isEmpty)

        try? await Task.sleep(nanoseconds: 120_000_000)
        await runPendingMainTasks()
        try expectEqual(activator.activatedItems.map(\.id), [1])
        try expect(!store.isVisible)
    }

    @MainActor static func commit_reopenDuringActivationIsIgnored() async throws {
        let (store, catalog, activator, _) = makeStore()
        activator.actionDelayNanoseconds = 100_000_000
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2)
        ]
        await openSwitcher(store)
        store.selectedID = 2

        store.commitSelection()
        store.requestCycle(forward: true)
        await Task.yield()

        try expect(store.isVisible)
        try expectEqual(catalog.visibleSnapshotCount, 1)

        try? await Task.sleep(nanoseconds: 120_000_000)
        await runPendingMainTasks()
        try expectEqual(activator.activatedItems.map(\.id), [2])
        try expect(!store.isVisible)
    }

    @MainActor static func commit_activationFailureKeepsPanelOpen() async throws {
        let (store, catalog, activator, _) = makeStore()
        activator.activationSucceeds = false
        activator.actionDelayNanoseconds = 100_000_000
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2)
        ]
        await openSwitcher(store)
        store.selectedID = 2
        var hides = 0
        var shows = 0
        store.onHide = { hides += 1 }
        store.onShow = { shows += 1 }

        store.commitSelection()
        await Task.yield()

        try expect(store.isVisible)
        try expect(activator.activatedItems.isEmpty)

        try? await Task.sleep(nanoseconds: 120_000_000)
        await runPendingMainTasks()

        try expectEqual(activator.activatedItems.map(\.id), [2])
        try expect(store.isVisible)
        try expectEqual(store.selectedID, 2)
        try expect(store.selectedWindowActivationFailed)
        try expectEqual(hides, 0)
        try expectEqual(shows, 0)

        activator.activationSucceeds = true
        activator.actionDelayNanoseconds = 0
        store.selectedID = 1
        try expect(!store.selectedWindowActivationFailed)
        store.commitSelection()
        await runPendingMainTasks()
        try expectEqual(activator.activatedItems.map(\.id), [2, 1])
        try expectEqual(hides, 1)
        try expect(!store.isVisible)
    }

    @MainActor static func commit_noSelection() async throws {
        let (store, _, activator, _) = makeStore()
        store.commitSelection()
        await runPendingMainTasks()
        try expect(!store.isVisible)
        try expect(activator.activatedItems.isEmpty)
    }

    @MainActor static func cancel_hides() async throws {
        let (store, catalog, activator, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2)
        ]
        await openSwitcher(store)
        var onHideCalls = 0
        store.onHide = { onHideCalls += 1 }

        store.cancel()
        await runPendingMainTasks()

        try expect(!store.isVisible)
        try expectEqual(onHideCalls, 1)
        try expect(activator.activatedItems.isEmpty)
    }

    // MARK: close

    @MainActor static func close_callsActivator() async throws {
        let (store, catalog, activator, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2),
            makeItem(id: 3)
        ]
        await openSwitcher(store)
        let toClose = store.items.first(where: { $0.id == 2 })!

        store.close(toClose)
        await runPendingMainTasks()

        try expectEqual(activator.closedItems.map(\.id), [2])
        try expectEqual(store.items.map(\.id), [1, 3])
    }

    @MainActor static func close_failureKeepsItemVisible() async throws {
        let (store, catalog, activator, _) = makeStore()
        activator.closeSucceeds = false
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2),
            makeItem(id: 3)
        ]
        await openSwitcher(store)
        let toClose = store.items.first(where: { $0.id == 2 })!

        store.close(toClose)
        await runPendingMainTasks()

        try expectEqual(activator.closedItems.map(\.id), [2])
        try expectEqual(store.items.map(\.id), [1, 2, 3])
        try expect(store.isVisible)
    }

    @MainActor static func close_lastItem() async throws {
        let (store, catalog, _, _) = makeStore()
        catalog.visibleItems = [makeItem(id: 1, isFrontmostApp: true)]
        await openSwitcher(store)
        store.close(store.items[0])
        await runPendingMainTasks()
        try expect(store.items.isEmpty)
        try expect(!store.isVisible)
    }

    @MainActor static func close_picksNeighbor() async throws {
        let (store, catalog, _, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2),
            makeItem(id: 3)
        ]
        await openSwitcher(store)
        store.selectedID = 2
        let toClose = store.items.first(where: { $0.id == 2 })!
        store.close(toClose)
        await runPendingMainTasks()
        try expectNotNil(store.selectedID)
        try expect(store.selectedID != 2)
    }

    // MARK: hover

    @MainActor static func hover_ignoredInitially() async throws {
        let (store, catalog, _, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2)
        ]
        await openSwitcher(store)
        let originalSelection = store.selectedID

        // hoverEnabled is false until scheduleHoverEnable fires after 200 ms.
        store.hover(store.items[1])
        try expectEqual(store.selectedID, originalSelection)
    }

    // MARK: choose

    @MainActor static func choose_commits() async throws {
        let (store, catalog, activator, _) = makeStore()
        catalog.visibleItems = [
            makeItem(id: 1, isFrontmostApp: true),
            makeItem(id: 2),
            makeItem(id: 3)
        ]
        await openSwitcher(store)
        let target = store.items.first(where: { $0.id == 3 })!

        store.choose(target)
        await runPendingMainTasks()
        try expect(!store.isVisible)
        try expectEqual(activator.activatedItems.last?.id, 3)
    }
}
