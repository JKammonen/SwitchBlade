import AppKit
@testable import SwitchBladeCore

enum PreviewCacheStoreTests {

    static let all: [(String, @MainActor () async throws -> Void)] = [
        ("PreviewCache/duplicateSignatureCannotSupplyRecreatedSibling", duplicateSignatureCannotSupplyRecreatedSibling),
        ("PreviewCache/observedAmbiguitySurvivesPartialSnapshots", observedAmbiguitySurvivesPartialSnapshots),
        ("PreviewCache/expiredAmbiguityAllowsFreshUniqueCapture", expiredAmbiguityAllowsFreshUniqueCapture),
        ("PreviewCache/hydrated_returnsItem_whenNoPreviewMatch", hydrated_noMatch),
        ("PreviewCache/record_then_hydrated_returnsImage_byWindowID", roundTrip_byWindowID),
        ("PreviewCache/record_prunesAliasesButKeepsConcretePixels_acrossCalls", keepOnlyLive),
        ("PreviewCache/concretePixelsSurviveFullscreenSpaceRoundTrip", concretePixelsSurviveFullscreenSpaceRoundTrip),
        ("PreviewCache/retainedConcretePixelsRespectFreshPrivacyState", retainedConcretePixelsRespectFreshPrivacyState),
        ("PreviewCache/minimizedNonShareableRowsGetNoRetainedPixels", minimizedNonShareableRowsGetNoRetainedPixels),
        ("PreviewCache/transparentCaptureForDepartedRowClearsRetainedPixels", transparentCaptureForDepartedRowClearsRetainedPixels),
        ("PreviewCache/liveRowsOutrankAbsentRowsForCapacity", liveRowsOutrankAbsentRowsForCapacity),
        ("PreviewCache/concretePixelsBoundedByCapacity", concretePixelsBoundedByCapacity),
        ("PreviewCache/hydrated_fallsBackTo_signature_whenBoundsChange", signatureFallback),
        ("PreviewCache/applicationFallback_requiresExactRetainedEvidence", applicationFallbackRequiresExactRetainedEvidence),
        ("PreviewCache/minimizedExactSignatureSurvivesVisiblePrune", minimizedExactSignatureSurvivesVisiblePrune),
        ("PreviewCache/minimizedWindowServerIDHydratesDuringVisibilityTransition", minimizedWindowServerIDHydratesDuringVisibilityTransition),
        ("PreviewCache/minimizedWindowServerIDSurvivesTitleChangeAndVisiblePrune", minimizedWindowServerIDSurvivesTitleChangeAndVisiblePrune),
        ("PreviewCache/minimizedReusedWindowServerIDDoesNotCrossProcesses", minimizedReusedWindowServerIDDoesNotCrossProcesses),
        ("PreviewCache/redactedMinimizedDoesNotHydrateRetainedPreview", redactedMinimizedDoesNotHydrateRetainedPreview),
        ("PreviewCache/nonMinimizedDoesNotUseRetainedPrunedPreview", nonMinimizedDoesNotUseRetainedPrunedPreview),
        ("PreviewCache/minimizedDuplicateExactSignatureDoesNotGuess", minimizedDuplicateExactSignatureDoesNotGuess),
        ("PreviewCache/minimizedRetainedPreviewExpires", minimizedRetainedPreviewExpires),
        ("PreviewCache/hydrated_singleWindowTitleChange_fallsBackToAppIdentity", singleWindowAppIdentityFallback),
        ("PreviewCache/hydrated_relaunchedProcess_doesNotReuseAppPreview", relaunchedProcessDoesNotReuseAppPreview),
        ("PreviewCache/hydrated_multiWindowTitleChange_doesNotGuessByAppIdentity", multiWindowNoAppIdentityGuess),
        ("PreviewCache/capacity_evictsOldestSignature_too", capacityEvictsSignature),
        ("PreviewCache/staleWhileRevalidate_returnsCachedDespiteBoundsDrift", staleWhileRevalidate),
        ("PreviewCache/windowIDReuseDoesNotCrossOwnerProcesses", windowIDReuseDoesNotCrossOwnerProcesses),
        ("PreviewCache/transparentFrameClearsCachedAndEmbeddedPreview", transparentFrameClearsCachedAndEmbeddedPreview),
        ("PreviewCache/translucentContentRemainsUsable", translucentContentRemainsUsable),
        ("PreviewCache/mostlyWhiteDetection", mostlyWhiteDetection),
        ("PreviewCache/uniformBlackDetection_keepsDarkDetailUsable", uniformBlackDetectionKeepsDarkDetailUsable),
        ("PreviewCache/uniformBlackCapture_remainsRejected", uniformBlackCaptureRemainsRejected),
        ("PreviewCache/uniformBlackCapture_doesNotReplaceExistingPreview", uniformBlackCaptureDoesNotReplaceExistingPreview),
        ("PreviewCache/blankCapture_isRejectedWithoutExistingPreview", blankCaptureIsRejectedWithoutExistingPreview),
        ("PreviewCache/blankCapture_doesNotReplaceExistingPreview", blankCaptureDoesNotReplaceExistingPreview),
        ("PreviewCache/blankStorm_rejectsMostlyWhiteBatch", blankStormRejectsMostlyWhiteBatch),
        ("PreviewCache/singleWhiteNonSafariCapture_isRejected", singleWhiteNonSafariCaptureIsRejected),
        ("PreviewCache/whiteCapture_acceptedOnSecondConsecutiveSighting", whiteCaptureAcceptedOnSecondSighting),
        ("PreviewCache/whiteCapture_replacesOldPreviewOnSecondSighting", whiteCaptureReplacesOldPreviewOnSecondSighting),
        ("PreviewCache/whiteCapture_deferralResetsAfterGoodCapture", whiteDeferralResetsAfterGoodCapture),
        ("PreviewCache/invalidate_dropsCachedPreviewAcrossAllKeys", invalidateDropsCachedPreviewAcrossAllKeys),
        ("PreviewCache/nonCapturableWindowDoesNotHydrateEarlierPreview", nonCapturableWindowDoesNotHydrateEarlierPreview)
    ]

