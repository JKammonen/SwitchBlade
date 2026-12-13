import AppKit
@testable import SwitchBladeCore

enum WindowEligibilityPolicyTests {
    static let all: [(String, @MainActor () async throws -> Void)] = [
        ("MinimizedCache/partialResultsRetainOnlyUnresolvedOwners", partialResultsRetainOnlyUnresolvedOwners),
        ("MinimizedCache/retainedRowsExpireWithoutRenewal", retainedRowsExpireWithoutRenewal),
        ("MinimizedCache/freshVisibleAndPrivacyEvidenceBeatRetention", freshVisibleAndPrivacyEvidenceBeatRetention),
        ("MinimizedCache/changedSyntheticIdentityCannotDuplicateOrBypassPrivacy", changedSyntheticIdentityCannotDuplicateOrBypassPrivacy),
        ("WindowEligibilityPolicy/rejectsOwnProcessUnconditionally", rejectsOwnProcess),
        ("WindowEligibilityPolicy/rejectsAccessoryAndUnfinishedApps", rejectsAccessoryAndUnfinishedApps),
        ("WindowEligibilityPolicy/allowsFinishedRegularExternalApp", allowsFinishedRegularExternalApp),
        ("WindowEligibilityPolicy/windowRowsAllowAccessoryApps", windowRowsAllowAccessoryApps),
        ("ApplicationFallback/windowScopesExcludeAppOnlyRows", fallbackWindowScopesExcludeAppOnlyRows),
        ("ApplicationFallback/currentAppIncludesOnlyFrontmostApp", fallbackCurrentAppIncludesOnlyFrontmostApp),
        ("ApplicationFallback/currentAppExcludesAccessoryAppOnlyRow", currentAppExcludesAccessoryAppOnlyRow),
        ("ApplicationFallback/currentSpaceRestoresRememberedAXEmptyApp", currentSpaceRestoresRememberedAXEmptyApp),
        ("ApplicationFallback/rememberedWindowRejectsUnsafeStates", rememberedWindowRejectsUnsafeStates),
        ("RunningApplicationSnapshot/coalescesDuplicateProcessIdentifiers", coalescesDuplicateProcessIdentifiers),
        ("HostedWindowApplication/resolvesNestedAccessoryToRegularHost", resolvesNestedAccessoryToRegularHost),
        ("HostedWindowApplication/resolvesStandaloneAccessoryToSelf", resolvesStandaloneAccessoryToSelf),
        ("HostedWindowApplication/prefersDeepestNestedRegularHost", prefersDeepestNestedRegularHost),
        ("MinimizedAXScanPlan/keepsRegularAppBeyondAccessoryPrefix", minimizedScanPlanKeepsRegularAppBeyondAccessoryPrefix),
        ("MinimizedAXScanPlan/prioritizesHelperAndWindowServerEvidence", minimizedScanPlanPrioritizesHelperAndWindowServerEvidence),
        ("MinimizedAXScanExecution/scansCandidateBeyondLegacyApplicationLimit", minimizedScanExecutionScansCandidateBeyondLegacyApplicationLimit),
        ("HostedWindowSurface/filtersMirroredHelperSurface", filtersMirroredHelperSurface),
        ("HostedWindowSurface/keepsUniqueHelperSurface", keepsUniqueHelperSurface),
        ("WindowLayerEligibility/acceptsOnlyNamedFloatingCandidates", acceptsOnlyNamedFloatingCandidates),
        ("WindowLayerEligibility/retainsBackgroundedPluginWithVisibleHost", retainsBackgroundedPluginWithVisibleHost),
        ("WindowLayerEligibility/acceptsBelowNormalStandardCandidate", acceptsBelowNormalStandardCandidate),
        ("AXWindowEligibility/protectedOutlookRequiresFreshStandardMatch", protectedOutlookRequiresFreshStandardMatch),
        ("AXWindowEligibility/belowNormalRequiresFreshStandardMatch", belowNormalRequiresFreshStandardMatch),
        ("AXWindowEligibility/belowNormalRejectsAmbiguousMatches", belowNormalRejectsAmbiguousMatches),
        ("AXWindowEligibility/filtersUnmatchedAuxiliarySurface", filtersUnmatchedAuxiliarySurface),
        ("AXWindowEligibility/filtersDuplicateSystemDialogSurfaces", filtersDuplicateSystemDialogSurfaces),
        ("AXWindowEligibility/keepsMatchedUntitledWindow", keepsMatchedUntitledWindow),
        ("AXWindowEligibility/titledSurfaceWithoutAXFrameIsFiltered", titledSurfaceWithoutAXFrameIsFiltered),
        ("AXWindowEligibility/unavailableAXFailsOpen", unavailableAXFailsOpen),
        ("AXWindowEligibility/ambiguousCandidateReuseFailsOpen", ambiguousCandidateReuseFailsOpen),
        ("AXWindowEligibility/keepsAXMatchedFloatingWindow", keepsAXMatchedFloatingWindow),
        ("AXWindowEligibility/keepsRememberedFloatingWindowWhileAXHidden", keepsRememberedFloatingWindowWhileAXHidden),
        ("AXWindowEligibility/floatingWindowFailsClosedWithoutAX", floatingWindowFailsClosedWithoutAX),
        ("AXWindowEligibility/rejectsStandardAXMatchForFloatingLayer", rejectsStandardAXMatchForFloatingLayer)
    ]