    @MainActor static func hydrated_noMatch() throws {
        let store = PreviewCacheStore()
        let item = makeItem(id: 1)
        let result = store.hydrated(item, liveItems: [item])
        try expectNil(result.preview)
    }

    @MainActor static func roundTrip_byWindowID() throws {
        let store = PreviewCacheStore()
        let item = makeItem(id: 1)
        let img = NSImage(size: .init(width: 4, height: 4))
        store.record([1: img], liveItems: [item])

        let result = store.hydrated(item, liveItems: [item])
        try expect(result.preview === img)
    }

    /// A window that was shareable when captured can later switch to
    /// sharingState 0 (allowed for Teams). Its old pixels must not stay visible.
    @MainActor static func nonCapturableWindowDoesNotHydrateEarlierPreview() throws {
        let store = PreviewCacheStore()
        let shareable = makeItem(id: 1, appName: "Microsoft Teams", bundleIdentifier: "com.microsoft.teams2")
        let image = NSImage(size: .init(width: 4, height: 4))
        store.record([1: image], liveItems: [shareable])
        try expect(store.hydrated(shareable, liveItems: [shareable]).preview === image)

        let privateNow = makeItem(
            id: 1, appName: "Microsoft Teams", canCapturePreview: false,
            bundleIdentifier: "com.microsoft.teams2"
        )
        try expect(store.hydrated(privateNow, liveItems: [privateNow]).preview == nil)
    }

    @MainActor static func duplicateSignatureCannotSupplyRecreatedSibling() throws {
        let cache = PreviewCacheStore()
        let first = makeItem(id: 1, title: "Untitled")
        let sibling = makeItem(id: 2, title: "Untitled")
        let image = NSImage(size: .init(width: 4, height: 4))
        cache.record([2: image], liveItems: [first, sibling])
        try expect(cache.hydrated(sibling, liveItems: [first, sibling]).preview === image)
        let recreated = makeItem(id: 3, title: "Untitled")
        try expectNil(cache.hydrated(recreated, liveItems: [recreated]).preview)
    }

    @MainActor static func observedAmbiguitySurvivesPartialSnapshots() throws {
        let cache = PreviewCacheStore()
        let first = makeItem(id: 1, title: "Untitled")
        let sibling = makeItem(id: 2, title: "Untitled")
        let image = NSImage(size: .init(width: 4, height: 4))
        cache.record([1: image], liveItems: [first])
        cache.record([:], liveItems: [first, sibling])
        cache.record([2: image], liveItems: [sibling]) // Visible-only snapshot omits first.
        let recreated = makeItem(id: 3, title: "Untitled", isMinimized: true)
        try expectNil(cache.hydrated(recreated, liveItems: [recreated]).preview)
    }

    @MainActor static func expiredAmbiguityAllowsFreshUniqueCapture() throws {
        var time = Date(timeIntervalSince1970: 100)
        let cache = PreviewCacheStore(retainedPreviewMaxAge: 30, now: { time })
        let first = makeItem(id: 1, title: "Untitled")
        let sibling = makeItem(id: 2, title: "Untitled")
        let image = NSImage(size: .init(width: 4, height: 4))
        cache.record([1: image], liveItems: [first, sibling])
        time = time.addingTimeInterval(31)
        cache.record([2: image], liveItems: [sibling])
        let recreated = makeItem(id: 3, title: "Untitled", isMinimized: true)
        try expect(cache.hydrated(recreated, liveItems: [recreated]).preview === image)
    }

    @MainActor static func keepOnlyLive() throws {
        let store = PreviewCacheStore()
        let a = makeItem(id: 1, pid: 100, title: "A")
        let b = makeItem(id: 2, pid: 200, title: "B")
        store.record([1: NSImage(), 2: NSImage()], liveItems: [a, b])

        // Second pass: only `a` is live. b's title alias is pruned, so a
        // recreated window with b's title gets nothing ...
        store.record([:], liveItems: [a])
        try expect(store.hydrated(a, liveItems: [a]).preview != nil)
        let recreatedB = makeItem(id: 3, pid: 200, title: "B")
        try expectNil(store.hydrated(recreatedB, liveItems: [a, recreatedB]).preview)
        // ... but b itself (same ID and owner) was only absent, not closed.
        try expect(store.hydrated(b, liveItems: [a, b]).preview != nil)
    }

    /// Live case 2026-11-05: a 12-minute fullscreen Firefox Space. The warmup
    /// there saw one window, which pruned every other preview; the first open
    /// back showed 4/17 previews and dark placeholders for the rest.
    @MainActor static func concretePixelsSurviveFullscreenSpaceRoundTrip() throws {
        let store = PreviewCacheStore()
        let desktop = (1...17).map { makeItem(id: UInt32($0), pid: Int32(100 + $0), title: "W\($0)") }
        var images: [CGWindowID: NSImage] = [:]
        for item in desktop { images[item.windowID] = makeRasterPreview() }
        store.record(images, liveItems: desktop)

        store.prepareForSpaceChange()
        let fullscreen = makeItem(id: 40, pid: 400, title: "Video")
        store.record([40: makeRasterPreview()], liveItems: [fullscreen])
        store.record([:], liveItems: [fullscreen])
        store.prepareForSpaceChange()

        let hydrated = desktop.map { store.hydrated($0, liveItems: desktop) }
        try expectEqual(hydrated.filter { $0.preview != nil }.count, 17)
        for item in hydrated { try expect(item.preview === images[item.windowID]) }
    }