    @MainActor static func rejectsOwnProcess() throws {
        for policy in [NSApplication.ActivationPolicy.regular, .accessory, .prohibited] {
            try expect(!WindowEligibilityPolicy.canIncludeApplication(
                processIdentifier: 42,
                currentProcessIdentifier: 42,
                activationPolicy: policy,
                isFinishedLaunching: true
            ))
        }
    }

    @MainActor static func rejectsAccessoryAndUnfinishedApps() throws {
        try expect(!WindowEligibilityPolicy.canIncludeApplication(
            processIdentifier: 43,
            currentProcessIdentifier: 42,
            activationPolicy: .accessory,
            isFinishedLaunching: true
        ))
        try expect(!WindowEligibilityPolicy.canIncludeApplication(
            processIdentifier: 43,
            currentProcessIdentifier: 42,
            activationPolicy: .regular,
            isFinishedLaunching: false
        ))
    }

    @MainActor static func allowsFinishedRegularExternalApp() throws {
        try expect(WindowEligibilityPolicy.canIncludeApplication(
            processIdentifier: 43,
            currentProcessIdentifier: 42,
            activationPolicy: .regular,
            isFinishedLaunching: true
        ))
    }

    @MainActor static func windowRowsAllowAccessoryApps() throws {
        try expect(WindowEligibilityPolicy.canIncludeWindowApplication(
            processIdentifier: 43,
            currentProcessIdentifier: 42,
            activationPolicy: .accessory,
            isFinishedLaunching: true
        ))
        try expect(!WindowEligibilityPolicy.canIncludeWindowApplication(
            processIdentifier: 42,
            currentProcessIdentifier: 42,
            activationPolicy: .accessory,
            isFinishedLaunching: true
        ))
        try expect(!WindowEligibilityPolicy.canIncludeWindowApplication(
            processIdentifier: 43,
            currentProcessIdentifier: 42,
            activationPolicy: .prohibited,
            isFinishedLaunching: true
        ))
        try expect(!WindowEligibilityPolicy.canIncludeWindowApplication(
            processIdentifier: 43,
            currentProcessIdentifier: 42,
            activationPolicy: .accessory,
            isFinishedLaunching: false
        ))
    }

    @MainActor static func fallbackWindowScopesExcludeAppOnlyRows() throws {
        let represented = applicationDescriptor(
            pid: 100,
            policy: .regular,
            bundleIdentifier: "com.example.visible",
            path: "/Applications/Visible.app"
        )
        let appOnly = applicationDescriptor(
            pid: 200,
            policy: .regular,
            bundleIdentifier: "com.example.app-only",
            path: "/Applications/App Only.app"
        )
        let accessory = applicationDescriptor(
            pid: 300,
            policy: .accessory,
            bundleIdentifier: "com.example.helper",
            path: "/Applications/Helper.app"
        )
        let unfinished = applicationDescriptor(
            pid: 400,
            policy: .regular,
            bundleIdentifier: "com.example.launching",
            path: "/Applications/Launching.app",
            isFinishedLaunching: false
        )

        for scope in [SBWindowScope.currentSpace, .allSpaces] {
            try expectEqual(
                ApplicationFallbackPolicy.processIdentifiers(
                    from: [represented, appOnly, accessory, unfinished],
                    representedApplicationPIDs: [100],
                    currentProcessIdentifier: 999,
                    frontmostPID: 100,
                    scope: scope
                ),
                [],
                "window scopes should contain windows, not app-only placeholder rows"
            )
        }
    }

    @MainActor static func fallbackCurrentAppIncludesOnlyFrontmostApp() throws {
        let frontmost = applicationDescriptor(
            pid: 100,
            policy: .regular,
            bundleIdentifier: "com.example.frontmost",
            path: "/Applications/Frontmost.app"
        )
        let background = applicationDescriptor(
            pid: 200,
            policy: .regular,
            bundleIdentifier: "com.example.background",
            path: "/Applications/Background.app"
        )

        try expectEqual(
            ApplicationFallbackPolicy.processIdentifiers(
                from: [frontmost, background],
                representedApplicationPIDs: [],
                currentProcessIdentifier: 999,
                frontmostPID: 100,
                scope: .currentApp
            ),
            [100]
        )
    }

    @MainActor static func currentAppExcludesAccessoryAppOnlyRow() throws {
        let accessory = applicationDescriptor(
            pid: 100,
            policy: .accessory,
            bundleIdentifier: "com.example.standalone-accessory",
            path: "/Applications/Standalone Accessory.app"
        )

        try expectEqual(
            ApplicationFallbackPolicy.processIdentifiers(
                from: [accessory],
                representedApplicationPIDs: [],
                currentProcessIdentifier: 999,
                frontmostPID: 100,
                scope: .currentApp
            ),
            [],
            "accessory apps require a concrete window row"
        )
    }