    /// Retained pixels are gated by the fresh row, never by the old capture.
    @MainActor static func retainedConcretePixelsRespectFreshPrivacyState() async throws {
        let store = PreviewCacheStore()
        let teams = makeItem(id: 1, pid: 101, appName: "Microsoft Teams", bundleIdentifier: "com.microsoft.teams2")
        let mail = makeItem(id: 2, pid: 102, appName: "Outlook", title: "Inbox", bundleIdentifier: "com.microsoft.Outlook")
        let plain = makeItem(id: 3, pid: 103)
        let empty = makeRasterPreview(alpha: 0)
        store.record([1: makeRasterPreview(), 2: makeRasterPreview(), 3: makeRasterPreview()],
            liveItems: [teams, mail, plain])
        // Outlook turned protected before leaving: its transparent capture
        // clears its pixels.
        let classifications = await PreviewCacheStore.classifyCapturedFrames([2: empty])
        store.record([2: empty], liveItems: [teams, mail, plain], classifications: classifications)

        store.record([:], liveItems: [makeItem(id: 40, pid: 400)])

        let teamsNowPrivate = makeItem(id: 1, pid: 101, appName: "Microsoft Teams", canCapturePreview: false,
            bundleIdentifier: "com.microsoft.teams2")
        let redacted = makeItem(id: 3, pid: 103, isTitleRedacted: true)
        let reusedByOtherOwner = makeItem(id: 3, pid: 999)
        let back = [teamsNowPrivate, mail, plain]
        try expectNil(store.hydrated(teamsNowPrivate, liveItems: back).preview, "now non-capturable")
        try expectNil(store.hydrated(mail, liveItems: back).preview, "transparent capture cleared it")
        try expectNil(store.hydrated(redacted, liveItems: [redacted]).preview, "redacted row")
        try expectNil(store.hydrated(reusedByOtherOwner, liveItems: [reusedByOtherOwner]).preview, "other owner")
        try expect(store.hydrated(plain, liveItems: back).preview != nil)
    }

    /// Review P2: Teams that stopped sharing (sharingState 0) and was then
    /// minimized must not show pixels captured while it was shareable, through
    /// any key, including after a Space change.
    @MainActor static func minimizedNonShareableRowsGetNoRetainedPixels() throws {
        let store = PreviewCacheStore()
        let teams = makeItem(id: 5, pid: 50, appName: "Microsoft Teams", title: "Meeting",
            bundleIdentifier: "com.microsoft.teams2")
        let notes = makeItem(id: 6, pid: 60, appName: "Notes", title: "Note")
        store.record([5: makeRasterPreview(), 6: makeRasterPreview()], liveItems: [teams, notes])
        store.prepareForSpaceChange()

        // Concrete minimized row as the catalog builds it: matched sharingState 0.
        let minimizedTeams = makeItem(id: 5, pid: 50, appName: "Microsoft Teams", title: "Meeting",
            isMinimized: true, canCapturePreview: false, bundleIdentifier: "com.microsoft.teams2")
        try expectNil(store.hydrated(minimizedTeams, liveItems: [minimizedTeams]).preview)
        // Synthetic Teams row (no matched state): no retained pixels either.
        let syntheticTeams = makeItem(id: SyntheticWindowID.make(pid: 50, index: 0, title: "Meeting"), pid: 50,
            appName: "Microsoft Teams", title: "Meeting", isMinimized: true, canCapturePreview: false,
            bundleIdentifier: "com.microsoft.teams2")
        try expectNil(store.hydrated(syntheticTeams, liveItems: [syntheticTeams]).preview)
        // A shareable concrete minimized row keeps its retained pixels.
        let minimizedNotes = makeItem(id: 6, pid: 60, appName: "Notes", title: "Note",
            isMinimized: true, canCapturePreview: true)
        try expect(store.hydrated(minimizedNotes, liveItems: [minimizedNotes]).preview != nil)
    }

    /// Review P3: a protected-content (transparent) capture that lands after
    /// its row left `liveItems` must still clear the retained pixels.
    @MainActor static func transparentCaptureForDepartedRowClearsRetainedPixels() async throws {
        let store = PreviewCacheStore()
        let mail = makeItem(id: 9, pid: 90, appName: "Outlook", title: "Inbox")
        store.record([9: makeRasterPreview()], liveItems: [mail])
        let empty = makeRasterPreview(alpha: 0)
        let classifications = await PreviewCacheStore.classifyCapturedFrames([9: empty])
        store.record([9: empty], liveItems: [makeItem(id: 1, pid: 10)], classifications: classifications)
        try expectNil(store.hydrated(mail, liveItems: [mail]).preview)
        let minimized = makeItem(id: 9, pid: 90, appName: "Outlook", title: "Inbox",
            isMinimized: true, canCapturePreview: true)
        try expectNil(store.hydrated(minimized, liveItems: [minimized]).preview,
            "late transparency must clear the retained exact-window alias")
        let recreated = makeItem(id: 99, pid: 90, appName: "Outlook", title: "Inbox",
            isMinimized: true, canCapturePreview: true)
        try expectNil(store.hydrated(recreated, liveItems: [recreated]).preview,
            "late transparency must clear retained cross-ID aliases too")
        store.record([:], liveItems: [makeItem(id: 1, pid: 10)])
        store.prepareForSpaceChange()
        try expectNil(store.hydrated(minimized.withPreview(makeRasterPreview()), liveItems: [minimized]).preview,
            "an absent protected ID must also suppress embedded stale pixels")
        let fresh = makeRasterPreview()
        store.record([9: fresh], liveItems: [mail])
        try expect(store.hydrated(minimized, liveItems: [minimized]).preview === fresh,
            "a fresh usable capture must lift suppression")

        let bounded = PreviewCacheStore(capacity: 1)
        let old = makeRasterPreview()
        bounded.record([9: old], liveItems: [mail])
        bounded.record([9: empty], liveItems: [], classifications: classifications)
        bounded.record([10: empty], liveItems: [],
            classifications: PreviewFrameClassifications(fullyTransparentIDs: [10]))
        try expectNil(bounded.hydrated(minimized.withPreview(old), liveItems: [minimized]).preview,
            "evicting protection history must not authenticate embedded old pixels")
    }