    @MainActor static func currentSpaceRestoresRememberedAXEmptyApp() throws {
        try expect(RememberedWindowFallbackPolicy.shouldInclude(
            scope: .currentSpace,
            activationPolicy: .regular,
            isFinishedLaunching: true,
            isHidden: false,
            isAlreadyRepresented: false,
            axWindowListIsEmpty: true,
            hasRetainedOffscreenWindow: true
        ))
    }

    @MainActor static func rememberedWindowRejectsUnsafeStates() throws {
        let base = (
            scope: SBWindowScope.currentSpace,
            activationPolicy: NSApplication.ActivationPolicy.regular,
            isFinishedLaunching: true,
            isHidden: false,
            isAlreadyRepresented: false,
            axWindowListIsEmpty: true,
            hasRetainedOffscreenWindow: true
        )

        try expect(!RememberedWindowFallbackPolicy.shouldInclude(
            scope: .allSpaces,
            activationPolicy: base.activationPolicy,
            isFinishedLaunching: base.isFinishedLaunching,
            isHidden: base.isHidden,
            isAlreadyRepresented: base.isAlreadyRepresented,
            axWindowListIsEmpty: base.axWindowListIsEmpty,
            hasRetainedOffscreenWindow: base.hasRetainedOffscreenWindow
        ))
        try expect(!RememberedWindowFallbackPolicy.shouldInclude(
            scope: base.scope,
            activationPolicy: .accessory,
            isFinishedLaunching: base.isFinishedLaunching,
            isHidden: base.isHidden,
            isAlreadyRepresented: base.isAlreadyRepresented,
            axWindowListIsEmpty: base.axWindowListIsEmpty,
            hasRetainedOffscreenWindow: base.hasRetainedOffscreenWindow
        ))
        try expect(!RememberedWindowFallbackPolicy.shouldInclude(
            scope: base.scope,
            activationPolicy: base.activationPolicy,
            isFinishedLaunching: base.isFinishedLaunching,
            isHidden: true,
            isAlreadyRepresented: base.isAlreadyRepresented,
            axWindowListIsEmpty: base.axWindowListIsEmpty,
            hasRetainedOffscreenWindow: base.hasRetainedOffscreenWindow
        ))
        try expect(!RememberedWindowFallbackPolicy.shouldInclude(
            scope: base.scope,
            activationPolicy: base.activationPolicy,
            isFinishedLaunching: base.isFinishedLaunching,
            isHidden: base.isHidden,
            isAlreadyRepresented: true,
            axWindowListIsEmpty: base.axWindowListIsEmpty,
            hasRetainedOffscreenWindow: base.hasRetainedOffscreenWindow
        ))
        try expect(!RememberedWindowFallbackPolicy.shouldInclude(
            scope: base.scope,
            activationPolicy: base.activationPolicy,
            isFinishedLaunching: base.isFinishedLaunching,
            isHidden: base.isHidden,
            isAlreadyRepresented: base.isAlreadyRepresented,
            axWindowListIsEmpty: false,
            hasRetainedOffscreenWindow: base.hasRetainedOffscreenWindow
        ))
        try expect(!RememberedWindowFallbackPolicy.shouldInclude(
            scope: base.scope,
            activationPolicy: base.activationPolicy,
            isFinishedLaunching: base.isFinishedLaunching,
            isHidden: base.isHidden,
            isAlreadyRepresented: base.isAlreadyRepresented,
            axWindowListIsEmpty: base.axWindowListIsEmpty,
            hasRetainedOffscreenWindow: false
        ))
    }

    @MainActor static func coalescesDuplicateProcessIdentifiers() throws {
        guard let runningApplication = NSWorkspace.shared.runningApplications.first(where: {
            $0.processIdentifier > 0
        }) else {
            try expect(false, "expected at least one running application with a valid process identifier")
            return
        }

        let snapshot = RunningApplicationSnapshot.coalescing([
            runningApplication,
            runningApplication
        ])

        try expectEqual(snapshot.applications.count, 1)
        try expectEqual(snapshot.applicationsByProcessIdentifier.count, 1)
        try expectEqual(snapshot.discardedInvalidProcessIdentifiers, 0)
        try expectEqual(snapshot.coalescedDuplicateProcessIdentifiers, 1)
        try expect(
            snapshot.applicationsByProcessIdentifier[runningApplication.processIdentifier]
                === runningApplication
        )
    }

    @MainActor static func resolvesNestedAccessoryToRegularHost() throws {
        let host = applicationDescriptor(
            pid: 100,
            policy: .regular,
            bundleIdentifier: "com.example.editor",
            path: "/Applications/Editor.app"
        )
        let helper = applicationDescriptor(
            pid: 101,
            policy: .accessory,
            bundleIdentifier: "org.renderer.process",
            path: "/Applications/Editor.app/Contents/Frameworks/Renderer.app"
        )

        try expectEqual(
            HostedWindowApplicationPolicy.hostProcessIdentifier(
                for: helper,
                among: [host, helper],
                currentProcessIdentifier: 999
            ),
            100
        )
    }