    /// Review P3: captures of absent windows must not evict live rows first.
    @MainActor static func liveRowsOutrankAbsentRowsForCapacity() throws {
        let store = PreviewCacheStore(capacity: 3)
        let live = makeItem(id: 1, pid: 10, title: "Live")
        store.record([1: makeRasterPreview()], liveItems: [live])
        let transient = (2...4).map { makeItem(id: UInt32($0), pid: Int32(10 + $0), title: "T\($0)") }
        for item in transient {
            store.record([item.windowID: makeRasterPreview()], liveItems: [live, item])
        }
        try expect(store.hydrated(live, liveItems: [live]).preview != nil, "live row kept its slot")
        try expectNil(store.hydrated(transient[0], liveItems: [transient[0]]).preview, "oldest absent row evicted")

        // A scope round trip can make a returning live row older than absent
        // rows. Promote it BEFORE a fresh capture fills an already-full cache.
        let returning = PreviewCacheStore(capacity: 3)
        let a = makeItem(id: 1, pid: 10), b = makeItem(id: 2, pid: 20)
        let c = makeItem(id: 3, pid: 30), d = makeItem(id: 4, pid: 40)
        returning.record([1: makeRasterPreview()], liveItems: [a])
        returning.record([2: makeRasterPreview()], liveItems: [b])
        returning.record([3: makeRasterPreview()], liveItems: [c])
        returning.record([4: makeRasterPreview()], liveItems: [a, d])
        try expect(returning.hydrated(a, liveItems: [a, d]).preview != nil, "returning live row kept")
        try expectNil(returning.hydrated(b, liveItems: [b]).preview, "oldest absent row evicted first")
    }

    @MainActor static func concretePixelsBoundedByCapacity() throws {
        let store = PreviewCacheStore(capacity: 3)
        let items = (1...5).map { makeItem(id: UInt32($0), pid: Int32(100 + $0), title: "W\($0)") }
        for item in items {
            store.record([item.windowID: makeRasterPreview()], liveItems: [item])
        }
        let survivors = items.filter { store.hydrated($0, liveItems: [$0]).preview != nil }.map(\.windowID)
        try expectEqual(survivors, [3, 4, 5])
    }

    @MainActor static func signatureFallback() throws {
        let store = PreviewCacheStore()
        let original = makeItem(id: 1, pid: 100, appName: "App", title: "Doc")
        let img = NSImage(size: .init(width: 4, height: 4))
        store.record([1: img], liveItems: [original])

        // The window has been recreated with a new windowID (2) but same pid +
        // title; the signature path should still produce a preview.
        let respawned = makeItem(id: 2, pid: 100, appName: "App", title: "Doc")
        let result = store.hydrated(respawned, liveItems: [respawned])
        try expect(result.preview === img)
    }

    @MainActor static func applicationFallbackRequiresExactRetainedEvidence() throws {
        let store = PreviewCacheStore()
        let original = makeItem(
            id: 1,
            pid: 100,
            appName: "Example",
            title: "Document",
            bundleIdentifier: "com.example.app"
        )
        let image = NSImage(size: .init(width: 4, height: 4))
        store.record([original.id: image], liveItems: [original])

        var fallback = makeItem(
            id: SyntheticApplicationID.make(
                pid: original.pid,
                bundleIdentifier: original.bundleIdentifier,
                appName: original.appName
            ),
            pid: original.pid,
            appName: original.appName,
            title: "",
            canCapturePreview: false,
            bundleIdentifier: original.bundleIdentifier
        )

        try expectNil(store.hydrated(fallback, liveItems: [fallback]).preview)
        store.prepareForSpaceChange()
        fallback.retainedPreviewKey = .init(windowID: original.id, ownerPID: original.pid, sourceSize: CGSize(width: 1200, height: 900))
        let shown = store.hydrated(fallback, liveItems: [fallback])
        try expect(shown.preview === image)
        try expect(shown.isApplicationFallback && !shown.canCapturePreview)
        try expect(shown.actionTarget.windowID == fallback.id)
        var changed = shown.withFrontmostState(true)
        try expect(changed.retainedPreviewKey == fallback.retainedPreviewKey)
        changed.retainedPreviewKey = .init(windowID: original.id, ownerPID: 999, sourceSize: CGSize(width: 1200, height: 900))
        try expect(!changed.hasSameScannedState(as: shown.withFrontmostState(true)))
        try expectNil(store.hydrated(changed, liveItems: [changed]).preview)
        changed.retainedPreviewKey = .init(windowID: 2, ownerPID: original.pid, sourceSize: CGSize(width: 1200, height: 900))
        try expectNil(store.hydrated(changed, liveItems: [changed]).preview)
        changed.retainedPreviewKey = nil
        try expectNil(store.hydrated(changed, liveItems: [changed]).preview)
        store.removeAll()
        try expectNil(store.hydrated(shown, liveItems: [shown]).preview)
    }