    @MainActor static func resolvesStandaloneAccessoryToSelf() throws {
        let unrelatedRegularApp = applicationDescriptor(
            pid: 100,
            policy: .regular,
            bundleIdentifier: "com.example.editor",
            path: "/Applications/Editor.app"
        )
        let standaloneAccessory = applicationDescriptor(
            pid: 101,
            policy: .accessory,
            bundleIdentifier: "com.example.standalone-accessory",
            path: "/Applications/Standalone Accessory.app"
        )

        try expectEqual(
            HostedWindowApplicationPolicy.hostProcessIdentifier(
                for: standaloneAccessory,
                among: [unrelatedRegularApp, standaloneAccessory],
                currentProcessIdentifier: 999
            ),
            101
        )
    }

    @MainActor static func prefersDeepestNestedRegularHost() throws {
        let suite = applicationDescriptor(
            pid: 100,
            policy: .regular,
            bundleIdentifier: "com.example.suite",
            path: "/Applications/Suite.app"
        )
        let editor = applicationDescriptor(
            pid: 101,
            policy: .regular,
            bundleIdentifier: "com.example.suite.editor",
            path: "/Applications/Suite.app/Contents/Applications/Editor.app"
        )
        let helper = applicationDescriptor(
            pid: 102,
            policy: .accessory,
            bundleIdentifier: "org.renderer.process",
            path: "/Applications/Suite.app/Contents/Applications/Editor.app/Contents/Frameworks/Renderer.app"
        )

        try expectEqual(
            HostedWindowApplicationPolicy.hostProcessIdentifier(
                for: helper,
                among: [suite, editor, helper],
                currentProcessIdentifier: 999
            ),
            101
        )
    }

    @MainActor static func minimizedScanPlanKeepsRegularAppBeyondAccessoryPrefix() throws {
        let accessoryCandidates = (0 ..< 40).map { offset in
            MinimizedAXScanCandidate(
                windowProcessIdentifier: pid_t(1_000 + offset),
                hostProcessIdentifier: pid_t(1_000 + offset),
                activationPolicy: .accessory
            )
        }
        let regularCandidate = MinimizedAXScanCandidate(
            windowProcessIdentifier: 42,
            hostProcessIdentifier: 42,
            activationPolicy: .regular
        )

        let ordered = MinimizedAXScanPlan.ordered(
            accessoryCandidates + [regularCandidate],
            windowServerProcessIdentifiers: []
        )

        try expectEqual(ordered.count, 41)
        try expectEqual(ordered.first, regularCandidate)
        try expectEqual(
            Array(ordered.dropFirst()),
            accessoryCandidates,
            "every accessory candidate should remain in stable order after the regular app is prioritized"
        )
    }

    @MainActor static func minimizedScanPlanPrioritizesHelperAndWindowServerEvidence() throws {
        let standaloneAccessory = MinimizedAXScanCandidate(
            windowProcessIdentifier: 201,
            hostProcessIdentifier: 201,
            activationPolicy: .accessory
        )
        let evidencedAccessory = MinimizedAXScanCandidate(
            windowProcessIdentifier: 202,
            hostProcessIdentifier: 202,
            activationPolicy: .accessory
        )
        let nestedHelper = MinimizedAXScanCandidate(
            windowProcessIdentifier: 203,
            hostProcessIdentifier: 100,
            activationPolicy: .accessory
        )
        let regularApplication = MinimizedAXScanCandidate(
            windowProcessIdentifier: 100,
            hostProcessIdentifier: 100,
            activationPolicy: .regular
        )

        let ordered = MinimizedAXScanPlan.ordered(
            [standaloneAccessory, evidencedAccessory, nestedHelper, regularApplication],
            windowServerProcessIdentifiers: [202]
        )

        try expectEqual(
            ordered.map(\.windowProcessIdentifier),
            [100, 203, 202, 201]
        )
        try expectEqual(ordered[1].hostProcessIdentifier, 100)
        let afterLaunch = MinimizedAXScanPlan.ordered(
            ordered, windowServerProcessIdentifiers: [202], retainedOffscreenOwners: [203])
        try expectEqual(afterLaunch.map(\.windowProcessIdentifier), [203, 100, 202, 201])
    }

    @MainActor static func partialResultsRetainOnlyUnresolvedOwners() throws {
        var cache = MinimizedWindowCache()
        let old = [makeItem(id: 1, pid: 100, isMinimized: true),
                   makeItem(id: 2, pid: 200, isMinimized: true, windowOwnerPID: 201),
                   makeItem(id: 3, pid: 300, isMinimized: true)]
        let now = Date(timeIntervalSince1970: 100)
        _ = cache.reconcile(.init(items: old, isComplete: true), visibleItems: [], now: now, maxAge: 30)
        let fresh = makeItem(id: 4, pid: 100, isMinimized: true)
        let result = cache.reconcile(.init(items: [fresh], isComplete: true,
                                          unresolvedWindowProcessIDs: [201, 999]),
                                     visibleItems: [], now: now.addingTimeInterval(1), maxAge: 30)
        try expectEqual(result.map(\.id), [4, 2], "only failed owner survives; confirmed empty process is removed")
    }

    @MainActor static func retainedRowsExpireWithoutRenewal() throws {
        var cache = MinimizedWindowCache()
        let old = makeItem(id: 1, pid: 100, isMinimized: true)
        let now = Date(timeIntervalSince1970: 100)
        _ = cache.reconcile(.init(items: [old], isComplete: true), visibleItems: [], now: now, maxAge: 30)
        for seconds in [10.0, 20, 29] {
            let result = cache.reconcile(.init(items: [], isComplete: true, unresolvedWindowProcessIDs: [100]),
                                         visibleItems: [], now: now.addingTimeInterval(seconds), maxAge: 30)
            try expectEqual(result.map(\.id), [1])
        }
        let expired = cache.reconcile(.init(items: [], isComplete: true, unresolvedWindowProcessIDs: [100]),
                                      visibleItems: [], now: now.addingTimeInterval(31), maxAge: 30)
        try expect(expired.isEmpty)
    }

    @MainActor static func freshVisibleAndPrivacyEvidenceBeatRetention() throws {
        var cache = MinimizedWindowCache()
        let old = [makeItem(id: 1, isMinimized: true), makeItem(id: 2, isMinimized: true)]
        let now = Date()
        _ = cache.reconcile(.init(items: old, isComplete: true), visibleItems: [], now: now, maxAge: 30)
        let result = cache.reconcile(.init(items: [], isComplete: true,
                                          unresolvedWindowProcessIDs: [100], retentionDeniedProcessIDs: [100]),
                                     visibleItems: [makeItem(id: 1)], now: now, maxAge: 30)
        try expect(result.isEmpty)
    }

    @MainActor static func changedSyntheticIdentityCannotDuplicateOrBypassPrivacy() throws {
        let old = makeItem(id: SyntheticWindowID.make(pid: 100, index: 0, title: "Old"), isMinimized: true)
        let now = Date()
        for mode in 0..<3 {
            var cache = MinimizedWindowCache()
            _ = cache.reconcile(.init(items: [old], isComplete: true), visibleItems: [], now: now, maxAge: 30)
            let current = makeItem(id: 5, isMinimized: mode == 0)
            let result = cache.reconcile(.init(items: mode == 0 ? [current] : [], isComplete: true,
                                              unresolvedWindowProcessIDs: [100],
                                              retentionDeniedProcessIDs: mode == 2 ? [100] : []),
                                         visibleItems: mode == 1 ? [current] : [], now: now, maxAge: 30)
            try expect(!result.contains { $0.id == old.id }, "old synthetic identity must not survive fresh owner/privacy evidence")
            try expectEqual(result.count, mode == 0 ? 1 : 0)
        }
    }

    @MainActor static func minimizedScanExecutionScansCandidateBeyondLegacyApplicationLimit() throws {
        let candidates = (0 ..< 53).map { offset in
            MinimizedAXScanCandidate(
                windowProcessIdentifier: pid_t(1_000 + offset),
                hostProcessIdentifier: pid_t(1_000 + offset),
                activationPolicy: .accessory
            )
        }
        let ordered = MinimizedAXScanPlan.ordered(
            candidates,
            windowServerProcessIdentifiers: []
        )
        let targetPID = candidates.last!.windowProcessIdentifier
        var unavailablePIDs = Set<pid_t>()

        let execution: MinimizedAXScanExecutionResult<pid_t> = MinimizedAXScanExecution.run(
            candidates: ordered,
            maximumWindows: 128,
            maximumElapsedSeconds: 2.0,
            startedAt: 0,
            now: { 0.5 },
            isCancelled: { false },
            windowsForCandidate: { candidate in
                let offset = Int(candidate.windowProcessIdentifier - 1_000)
                if offset < 49 { return [] }
                if candidate.windowProcessIdentifier == targetPID { return [true] }
                return nil
            },
            onUnavailableCandidate: { unavailablePIDs.insert($0.windowProcessIdentifier) },
            itemForWindow: { candidate, _, isMinimized in
                isMinimized ? candidate.windowProcessIdentifier : nil
            }
        )

        try expectEqual(execution.items, [targetPID])
        try expectEqual(execution.scannedApplications, 53)
        try expectEqual(execution.scannedWindows, 1)
        try expectEqual(execution.applicationsWithoutWindows, 49)
        try expectEqual(execution.applicationsWithUnavailableAX, 3)
        try expectEqual(unavailablePIDs, Set([1049, 1050, 1051]))
        try expect(!execution.isBudgetExhausted)
        try expect(execution.isComplete)
    }

    @MainActor static func filtersMirroredHelperSurface() throws {
        let sharedBounds = CGRect(x: 100, y: 80, width: 1200, height: 800)
        let direct = makeItem(id: 1, pid: 100, bounds: sharedBounds)
        let mirroredHelper = makeItem(
            id: 2,
            pid: 100,
            bounds: sharedBounds,
            windowOwnerPID: 101
        )

        try expectEqual(
            HostedWindowSurfacePolicy.filteringMirroredHostedSurfaces([
                direct,
                mirroredHelper
            ]).map(\.id),
            [1]
        )
    }