    @MainActor static func minimizedExactSignatureSurvivesVisiblePrune() throws {
        let store = PreviewCacheStore()
        let original = makeItem(
            id: 1,
            pid: 100,
            appName: "Claude",
            title: "Chat",
            bundleIdentifier: "com.anthropic.claude"
        )
        let other = makeItem(id: 2, pid: 200, appName: "Notes", title: "Note")
        let img = NSImage(size: .init(width: 4, height: 4))
        let otherImg = NSImage(size: .init(width: 4, height: 4))
        store.record([1: img], liveItems: [original])

        // A later visible-only capture no longer contains the minimized window.
        // The normal live caches prune it, but the exact recent signature remains
        // available for the AX-minimized row.
        store.record([2: otherImg], liveItems: [other])

        let minimized = makeItem(
            id: 99,
            pid: 100,
            appName: "Claude",
            title: "Chat",
            isMinimized: true,
            canCapturePreview: true,
            bundleIdentifier: "com.anthropic.claude"
        )
        let result = store.hydrated(minimized, liveItems: [other, minimized])
        try expect(result.preview === img)
    }

    @MainActor static func minimizedWindowServerIDHydratesDuringVisibilityTransition() throws {
        let store = PreviewCacheStore()
        let visible = makeItem(
            id: 4561,
            pid: 67035,
            appName: "Microsoft Excel",
            title: "Book",
            bundleIdentifier: "com.microsoft.Excel"
        )
        let preview = NSImage(size: .init(width: 4, height: 4))
        store.record([visible.id: preview], liveItems: [visible])

        let minimized = makeItem(
            id: visible.id,
            pid: visible.pid,
            appName: visible.appName,
            title: visible.title,
            isMinimized: true,
            canCapturePreview: true,
            bundleIdentifier: visible.bundleIdentifier
        )

        // During minimize animation, current-Space CG data may still contain the
        // visible row while AX already reports the same WindowServer ID minimized.
        let result = store.hydrated(minimized, liveItems: [visible, minimized])
        try expect(result.preview === preview)
    }

    @MainActor static func minimizedWindowServerIDSurvivesTitleChangeAndVisiblePrune() throws {
        let store = PreviewCacheStore()
        let visible = makeItem(
            id: 13_228,
            pid: 36_743,
            appName: "ChatGPT",
            title: "ChatGPT - Work",
            bundleIdentifier: "com.openai.chat"
        )
        let preview = NSImage(size: .init(width: 4, height: 4))
        store.record([visible.id: preview], liveItems: [visible])

        // A visible-only warmup after minimization prunes the normal live keys.
        // The AX row can expose a different title, but the real WindowServer ID
        // and owning process still identify the exact same live window.
        let other = makeItem(id: 2, pid: 200, appName: "Notes", title: "Note")
        store.record([2: NSImage(size: .init(width: 4, height: 4))], liveItems: [other])
        let minimized = makeItem(
            id: visible.id,
            pid: visible.pid,
            appName: visible.appName,
            title: "ChatGPT",
            isMinimized: true,
            canCapturePreview: true,
            bundleIdentifier: visible.bundleIdentifier
        )

        let result = store.hydrated(minimized, liveItems: [other, minimized])
        try expect(result.preview === preview)
    }

    @MainActor static func minimizedReusedWindowServerIDDoesNotCrossProcesses() throws {
        let store = PreviewCacheStore()
        let original = makeItem(
            id: 9_001,
            pid: 100,
            appName: "Example",
            title: "Original",
            bundleIdentifier: "com.example.app"
        )
        store.record([original.id: NSImage(size: .init(width: 4, height: 4))], liveItems: [original])

        let other = makeItem(id: 2, pid: 200, appName: "Notes", title: "Note")
        store.record([2: NSImage(size: .init(width: 4, height: 4))], liveItems: [other])
        let reusedByRelaunchedProcess = makeItem(
            id: original.id,
            pid: 101,
            appName: original.appName,
            title: "Relaunched",
            isMinimized: true,
            canCapturePreview: true,
            bundleIdentifier: original.bundleIdentifier
        )

        try expectNil(store.hydrated(reusedByRelaunchedProcess, liveItems: [other, reusedByRelaunchedProcess]).preview)
    }

    @MainActor static func redactedMinimizedDoesNotHydrateRetainedPreview() throws {
        let store = PreviewCacheStore()
        let original = makeItem(
            id: 1,
            pid: 100,
            appName: "Mail",
            title: "Private Subject",
            bundleIdentifier: "com.apple.mail"
        )
        let img = NSImage(size: .init(width: 4, height: 4))
        store.record([1: img], liveItems: [original])

        let minimized = makeItem(
            id: 99,
            pid: 100,
            appName: "Mail",
            title: "Private Subject",
            isMinimized: true,
            canCapturePreview: false,
            isTitleRedacted: true,
            bundleIdentifier: "com.apple.mail"
        )

        let result = store.hydrated(minimized, liveItems: [minimized])
        try expectNil(result.preview)
        try expectEqual(result.displayTitle, "Mail")
        try expectEqual(result.title, "Private Subject")
    }