    @MainActor static func keepsUniqueHelperSurface() throws {
        let direct = makeItem(
            id: 1,
            pid: 100,
            bounds: CGRect(x: 100, y: 80, width: 1200, height: 800)
        )
        let uniqueHelper = makeItem(
            id: 2,
            pid: 100,
            bounds: CGRect(x: 140, y: 120, width: 900, height: 650),
            windowOwnerPID: 101
        )

        try expectEqual(
            HostedWindowSurfacePolicy.filteringMirroredHostedSurfaces([
                direct,
                uniqueHelper
            ]).map(\.id),
            [1, 2]
        )
    }

    @MainActor static func acceptsOnlyNamedFloatingCandidates() throws {
        let normalLayer = Int(CGWindowLevelForKey(.normalWindow))
        let floatingLayer = Int(CGWindowLevelForKey(.floatingWindow))

        try expect(WindowLayerEligibilityPolicy.canConsider(layer: normalLayer, title: ""))
        try expect(WindowLayerEligibilityPolicy.canConsider(layer: floatingLayer, title: "Pigments/1-Pigments"))
        try expect(!WindowLayerEligibilityPolicy.canConsider(layer: floatingLayer, title: ""))
        try expect(!WindowLayerEligibilityPolicy.canConsider(layer: 8, title: "Overlay"))
        try expect(WindowLayerEligibilityPolicy.requiresFloatingAXMatch(layer: floatingLayer))
        try expect(!WindowLayerEligibilityPolicy.requiresFloatingAXMatch(layer: normalLayer))
        try expect(WindowLayerEligibilityPolicy.canCaptureState(layer: floatingLayer))
        try expect(!WindowLayerEligibilityPolicy.canCaptureState(layer: 8))
    }

    @MainActor static func acceptsBelowNormalStandardCandidate() throws {
        // Live Claude main window: layer -1, onscreen, AXStandardWindow.
        try expect(WindowLayerEligibilityPolicy.canConsider(layer: -1, title: ""))
        try expect(WindowLayerEligibilityPolicy.canCaptureState(layer: -1))
        try expect(!WindowLayerEligibilityPolicy.canConsider(layer: -2, title: "Desktop"))
        try expect(!WindowLayerEligibilityPolicy.canCaptureState(layer: -2))
        try expect(!WindowLayerEligibilityPolicy.canIncludeInCurrentSpace(
            layer: -1, isOnScreen: false, hostHasOnScreenWindow: true
        ))
    }

    @MainActor static func protectedOutlookRequiresFreshStandardMatch() throws {
        let window = makeItem(id: 150416, pid: 73732, appName: "Outlook", title: "Inbox",
            canCapturePreview: false, isTitleRedacted: true,
            bounds: CGRect(x: 115, y: 62, width: 2446, height: 1200), bundleIdentifier: "com.microsoft.Outlook")
        let required: Set<CGWindowID> = WindowSharingPolicy.isProtectedOutlook(
            bundleIdentifier: window.bundleIdentifier, sharingState: 0) ? [window.id] : []
        try expect(AXWindowEligibilityPolicy.requiresValidation([window], requiredStandardWindowIDs: required))
        let standard = AXTopLevelWindowCandidate(title: nil, frame: window.bounds, isStandardWindow: true)
        try expectEqual(AXWindowEligibilityPolicy.filteredItems([window], candidates: [standard],
            requiredStandardWindowIDs: required).map(\.id), [window.id])
        let rejectedCandidates: [[AXTopLevelWindowCandidate]?] = [nil, [], [standard, standard],
            [AXTopLevelWindowCandidate(title: nil, frame: window.bounds, isSwitcherWindow: false)],
            [AXTopLevelWindowCandidate(title: nil, frame: window.bounds, isFloatingWindow: true)]]
        for candidates in rejectedCandidates {
            try expect(AXWindowEligibilityPolicy.filteredItems([window], candidates: candidates,
                requiredStandardWindowIDs: required).isEmpty)
        }
        try expectEqual(window.displayTitle, "Outlook")
    }

    @MainActor static func belowNormalRequiresFreshStandardMatch() throws {
        let window = makeItem(id: 90554, pid: 32502, title: "",
                              bounds: CGRect(x: 18, y: 105, width: 1803, height: 1228))
        let normal = makeItem(id: 2, pid: 32502, title: "Other")
        try expect(AXWindowEligibilityPolicy.requiresValidation(
            [window], requiredStandardWindowIDs: [window.id]
        ))
        let standard = AXTopLevelWindowCandidate(title: nil, frame: window.bounds, isStandardWindow: true)
        try expectEqual(AXWindowEligibilityPolicy.filteredItems(
            [window], candidates: [standard], requiredStandardWindowIDs: [window.id]
        ).map(\.id), [window.id])
        let invalidCandidates: [[AXTopLevelWindowCandidate]?] = [
            nil, [],
            [AXTopLevelWindowCandidate(title: nil, frame: window.bounds, isSwitcherWindow: false)],
            [AXTopLevelWindowCandidate(title: nil, frame: window.bounds, isFloatingWindow: true)],
            [AXTopLevelWindowCandidate(title: nil, frame: normal.bounds, isStandardWindow: true)]
        ]
        for candidates in invalidCandidates {
            try expectEqual(AXWindowEligibilityPolicy.filteredItems(
                [normal, window], candidates: candidates,
                trustedFloatingWindowIDs: [window.id], requiredStandardWindowIDs: [window.id]
            ).map(\.id), [normal.id])
        }
    }