    @MainActor static func nonMinimizedDoesNotUseRetainedPrunedPreview() throws {
        let store = PreviewCacheStore()
        let original = makeItem(
            id: 1,
            pid: 100,
            appName: "Claude",
            title: "Chat",
            bundleIdentifier: "com.anthropic.claude"
        )
        let other = makeItem(id: 2, pid: 200, appName: "Notes", title: "Note")
        store.record([1: NSImage(size: .init(width: 4, height: 4))], liveItems: [original])
        store.record([2: NSImage(size: .init(width: 4, height: 4))], liveItems: [other])

        let recreatedVisible = makeItem(
            id: 99,
            pid: 100,
            appName: "Claude",
            title: "Chat",
            isMinimized: false,
            bundleIdentifier: "com.anthropic.claude"
        )
        let result = store.hydrated(recreatedVisible, liveItems: [other, recreatedVisible])
        try expectNil(result.preview)
    }

    @MainActor static func minimizedDuplicateExactSignatureDoesNotGuess() throws {
        let store = PreviewCacheStore()
        let original = makeItem(
            id: 1,
            pid: 100,
            appName: "Terminal",
            title: "shell",
            bundleIdentifier: "com.apple.Terminal"
        )
        let img = NSImage(size: .init(width: 4, height: 4))
        store.record([1: img], liveItems: [original])

        let firstMinimized = makeItem(
            id: 99,
            pid: 100,
            appName: "Terminal",
            title: "shell",
            isMinimized: true,
            canCapturePreview: true,
            isTitleRedacted: false,
            bundleIdentifier: "com.apple.Terminal"
        )
        let secondMinimized = makeItem(
            id: 100,
            pid: 100,
            appName: "Terminal",
            title: "shell",
            isMinimized: true,
            canCapturePreview: true,
            isTitleRedacted: false,
            bundleIdentifier: "com.apple.Terminal"
        )

        let liveItems = [firstMinimized, secondMinimized]
        try expectNil(store.hydrated(firstMinimized, liveItems: liveItems).preview)
        try expectNil(store.hydrated(secondMinimized, liveItems: liveItems).preview)
    }

    @MainActor static func minimizedRetainedPreviewExpires() throws {
        var currentDate = Date(timeIntervalSince1970: 0)
        let store = PreviewCacheStore(retainedPreviewMaxAge: 10, now: { currentDate })
        let original = makeItem(
            id: 1,
            pid: 100,
            appName: "Claude",
            title: "Chat",
            bundleIdentifier: "com.anthropic.claude"
        )
        let other = makeItem(id: 2, pid: 200, appName: "Notes", title: "Note")
        store.record([1: NSImage(size: .init(width: 4, height: 4))], liveItems: [original])
        store.record([2: NSImage(size: .init(width: 4, height: 4))], liveItems: [other])

        currentDate = Date(timeIntervalSince1970: 11)
        let minimized = makeItem(
            id: 99,
            pid: 100,
            appName: "Claude",
            title: "Chat",
            isMinimized: true,
            canCapturePreview: true,
            bundleIdentifier: "com.anthropic.claude"
        )

        try expectNil(store.hydrated(minimized, liveItems: [other, minimized]).preview)
    }

    @MainActor static func singleWindowAppIdentityFallback() throws {
        let store = PreviewCacheStore()
        let original = makeItem(
            id: 1,
            pid: 200,
            appName: "Ghostty",
            title: "shell",
            bundleIdentifier: "com.mitchellh.ghostty"
        )
        let img = NSImage(size: .init(width: 4, height: 4))
        store.record([1: img], liveItems: [original])

        let recreated = makeItem(
            id: 20,
            pid: 200,
            appName: "Ghostty",
            title: "vim",
            bundleIdentifier: "com.mitchellh.ghostty"
        )
        let result = store.hydrated(recreated, liveItems: [recreated])
        try expect(result.preview === img)
    }

    @MainActor static func multiWindowNoAppIdentityGuess() throws {
        let store = PreviewCacheStore()
        let original = makeItem(
            id: 1,
            pid: 200,
            appName: "Ghostty",
            title: "shell",
            bundleIdentifier: "com.mitchellh.ghostty"
        )
        let img = NSImage(size: .init(width: 4, height: 4))
        store.record([1: img], liveItems: [original])

        let a = makeItem(
            id: 20,
            pid: 200,
            appName: "Ghostty",
            title: "vim A",
            bundleIdentifier: "com.mitchellh.ghostty"
        )
        let b = makeItem(
            id: 21,
            pid: 200,
            appName: "Ghostty",
            title: "vim B",
            bundleIdentifier: "com.mitchellh.ghostty"
        )
        let liveItems = [a, b]
        try expectNil(store.hydrated(a, liveItems: liveItems).preview)
        try expectNil(store.hydrated(b, liveItems: liveItems).preview)
    }

    @MainActor static func relaunchedProcessDoesNotReuseAppPreview() throws {
        let store = PreviewCacheStore()
        let original = makeItem(
            id: 1,
            pid: 200,
            appName: "Ghostty",
            title: "secret shell",
            bundleIdentifier: "com.mitchellh.ghostty"
        )
        let img = NSImage(size: .init(width: 4, height: 4))
        store.record([1: img], liveItems: [original])

        let relaunched = makeItem(
            id: 20,
            pid: 201,
            appName: "Ghostty",
            title: "new shell",
            bundleIdentifier: "com.mitchellh.ghostty"
        )

        try expectNil(store.hydrated(relaunched, liveItems: [relaunched]).preview)
    }

    /// User resizes a window: same windowID, different bounds. The cache still
    /// hands back the previously-captured image so the tile has *something* to
    /// show while a fresh capture is in flight (replaces it on landing).
    @MainActor static func staleWhileRevalidate() throws {
        let store = PreviewCacheStore()
        let original = makeItem(id: 1, bounds: .init(x: 0, y: 0, width: 800, height: 600))
        let img = NSImage(size: .init(width: 4, height: 4))
        store.record([1: img], liveItems: [original])

        // Same windowID, but the window has been resized.
        let resized = makeItem(id: 1, bounds: .init(x: 0, y: 0, width: 1200, height: 900))
        let result = store.hydrated(resized, liveItems: [resized])
        try expect(result.preview === img, "expected stale image despite bounds drift")
    }

    @MainActor static func capacityEvictsSignature() throws {
        // Tiny capacity makes the test cheap and obvious.
        let store = PreviewCacheStore(capacity: 2)
        let a = makeItem(id: 1, pid: 1, title: "A")
        let b = makeItem(id: 2, pid: 2, title: "B")
        let c = makeItem(id: 3, pid: 3, title: "C")
        store.record([1: NSImage()], liveItems: [a, b, c])
        store.record([2: NSImage()], liveItems: [a, b, c])
        store.record([3: NSImage()], liveItems: [a, b, c])
        // capacity 2 — `a` should be evicted from both caches.
        try expectNil(store.hydrated(a, liveItems: [a, b, c]).preview)
        try expect(store.hydrated(b, liveItems: [a, b, c]).preview != nil)
        try expect(store.hydrated(c, liveItems: [a, b, c]).preview != nil)
    }

    @MainActor static func transparentFrameClearsCachedAndEmbeddedPreview() async throws {
        let empty = makeRasterPreview(alpha: 0)
        try expect(PreviewCacheStore.frameQuality(empty) != .usable, "Transparent pixels are not a usable preview")
        let classifications = await PreviewCacheStore.classifyCapturedFrames([1: empty])
        let item = makeItem(id: 1)
        let store = PreviewCacheStore()
        try expect(store.record([1: empty], liveItems: [item], classifications: classifications).isEmpty)
        try expectNil(store.hydrated(item, liveItems: [item]).preview)
        let good = makeRasterPreview()
        store.record([1: good], liveItems: [item])
        try expect(store.record([1: empty], liveItems: [item], classifications: classifications).isEmpty)
        try expectNil(store.hydrated(item.withPreview(good), liveItems: [item]).preview,
            "Transparent capture must clear stale embedded images as well as every cache key")
        store.record([1: good], liveItems: [item])
        try expect(store.hydrated(item, liveItems: [item]).preview === good,
            "A later visible capture must restore normal previews")
    }

    @MainActor static func translucentContentRemainsUsable() throws {
        try expectEqual(PreviewCacheStore.frameQuality(makeRasterPreview(alpha: 128)), .usable)
        try expectEqual(PreviewCacheStore.frameQuality(makeRasterPreview(alpha: 1)), .usable)
        try expectEqual(PreviewCacheStore.frameQuality(makeRasterPreview(alpha: 0, singleVisiblePixel: true)), .usable,
            "Native-resolution confirmation must preserve detail missed by the small sample")
    }

    @MainActor static func windowIDReuseDoesNotCrossOwnerProcesses() throws {
        let store = PreviewCacheStore()
        let first = makeItem(id: 1, pid: 101)
        store.record([1: makeRasterPreview()], liveItems: [first])
        let reused = makeItem(id: 1, pid: 202)
        try expectNil(store.hydrated(reused, liveItems: [reused]).preview,
            "A retained image must belong to the same concrete window owner")
    }

    @MainActor static func mostlyWhiteDetection() throws {
        try expect(PreviewCacheStore.isMostlyWhite(solidImage(color: .white)))
        try expect(!PreviewCacheStore.isMostlyWhite(solidImage(color: .black)))
        try expect(!PreviewCacheStore.isMostlyWhite(solidImage(color: .systemBlue)))
    }

    @MainActor static func uniformBlackDetectionKeepsDarkDetailUsable() throws {
        try expect(PreviewCacheStore.isUniformlyBlack(solidImage(color: .black)))
        try expect(PreviewCacheStore.isUniformlyBlack(solidImage(color: NSColor(calibratedWhite: 0.01, alpha: 1))))
        try expect(!PreviewCacheStore.isUniformlyBlack(darkDetailedImage()))
        try expect(!PreviewCacheStore.isUniformlyBlack(solidImage(color: .white)))
    }

    @MainActor static func uniformBlackCaptureRemainsRejected() throws {
        let store = PreviewCacheStore()
        let item = makeItem(id: 1, appName: "Finder", bundleIdentifier: "com.apple.finder")
        let black = solidImage(color: .black)

        let first = store.record([1: black], liveItems: [item])
        let second = store.record([1: black], liveItems: [item])

        try expectNil(first[1])
        try expectNil(second[1])
        try expectNil(store.hydrated(item, liveItems: [item]).preview)
    }

    @MainActor static func uniformBlackCaptureDoesNotReplaceExistingPreview() throws {
        let store = PreviewCacheStore()
        let item = makeItem(id: 1, appName: "Finder", bundleIdentifier: "com.apple.finder")
        let good = darkDetailedImage()
        let black = solidImage(color: .black)

        _ = store.record([1: good], liveItems: [item])
        let accepted = store.record([1: black], liveItems: [item])

        try expectNil(accepted[1])
        try expect(store.hydrated(item, liveItems: [item]).preview === good)
    }

    @MainActor static func blankCaptureDoesNotReplaceExistingPreview() throws {
        let store = PreviewCacheStore()
        let item = makeItem(id: 1, appName: "TextEdit", bundleIdentifier: "com.apple.TextEdit")
        let good = solidImage(color: .systemBlue)
        let blank = solidImage(color: .white)

        let firstAccepted = store.record([1: good], liveItems: [item])
        try expect(firstAccepted[1] === good)

        let secondAccepted = store.record([1: blank], liveItems: [item])
        try expectNil(secondAccepted[1])
        try expect(store.hydrated(item, liveItems: [item]).preview === good)
    }