    @MainActor static func belowNormalRejectsAmbiguousMatches() throws {
        let first = makeItem(id: 1, pid: 100, title: "")
        let second = makeItem(id: 2, pid: 100, title: "")
        let candidate = AXTopLevelWindowCandidate(title: nil, frame: first.bounds, isStandardWindow: true)
        try expectEqual(AXWindowEligibilityPolicy.filteredItems(
            [first, second], candidates: [candidate], requiredStandardWindowIDs: [1, 2]
        ).count, 0)
        try expectEqual(AXWindowEligibilityPolicy.filteredItems(
            [first], candidates: [candidate, candidate], requiredStandardWindowIDs: [1]
        ).count, 0)
    }

    @MainActor static func retainsBackgroundedPluginWithVisibleHost() throws {
        let normalLayer = Int(CGWindowLevelForKey(.normalWindow))
        let floatingLayer = Int(CGWindowLevelForKey(.floatingWindow))

        try expect(WindowLayerEligibilityPolicy.canIncludeInCurrentSpace(
            layer: normalLayer,
            isOnScreen: true,
            hostHasOnScreenWindow: true
        ))
        try expect(!WindowLayerEligibilityPolicy.canIncludeInCurrentSpace(
            layer: normalLayer,
            isOnScreen: false,
            hostHasOnScreenWindow: true
        ))
        try expect(WindowLayerEligibilityPolicy.canIncludeInCurrentSpace(
            layer: floatingLayer,
            isOnScreen: false,
            hostHasOnScreenWindow: true
        ))
        try expect(!WindowLayerEligibilityPolicy.canIncludeInCurrentSpace(
            layer: floatingLayer,
            isOnScreen: false,
            hostHasOnScreenWindow: false
        ))
    }

    @MainActor static func filtersUnmatchedAuxiliarySurface() throws {
        let main = makeItem(
            id: 1,
            pid: 100,
            title: "Document",
            bounds: CGRect(x: 100, y: 80, width: 1200, height: 800)
        )
        let auxiliary = makeItem(
            id: 2,
            pid: 100,
            title: "",
            bounds: CGRect(x: 0, y: 0, width: 500, height: 500)
        )
        let candidates = [
            AXTopLevelWindowCandidate(title: "Document", frame: main.bounds)
        ]

        let filtered = AXWindowEligibilityPolicy.filteredItems(
            [main, auxiliary],
            candidates: candidates
        )

        try expectEqual(filtered.map(\.id), [1])
    }

    @MainActor static func keepsMatchedUntitledWindow() throws {
        let main = makeItem(
            id: 1,
            pid: 100,
            title: "Document",
            bounds: CGRect(x: 100, y: 80, width: 1200, height: 800)
        )
        let untitled = makeItem(
            id: 2,
            pid: 100,
            title: "",
            bounds: CGRect(x: 150, y: 120, width: 900, height: 650)
        )
        let candidates = [
            AXTopLevelWindowCandidate(title: "Document", frame: main.bounds),
            AXTopLevelWindowCandidate(title: nil, frame: untitled.bounds)
        ]

        let filtered = AXWindowEligibilityPolicy.filteredItems(
            [main, untitled],
            candidates: candidates
        )

        try expectEqual(filtered.map(\.id), [1, 2])
    }

    @MainActor static func filtersDuplicateSystemDialogSurfaces() throws {
        let main = makeItem(
            id: 1,
            pid: 100,
            title: "Document",
            bounds: CGRect(x: 100, y: 80, width: 1200, height: 800)
        )
        let dialogFrame = CGRect(x: 700, y: 300, width: 532, height: 357)
        let firstDialog = makeItem(
            id: 2,
            pid: 100,
            title: "Preview 1",
            bounds: dialogFrame
        )
        let secondDialog = makeItem(
            id: 3,
            pid: 100,
            title: "Preview 2",
            bounds: dialogFrame
        )
        let candidates = [
            AXTopLevelWindowCandidate(title: "Document", frame: main.bounds),
            AXTopLevelWindowCandidate(
                title: "Preview 1",
                frame: firstDialog.bounds,
                isSwitcherWindow: false
            ),
            AXTopLevelWindowCandidate(
                title: "Preview 2",
                frame: secondDialog.bounds,
                isSwitcherWindow: false
            )
        ]

        let filtered = AXWindowEligibilityPolicy.filteredItems(
            [main, firstDialog, secondDialog],
            candidates: candidates
        )

        try expectEqual(filtered.map(\.id), [1])
    }