    @MainActor static func blankCaptureIsRejectedWithoutExistingPreview() throws {
        let store = PreviewCacheStore()
        let item = makeItem(id: 1, appName: "TextEdit", bundleIdentifier: "com.apple.TextEdit")
        let blank = solidImage(color: .white)

        let accepted = store.record([1: blank], liveItems: [item])

        try expectNil(accepted[1])
        try expectNil(store.hydrated(item, liveItems: [item]).preview)
    }

    @MainActor static func blankStormRejectsMostlyWhiteBatch() throws {
        let store = PreviewCacheStore()
        let a = makeItem(id: 1, appName: "Notes", bundleIdentifier: "com.apple.Notes")
        let b = makeItem(id: 2, appName: "Finder", bundleIdentifier: "com.apple.finder")
        let c = makeItem(id: 3, appName: "Mail", bundleIdentifier: "com.apple.mail")

        let accepted = store.record(
            [
                1: solidImage(color: .white),
                2: solidImage(color: .white),
                3: solidImage(color: .white)
            ],
            liveItems: [a, b, c]
        )

        try expect(accepted.isEmpty)
        try expectNil(store.hydrated(a, liveItems: [a, b, c]).preview)
        try expectNil(store.hydrated(b, liveItems: [a, b, c]).preview)
        try expectNil(store.hydrated(c, liveItems: [a, b, c]).preview)
    }

    @MainActor static func singleWhiteNonSafariCaptureIsRejected() throws {
        let store = PreviewCacheStore()
        let item = makeItem(id: 1, appName: "TextEdit", bundleIdentifier: "com.apple.TextEdit")
        let blank = solidImage(color: .white)

        let accepted = store.record([1: blank], liveItems: [item])

        try expectNil(accepted[1])
        try expectNil(store.hydrated(item, liveItems: [item]).preview)
    }

    /// A window that is genuinely white reproduces white on every capture, so
    /// the second consecutive white frame is accepted as real content rather
    /// than re-deferred forever.
    @MainActor static func whiteCaptureAcceptedOnSecondSighting() throws {
        let store = PreviewCacheStore()
        let item = makeItem(id: 1, appName: "TextEdit", bundleIdentifier: "com.apple.TextEdit")
        let white = solidImage(color: .white)

        let first = store.record([1: white], liveItems: [item])
        try expectNil(first[1])
        try expectNil(store.hydrated(item, liveItems: [item]).preview)

        let second = store.record([1: white], liveItems: [item])
        try expect(second[1] === white)
        try expect(store.hydrated(item, liveItems: [item]).preview === white)
    }

    @MainActor static func whiteCaptureReplacesOldPreviewOnSecondSighting() throws {
        let store = PreviewCacheStore()
        let item = makeItem(id: 1, appName: "TextEdit", bundleIdentifier: "com.apple.TextEdit")
        let oldPreview = solidImage(color: .systemBlue)
        let white = solidImage(color: .white)

        _ = store.record([1: oldPreview], liveItems: [item])
        let firstWhite = store.record([1: white], liveItems: [item])
        try expectNil(firstWhite[1])
        try expect(store.hydrated(item, liveItems: [item]).preview === oldPreview)

        let secondWhite = store.record([1: white], liveItems: [item])
        try expect(secondWhite[1] === white)
        try expect(store.hydrated(item, liveItems: [item]).preview === white)
    }

    /// A good capture between two white frames resets the deferral, so a later
    /// white frame is treated as a fresh transient blank (and the good preview
    /// is never overwritten).
    @MainActor static func whiteDeferralResetsAfterGoodCapture() throws {
        let store = PreviewCacheStore()
        let item = makeItem(id: 1, appName: "TextEdit", bundleIdentifier: "com.apple.TextEdit")
        let white = solidImage(color: .white)
        let good = solidImage(color: .systemBlue)

        _ = store.record([1: white], liveItems: [item])      // first white deferred
        _ = store.record([1: good], liveItems: [item])       // good preview cached, deferral cleared
        let afterGood = store.record([1: white], liveItems: [item])  // white must not replace good

        try expectNil(afterGood[1])
        try expect(store.hydrated(item, liveItems: [item]).preview === good)
    }

    @MainActor static func invalidateDropsCachedPreviewAcrossAllKeys() throws {
        let store = PreviewCacheStore()
        let original = makeItem(
            id: 1,
            pid: 100,
            appName: "Safari",
            title: "Tab A",
            bundleIdentifier: "com.apple.Safari"
        )
        let img = NSImage(size: .init(width: 4, height: 4))
        store.record([1: img], liveItems: [original])

        let recreated = makeItem(
            id: 2,
            pid: 100,
            appName: "Safari",
            title: "Tab A",
            bundleIdentifier: "com.apple.Safari"
        )
        try expect(store.hydrated(recreated, liveItems: [recreated]).preview === img)

        store.invalidate([original])

        try expectNil(store.hydrated(original, liveItems: [original]).preview)
        try expectNil(store.hydrated(recreated, liveItems: [recreated]).preview)
    }

    private static func solidImage(color: NSColor) -> NSImage {
        let image = NSImage(size: NSSize(width: 16, height: 16))
        image.lockFocus()
        color.setFill()
        NSRect(x: 0, y: 0, width: 16, height: 16).fill()
        image.unlockFocus()
        return image
    }

    private static func darkDetailedImage() -> NSImage {
        let image = solidImage(color: .black)
        image.lockFocus()
        NSColor(calibratedWhite: 0.35, alpha: 1).setFill()
        NSRect(x: 4, y: 4, width: 8, height: 8).fill()
        image.unlockFocus()
        return image
    }
}