    @MainActor static func titledSurfaceWithoutAXFrameIsFiltered() throws {
        let main = makeItem(
            id: 1,
            pid: 100,
            title: "Document",
            bounds: CGRect(x: 100, y: 80, width: 1200, height: 800)
        )
        let auxiliary = makeItem(
            id: 2,
            pid: 100,
            title: "Document",
            bounds: CGRect(x: 0, y: 0, width: 500, height: 500)
        )
        let candidates = [
            AXTopLevelWindowCandidate(title: "Document", frame: main.bounds)
        ]

        let filtered = AXWindowEligibilityPolicy.filteredItems(
            [main, auxiliary],
            candidates: candidates
        )

        try expectEqual(filtered.map(\.id), [1])
    }

    @MainActor static func unavailableAXFailsOpen() throws {
        let items = [
            makeItem(id: 1, pid: 100, title: "Document"),
            makeItem(id: 2, pid: 100, title: "")
        ]

        try expectEqual(
            AXWindowEligibilityPolicy.filteredItems(items, candidates: nil).map(\.id),
            [1, 2]
        )
        try expectEqual(
            AXWindowEligibilityPolicy.filteredItems(items, candidates: []).map(\.id),
            [1, 2]
        )
    }

    @MainActor static func ambiguousCandidateReuseFailsOpen() throws {
        let sharedFrame = CGRect(x: 100, y: 80, width: 1200, height: 800)
        let items = [
            makeItem(id: 1, pid: 100, title: "Document", bounds: sharedFrame),
            makeItem(id: 2, pid: 100, title: "", bounds: sharedFrame)
        ]
        let candidates = [
            AXTopLevelWindowCandidate(title: "Document", frame: sharedFrame)
        ]

        let filtered = AXWindowEligibilityPolicy.filteredItems(
            items,
            candidates: candidates
        )

        try expectEqual(filtered.map(\.id), [1, 2])
    }

    @MainActor static func keepsAXMatchedFloatingWindow() throws {
        let main = makeItem(
            id: 1,
            pid: 100,
            title: "Untitled",
            bounds: CGRect(x: 687, y: 30, width: 1763, height: 1410)
        )
        let floating = makeItem(
            id: 2,
            pid: 100,
            title: "Pigments/1-Pigments",
            bounds: CGRect(x: 364, y: 133, width: 1920, height: 1222)
        )
        let candidates = [
            AXTopLevelWindowCandidate(title: main.title, frame: main.bounds),
            AXTopLevelWindowCandidate(
                title: floating.title,
                frame: floating.bounds,
                isFloatingWindow: true
            )
        ]

        let filtered = AXWindowEligibilityPolicy.filteredItems(
            [main, floating],
            candidates: candidates,
            requiredFloatingWindowIDs: [floating.id]
        )

        try expectEqual(filtered.map(\.id), [1, 2])
    }

    @MainActor static func floatingWindowFailsClosedWithoutAX() throws {
        let main = makeItem(id: 1, pid: 100, title: "Untitled")
        let floating = makeItem(id: 2, pid: 100, title: "Pigments/1-Pigments")

        try expectEqual(
            AXWindowEligibilityPolicy.filteredItems(
                [main, floating],
                candidates: nil,
                requiredFloatingWindowIDs: [floating.id]
            ).map(\.id),
            [main.id]
        )
    }

    @MainActor static func keepsRememberedFloatingWindowWhileAXHidden() throws {
        let main = makeItem(id: 1, pid: 100, title: "Untitled")
        let floating = makeItem(id: 2, pid: 100, title: "Kontakt 8/5-Kontakt 8")

        try expectEqual(
            AXWindowEligibilityPolicy.filteredItems(
                [main, floating],
                candidates: [AXTopLevelWindowCandidate(title: main.title, frame: main.bounds)],
                requiredFloatingWindowIDs: [floating.id],
                trustedFloatingWindowIDs: [floating.id]
            ).map(\.id),
            [main.id, floating.id]
        )
    }

    @MainActor static func rejectsStandardAXMatchForFloatingLayer() throws {
        let main = makeItem(id: 1, pid: 100, title: "Untitled")
        let floating = makeItem(
            id: 2,
            pid: 100,
            title: "Pigments/1-Pigments",
            bounds: CGRect(x: 364, y: 133, width: 1920, height: 1222)
        )
        let candidates = [
            AXTopLevelWindowCandidate(title: floating.title, frame: floating.bounds)
        ]

        let filtered = AXWindowEligibilityPolicy.filteredItems(
            [main, floating],
            candidates: candidates,
            requiredFloatingWindowIDs: [floating.id]
        )

        try expectEqual(filtered.map(\.id), [main.id])
    }

    private static func applicationDescriptor(
        pid: pid_t,
        policy: NSApplication.ActivationPolicy,
        bundleIdentifier: String,
        path: String,
        isFinishedLaunching: Bool = true
    ) -> RunningApplicationDescriptor {
        RunningApplicationDescriptor(
            processIdentifier: pid,
            activationPolicy: policy,
            isFinishedLaunching: isFinishedLaunching,
            bundleIdentifier: bundleIdentifier,
            bundleURL: URL(fileURLWithPath: path, isDirectory: true)
        )
    }
}
