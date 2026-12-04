import CoreGraphics
import Foundation
@testable import SwitchBladeCore

/// Separates three facts the old result conflated: the selected row, the AX
/// element matched for it, and the window that finally has focus. Candidates
/// and focus samples are injected; the real decision, evidence, focus polling
/// and classification code runs. No native AX or window activation happens.
enum ActivationVerificationTests {

    static let all: [(String, @MainActor () async throws -> Void)] = [
        ("ActivationVerification/exactIDDisambiguates14OverlappingWindows", exactIDDisambiguatesOverlaps),
        ("ActivationVerification/activationResetRestoresOnlyRetainedExactWindow", activationResetRestoresExactWindow),
        ("ActivationVerification/ambiguousOverlapDoesNotActivateFirstSibling", ambiguousOverlapDoesNotActivateFirstSibling),
        ("ActivationVerification/contradictedTitleDoesNotRaiseOrActivate", contradictedTitleDoesNotRaiseOrActivate),
        ("ActivationVerification/unidentifiedSingleRow_fallsBackToApplication", unidentifiedSingleRowFallsBack),
        ("ActivationVerification/accessibilityUnavailable_fallsBackToApplication", accessibilityUnavailableFallsBack),
        ("ActivationVerification/unidentifiedMultiRow_skipsActivationWithReason", unidentifiedMultiRowSkipsActivation),
        ("ActivationVerification/windowIdentitySymbol_resolves", windowIdentitySymbolResolves),
        ("ActivationVerification/uniqueMatchFocused_isSelectedTarget", uniqueMatchFocusedIsSelectedTarget),
        ("ActivationVerification/siblingFocused_listedSiblingFails", siblingFocusedListedSiblingFails),
        ("ActivationVerification/raise_contradictedSiblingIsRejectedBeforeFocus", matchedSiblingFocusIsNotIdentityProof),
        ("ActivationVerification/synthetic_titleTakeoverRemainsUndetected", titleTakeoverRemainsUndetected),
        ("ActivationVerification/raise_closestFrameGuessIsNotRaised", closestFrameGuessIsNotRaised),
        ("ActivationVerification/raise_untitledGuessIsNotRaised", untitledGuessIsNotRaised),
        ("ActivationVerification/boundedCandidateScan_isWeakEvidence", boundedCandidateScanIsWeak),
        ("ActivationVerification/unreadableCandidateTitle_isWeakEvidence", unreadableCandidateTitleIsWeak),
        ("ActivationVerification/evidence_closestFrameAndFirstCandidateAreNeverUnique", closestFrameAndFirstCandidateAreNeverUnique),
        ("ActivationVerification/evidence_duplicateTitleNeedsUniqueFrame", duplicateTitleNeedsUniqueFrame),
        ("ActivationVerification/evidence_untitledNeedsUniqueReadableFrame", untitledNeedsUniqueReadableFrame),
        ("ActivationVerification/unknownFocus_isNeitherMismatchNorSuccess", unknownFocusIsNeitherMismatchNorSuccess),
        ("ActivationVerification/axTargetingFailure_skipsFocusObservation", axTargetingFailureSkipsFocusObservation),
        ("ActivationVerification/closedTarget_isNotSubstituted", closedTargetIsNotSubstituted),
        ("ActivationVerification/focusBudget_exhaustsWithoutRetryingActions", focusBudgetExhausts),
        ("ActivationVerification/focusBudget_acceptsLateMatchedFocus", focusBudgetAcceptsLateFocus),
        ("ActivationVerification/sameApp_verifiesWithoutActivationNotification", sameAppVerifies),
        ("ActivationVerification/userLeftDuringVerification_isNotSelectedTarget", userLeftDuringVerification),
        ("ActivationVerification/diagnostics_separateFactsWithoutTitles", diagnosticsSeparateFacts),
        ("ActivationVerification/store_applicationOnlyDoesNotRememberIntendedWindow", storeApplicationOnlyDoesNotRemember),
        ("ActivationVerification/store_sameAppSiblingFocusKeepsRanks", storeSameAppApplicationOnlyKeepsRanks),
        ("ActivationVerification/store_targetCarriesRowCountAndPermission", storeTargetCarriesRowCountAndPermission),
        ("ActivationVerification/store_verifiedSelectionIsRemembered", storeVerifiedSelectionIsRemembered),
        ("ActivationVerification/store_onlySelectedWindowsSheetCompletesSwitch", storeOnlySelectedWindowsSheetCompletesSwitch),
        ("ActivationVerification/store_lateVerifiedResultCannotOverrideNewerFocus", storeLateVerifiedResultCannotOverrideNewerFocus),
        ("ActivationVerification/store_dispatchSeparatesQueueAndExecution", storeDispatchSeparatesQueueAndExecution),
        ("ActivationVerification/store_returnToSourceBeforeCompletionIsNotOverridden", storeReturnToSourceIsNotOverridden),
        ("ActivationVerification/store_oneCorrelationIDSpansRequestVerificationAndDispatch", storeOneCorrelationID)
    ]

    // MARK: - Fixtures

    private static let frameA = CGRect(x: 0, y: 0, width: 800, height: 600)
    private static let frameB = CGRect(x: 400, y: 300, width: 800, height: 600)

    /// Legacy title/frame candidate. Production reads these attributes only
    /// for synthetic minimized rows, so pair it with `syntheticTarget`.
    private static func candidate(_ title: String?, _ frame: CGRect?) -> WindowActivator.WindowMatchCandidate {
        WindowActivator.WindowMatchCandidate(title: title, frame: frame, isMain: false, isFocused: false)
    }

    /// Production shape for a concrete row: identity only, no title/frame.
    private static func window(_ id: CGWindowID) -> WindowActivator.WindowMatchCandidate {
        WindowActivator.WindowMatchCandidate(title: nil, frame: nil, isMain: false, isFocused: false, windowID: id)
    }

    private static func sample(active: Bool = true, error: Int32 = 0, matched: Bool?) -> WindowActivator.MatchedElementFocusSample {
        WindowActivator.MatchedElementFocusSample(
            targetApplicationActive: active, focusedWindowError: error, focusedWindowIsMatchedElement: matched
        )
    }

    /// `focusedIndex` is the candidate that really holds focus; the activator
    /// only learns whether it equals the element it matched.
    private static func activator(
        candidates: [WindowActivator.WindowMatchCandidate],
        total: Int? = nil,
        focusedIndex: Int?,
        active: Bool = true,
        focusError: Int32 = 0,
        applicationActivated: Bool = true,
        alreadyActive: Bool = false,
        activationCalls: LockedValue<Int>? = nil,
        budget: TimeInterval = 0.03
    ) -> WindowActivator {
        WindowActivator(
            activateApplicationOverride: { _ in
                activationCalls?.withValue { $0 += 1 }
                return applicationActivated
            },
            isApplicationActiveOverride: { _ in alreadyActive },
            matchCandidatesOverride: { _ in (candidates, total ?? candidates.count) },
            focusSampleOverride: { _, matchedIndex in
                guard let focusedIndex else { return sample(active: active, error: focusError, matched: nil) }
                return sample(active: active, matched: matchedIndex == focusedIndex)
            },
            focusObservationBudgetSeconds: budget,
            focusObservationIntervalSeconds: 0.005
        )
    }

    private static func target(title: String = "A", bounds: CGRect = frameA,
                               pid: pid_t = 200, frontmost: Bool = false,
                               rows: Int? = nil, accessibilityUnavailable: Bool = false) -> WindowActionTarget {
        var target = makeItem(id: 2, pid: pid, title: title, isFrontmostApp: frontmost, bounds: bounds).actionTarget
        target.applicationRowCount = rows
        target.accessibilityUnavailable = accessibilityUnavailable
        return target
    }

    /// Minimized row without a concrete WindowServer ID: title/frame evidence.
    private static func syntheticTarget(title: String = "A", bounds: CGRect = frameA) -> WindowActionTarget {
        makeItem(id: SyntheticWindowID.make(pid: 200, index: 0, title: title), pid: 200,
                 title: title, bounds: bounds).actionTarget
    }

    /// Captures the activator's own verification row for one action.
    @MainActor private static func verificationFields(
        _ body: () -> Void
    ) -> [String: PerformanceMetricValue]? {
        let captured = LockedValue<[String: PerformanceMetricValue]?>(nil)
        let previous = PerformanceDiagnostics.testObserver.value
        PerformanceDiagnostics.testObserver.value = { event, fields in
            previous?(event, fields)
            if event == "activation_verification" { captured.value = fields }
        }
        defer { PerformanceDiagnostics.testObserver.value = previous }
        body()
        return captured.value
    }

    private static func string(_ fields: [String: PerformanceMetricValue]?, _ key: String) -> String? {
        guard case .string(let value)? = fields?[key] else { return nil }
        return value
    }

    private static func bool(_ fields: [String: PerformanceMetricValue]?, _ key: String) -> Bool? {
        guard case .bool(let value)? = fields?[key] else { return nil }
        return value
    }

    private static func int(_ fields: [String: PerformanceMetricValue]?, _ key: String) -> Int? {
        guard case .int(let value)? = fields?[key] else { return nil }
        return value
    }

    // MARK: - Activator classification

    @MainActor static func exactIDDisambiguatesOverlaps() throws {
        let candidates = (1...14).map { id in
            WindowActivator.WindowMatchCandidate(title: nil, frame: frameA, isMain: id == 1,
                                                isFocused: id == 1, windowID: UInt32(id))
        }
        let activator = activator(candidates: candidates, focusedIndex: 11)
        let item = makeItem(id: 12, pid: 200, title: "Changed title", bounds: frameB).actionTarget
        var result: WindowActivationResult?
        let fields = verificationFields { result = activator.activateWithResult(item) }
        try expectEqual(result, .selectedTarget)
        try expectEqual(string(fields, "match_evidence_basis"), "window-id")
        try expectNil(WindowActivator.bestMatchDecision(for: target(), candidates: [candidates[0]], requireWindowIdentity: true),
                      "a sibling ID must not fall back to a frame or title")
        try expectNil(WindowActivator.bestMatchDecision(for: target(), candidates: [candidate("A", frameA)], requireWindowIdentity: true),
                      "unavailable native identity fails closed")
    }

    @MainActor static func activationResetRestoresExactWindow() throws {
        for restored in [true, false] {
            let calls = LockedValue(0)
            let candidates = [WindowActivator.WindowMatchCandidate(title: nil, frame: frameA, isMain: false,
                                                                  isFocused: false, windowID: 2)]
            let activator = WindowActivator(
                activateApplicationOverride: { _ in true }, isApplicationActiveOverride: { _ in false },
                matchCandidatesOverride: { _ in (candidates, 1) },
                focusSampleOverride: { _, _ in sample(matched: restored && calls.value == 1) },
                restoreFocusOverride: { item, index in
                    calls.withValue { $0 += 1 }
                    return restored && index == 0 && item.id == 2
                }, focusObservationBudgetSeconds: 0
            )
            let result = activator.activateWithResult(target())
            try expectEqual(calls.value, 1, "one correction, never an action loop")
            try expectEqual(result, restored ? .selectedTarget : .failed)
        }
    }

    @MainActor static func ambiguousOverlapDoesNotActivateFirstSibling() throws {
        for title in ["", "Shared"] {
            let calls = LockedValue(0)
            let candidates = (0..<14).map { _ in candidate(title.isEmpty ? nil : title, frameA) }
            let activator = activator(candidates: candidates, focusedIndex: 0, activationCalls: calls)
            var result: WindowActivationResult?
            let fields = verificationFields { result = activator.activateWithResult(syntheticTarget(title: title)) }
            try expectEqual(bool(fields, "raise_withheld"), true, "overlapping siblings have no unique identity")
            try expectEqual(calls.value, 0, "app activation would expose an arbitrary sibling")
            try expectEqual(result, .failed, "keep the selection recoverable instead of opening a sibling")
        }
        // Concrete row absent from 14 listed sibling IDs: nothing to raise.
        let calls = LockedValue(0)
        let siblings = activator(candidates: (10..<24).map { window(CGWindowID($0)) }, focusedIndex: 0,
                                 activationCalls: calls)
        try expectEqual(siblings.activateWithResult(target(rows: 15)), .failed)
        try expectEqual(calls.value, 0)
    }

    @MainActor static func contradictedTitleDoesNotRaiseOrActivate() throws {
        let calls = LockedValue(0)
        let activator = activator(candidates: [candidate("Other", frameA)], focusedIndex: 0, activationCalls: calls)
        var result: WindowActivationResult?
        let fields = verificationFields { result = activator.activateWithResult(syntheticTarget(title: "Selected")) }
        try expectEqual(bool(fields, "raise_withheld"), true)
        try expectEqual(calls.value, 0)
        try expectEqual(result, .failed)
    }

    /// Single listed row: app activation cannot expose an unselected listed
    /// sibling, so an unidentified target keeps the pre-identity app switch.
    @MainActor static func unidentifiedSingleRowFallsBack() throws {
        for candidates in [[WindowActivator.WindowMatchCandidate](), [window(9)]] {
            let calls = LockedValue(0)
            let activator = activator(candidates: candidates, focusedIndex: 0, activationCalls: calls)
            var result: WindowActivationResult?
            let fields = verificationFields { result = activator.activateWithResult(target(rows: 1)) }
            try expectEqual(calls.value, 1)
            try expectEqual(result, .applicationOnly)
            try expectEqual(string(fields, "result_reason"), "ax-targeting-failed")
            try expectEqual(bool(fields, "application_fallback_allowed"), true)
        }
    }

    /// Without Accessibility no window identity can exist; failing closed would
    /// make every row unreachable, so the app-level switch remains.
    @MainActor static func accessibilityUnavailableFallsBack() throws {
        let calls = LockedValue(0)
        let activator = activator(candidates: [], focusedIndex: 0, activationCalls: calls)
        try expectEqual(activator.activateWithResult(target(rows: 3, accessibilityUnavailable: true)), .applicationOnly)
        try expectEqual(calls.value, 1)
    }

    @MainActor static func unidentifiedMultiRowSkipsActivation() throws {
        for rows in [nil, 2] as [Int?] {
            let calls = LockedValue(0)
            let activator = activator(candidates: [window(9)], focusedIndex: 0, activationCalls: calls)
            var result: WindowActivationResult?
            let fields = verificationFields { result = activator.activateWithResult(target(rows: rows)) }
            try expectEqual(calls.value, 0)
            try expectEqual(result, .failed)
            try expectEqual(string(fields, "result_reason"), "activation-skipped-ax-targeting-failed",
                            "the reason must not claim an activation that never ran")
            try expectEqual(string(fields, "legacy_result"), "activation-skipped")
            try expectEqual(bool(fields, "activation_attempted"), false)
        }
    }

    /// The real bridge, not an injected candidate list: a missing export would
    /// otherwise fail every concrete activate/close/snap with the suite green.
    static func windowIdentitySymbolResolves() throws {
        try expect(AXWindowIdentity.isAvailable, "_AXUIElementGetWindow is no longer exported")
    }

    @MainActor static func uniqueMatchFocusedIsSelectedTarget() throws {
        let activator = activator(candidates: [window(3), window(2)], focusedIndex: 1)
        var result: WindowActivationResult?
        let fields = verificationFields { result = activator.activateWithResult(target()) }
        try expectEqual(result, .selectedTarget)
        try expectEqual(string(fields, "match_evidence"), "unique")
        try expectEqual(string(fields, "match_evidence_basis"), "window-id")
        try expectEqual(string(fields, "matched_element_focus"), "matched-element-focused")
    }

    /// A listed sibling holding focus after the one correction is a visible
    /// wrong window: fail so the recovery panel stays. With one listed row the
    /// focused AX window is not a selectable alternative: app-level success.
    @MainActor static func siblingFocusedListedSiblingFails() throws {
        for (rows, expected) in [(2, WindowActivationResult.failed), (1, .applicationOnly)] {
            let activator = activator(candidates: [window(2), window(3)], focusedIndex: 1)
            var result: WindowActivationResult?
            let fields = verificationFields { result = activator.activateWithResult(target(rows: rows)) }
            try expectEqual(result, expected)
            try expectEqual(string(fields, "legacy_result"), "selected-target", "old rule reported this as exact success")
            try expectEqual(string(fields, "result_reason"), "matched-element-other-window-focused")
        }
    }

    /// Intended A, matched B, focused B. A was renamed and B sits exactly in
    /// A's old frame, so B is raised on direct frame evidence and really gets
    /// focus. That proves only that B got focus; the contradicted title keeps
    /// the result app-level. The old rule called this an exact selection.
    @MainActor static func matchedSiblingFocusIsNotIdentityProof() throws {
        let activator = activator(candidates: [candidate("X", frameB), candidate("B", frameA)], focusedIndex: 1)
        var result: WindowActivationResult?
        let fields = verificationFields { result = activator.activateWithResult(syntheticTarget(title: "A")) }
        try expectEqual(bool(fields, "raise_withheld"), true)
        try expectEqual(string(fields, "matched_element_focus"), "not-observed")
        try expectEqual(result, .failed, "contradicted identity must be rejected before any action")
    }

    /// Live shape from 2026-10-21: the selected row was absent from AXWindows,
    /// which listed one window with another title elsewhere on screen. The old
    /// matcher raised that sibling as "closest-frame-no-title".
    @MainActor static func closestFrameGuessIsNotRaised() throws {
        for candidates in [[candidate("B", frameB)],
                           [candidate("X", CGRect(x: 2000, y: 0, width: 300, height: 200)), candidate("B", frameB)]] {
            let samples = LockedValue(0)
            let activator = WindowActivator(
                activateApplicationOverride: { _ in true },
                matchCandidatesOverride: { _ in (candidates, candidates.count) },
                focusSampleOverride: { _, _ in samples.withValue { $0 += 1 }; return sample(matched: true) }
            )
            var result: WindowActivationResult?
            let fields = verificationFields { result = activator.activateWithResult(syntheticTarget(title: "A")) }
            try expectEqual(string(fields, "match_reason"), "closest-frame-no-title")
            try expectEqual(bool(fields, "raise_withheld"), true, "a guess must not be raised")
            try expectEqual(result, .failed, "several listed rows: activation could expose a sibling")
            try expectEqual(string(fields, "result_reason"), "activation-skipped-raise-withheld-title-not-found")
            try expectEqual(string(fields, "legacy_result"), "activation-skipped")
            try expectEqual(samples.value, 0, "nothing was raised, so there is no matched element to observe")
        }
    }

    @MainActor static func untitledGuessIsNotRaised() throws {
        let activator = activator(candidates: [candidate("X", frameB), candidate("Y", CGRect(x: 2000, y: 0, width: 300, height: 200))],
                                  focusedIndex: 0)
        var result: WindowActivationResult?
        let fields = verificationFields { result = activator.activateWithResult(syntheticTarget(title: "")) }
        try expectEqual(bool(fields, "raise_withheld"), true)
        try expectEqual(result, .failed)
    }

    /// Known limit: when sibling B takes over A's exact title, the match is
    /// unique by every attribute this data model has. Nothing here can tell
    /// B from A, so this stays an exact result. The test pins the limit; it
    /// does not claim B's focus identifies A.
    @MainActor static func titleTakeoverRemainsUndetected() throws {
        let candidates = [candidate("Renamed A", frameA), candidate("A", frameB)]
        let activator = activator(candidates: candidates, focusedIndex: 1)
        var result: WindowActivationResult?
        let fields = verificationFields { result = activator.activateWithResult(makeItem(id: SyntheticWindowID.make(pid: 200, index: 0, title: "A"), pid: 200, title: "A", bounds: frameA).actionTarget) }
        try expectEqual(string(fields, "match_evidence_basis"), "unique-title")
        try expectEqual(result, .selectedTarget, "documented blind spot: title takeover is not detectable")
    }

    @MainActor static func boundedCandidateScanIsWeak() throws {
        let candidates = [candidate("A", frameA)] + (1..<32).map { candidate("Other \($0)", frameB) }
        let activator = activator(candidates: candidates, total: 40, focusedIndex: 0)
        var result: WindowActivationResult?
        let fields = verificationFields { result = activator.activateWithResult(syntheticTarget()) }
        try expectEqual(result, .failed, "a unique title in a prefix is not unique in the app")
        try expectEqual(string(fields, "match_evidence_basis"), "candidate-scan-bounded")
        try expectEqual(bool(fields, "candidate_scan_bounded"), true)
    }

    @MainActor static func unreadableCandidateTitleIsWeak() throws {
        let activator = activator(candidates: [candidate("A", frameA), candidate(nil, frameB)], focusedIndex: 0)
        var result: WindowActivationResult?
        let fields = verificationFields { result = activator.activateWithResult(syntheticTarget()) }
        try expectEqual(result, .failed, "an unreadable title could be another A")
        try expectEqual(string(fields, "match_evidence_basis"), "candidate-title-unavailable")
    }

    static func closestFrameAndFirstCandidateAreNeverUnique() throws {
        let item = target(title: "A")
        let candidates = [candidate("X", frameA), candidate("Y", frameB)]
        for chosen in [0, 1] {
            try expect(!WindowActivator.matchEvidence(for: item, candidates: candidates, chosenIndex: chosen,
                                                      candidateScanIsComplete: true).isUnique)
        }
        // Without frames the old matcher falls back to the first candidate.
        let frameless = [candidate("X", nil), candidate("Y", nil)]
        try expectEqual(WindowActivator.bestMatchDecision(for: item, candidates: frameless)?.reason, "fallback-no-title")
        try expect(!WindowActivator.matchEvidence(for: item, candidates: frameless, chosenIndex: 0,
                                                  candidateScanIsComplete: true).isUnique)
        // A singleton is not proof either: enumeration can omit the real target.
        try expect(!WindowActivator.matchEvidence(for: item, candidates: [candidate("X", frameB)], chosenIndex: 0,
                                                  candidateScanIsComplete: true).isUnique)
    }

    static func duplicateTitleNeedsUniqueFrame() throws {
        let item = target(title: "Untitled")
        let unique = [candidate("Untitled", frameA), candidate("Untitled", frameB)]
        try expectEqual(WindowActivator.matchEvidence(for: item, candidates: unique, chosenIndex: 0,
                                                      candidateScanIsComplete: true),
                        .unique("unique-title-frame"))
        try expectEqual(WindowActivator.matchEvidence(for: item, candidates: unique, chosenIndex: 1,
                                                      candidateScanIsComplete: true),
                        .weak("decision-differs-from-evidence"))
        let stacked = [candidate("Untitled", frameA), candidate("Untitled", frameA)]
        try expectEqual(WindowActivator.matchEvidence(for: item, candidates: stacked, chosenIndex: 0,
                                                      candidateScanIsComplete: true),
                        .weak("duplicate-title-ambiguous"))
        let missingFrame = [candidate("Untitled", frameA), candidate("Untitled", nil)]
        try expectEqual(WindowActivator.matchEvidence(for: item, candidates: missingFrame, chosenIndex: 0,
                                                      candidateScanIsComplete: true),
                        .weak("candidate-frame-unavailable"))
    }

    static func untitledNeedsUniqueReadableFrame() throws {
        let item = target(title: "")
        try expectEqual(WindowActivator.matchEvidence(for: item, candidates: [candidate("X", frameA), candidate("Y", frameB)],
                                                      chosenIndex: 0, candidateScanIsComplete: true),
                        .unique("unique-untitled-frame"))
        try expectEqual(WindowActivator.matchEvidence(for: item, candidates: [candidate("X", frameA), candidate("Y", nil)],
                                                      chosenIndex: 0, candidateScanIsComplete: true),
                        .weak("candidate-frame-unavailable"))
        try expectEqual(WindowActivator.matchEvidence(for: item, candidates: [candidate("X", frameB)],
                                                      chosenIndex: 0, candidateScanIsComplete: true),
                        .weak("frame-not-found"))
    }

    /// Live Outlook shape: focused-window reads return cannotComplete (-25204)
    /// after a correct switch. Unreadable focus is not a wrong sibling, so the
    /// exact-ID target is app-level success and the panel must not return.
    @MainActor static func unknownFocusIsNeitherMismatchNorSuccess() throws {
        let activator = activator(candidates: [window(2), window(3)],
                                  focusedIndex: nil, focusError: -25204)
        var result: WindowActivationResult?
        let fields = verificationFields { result = activator.activateWithResult(target()) }
        try expectEqual(result, .applicationOnly)
        try expectEqual(string(fields, "matched_element_focus"), "unknown", "unreadable focus is not other-window")
        try expectEqual(string(fields, "result_reason"), "matched-element-unknown")
        try expectEqual(int(fields, "focused_window_error"), -25204)
    }

    @MainActor static func axTargetingFailureSkipsFocusObservation() throws {
        let samples = LockedValue(0)
        let activator = WindowActivator(
            raiseWindowOverride: { _ in false },
            activateApplicationOverride: { _ in true },
            focusSampleOverride: { _, _ in samples.withValue { $0 += 1 }; return sample(matched: true) }
        )
        var result: WindowActivationResult?
        let fields = verificationFields { result = activator.activateWithResult(target()) }
        try expectEqual(result, .failed)
        try expectEqual(samples.value, 0, "there is no matched element to observe")
        try expectEqual(string(fields, "matched_element_focus"), "not-observed")
    }

    @MainActor static func closedTargetIsNotSubstituted() throws {
        // The selected window closed: AX lists no window at all for the app.
        let open = activator(candidates: [], focusedIndex: 0)
        try expectEqual(open.activateWithResult(target()), .failed)
        let failed = activator(candidates: [], focusedIndex: 0, applicationActivated: false)
        try expectEqual(failed.activateWithResult(target()), .failed)
        // A different survivor is not the closed window, even if it gets focus.
        let survivor = activator(candidates: [window(3)], focusedIndex: 0)
        try expectEqual(survivor.activateWithResult(target()), .failed)
    }

    static func focusBudgetExhausts() throws {
        var clock: TimeInterval = 0
        var samples = 0
        let observation = WindowActivator.observeMatchedElementFocus(
            budgetSeconds: 0.15, intervalSeconds: 0.015,
            now: { clock }, wait: { clock += $0 },
            sample: { samples += 1; return sample(matched: false) }
        )
        try expectEqual(observation.outcome, .otherWindowFocused)
        try expect(observation.budgetExhausted)
        try expectLessThanOrEqual(observation.elapsedMs, 150.0)
        try expectEqual(samples, observation.samples)
        try expectGreaterThan(samples, 1)
    }

    static func focusBudgetAcceptsLateFocus() throws {
        var clock: TimeInterval = 0
        var samples = 0
        let observation = WindowActivator.observeMatchedElementFocus(
            budgetSeconds: 0.15, intervalSeconds: 0.015,
            now: { clock }, wait: { clock += $0 },
            sample: { samples += 1; return samples < 3 ? sample(error: -25212, matched: nil) : sample(matched: true) }
        )
        try expectEqual(observation.outcome, .focused)
        try expect(!observation.budgetExhausted)
        try expectEqual(observation.samples, 3, "stop at the first matched sample; no stability floor")
    }

    @MainActor static func sameAppVerifies() throws {
        // Same app, already active: no app activation call and no activation
        // notification. Only the focus check can tell the two outcomes apart.
        // An already-active app gets no corrective raise, so a focused listed
        // sibling stays a failure.
        for (focused, expected) in [(0, WindowActivationResult.selectedTarget), (1, .failed)] {
            let calls = LockedValue(0)
            let activator = activator(candidates: [window(2), window(3)],
                                      focusedIndex: focused, alreadyActive: true, activationCalls: calls)
            try expectEqual(activator.activateWithResult(target(pid: 100, frontmost: true)), expected)
            try expectEqual(calls.value, 0)
        }
    }

    @MainActor static func userLeftDuringVerification() throws {
        // Activation was confirmed, then another app took focus before the check.
        let activator = activator(candidates: [window(2), window(3)],
                                  focusedIndex: 0, active: false)
        var result: WindowActivationResult?
        let fields = verificationFields { result = activator.activateWithResult(target()) }
        try expectEqual(result, .applicationOnly)
        try expectEqual(string(fields, "matched_element_focus"), "target-application-inactive")
    }

    @MainActor static func diagnosticsSeparateFacts() throws {
        let secret = "Quarterly secret"
        let activator = activator(candidates: [window(2), window(3)], focusedIndex: 0)
        let fields = verificationFields { _ = activator.activateWithResult(target(title: secret)) } ?? [:]
        for key in ["window_id", "pid", "window_pid", "match_reason", "candidate_count", "candidate_total",
                    "candidate_scan_bounded", "match_evidence", "match_evidence_basis", "application_activated",
                    "matched_element_focus", "focus_verification_ms", "focus_samples", "result", "result_reason",
                    "legacy_result", "targeting_ms", "application_activation_ms", "activation_total_ms",
                    "activation_attempted", "application_fallback_allowed", "application_row_count",
                    "accessibility_unavailable", "focus_restored_after_activation"] {
            try expect(fields[key] != nil, "missing \(key)")
        }
        try expectLessThanOrEqual(fields.count, PerformanceDiagnostics.maximumFieldCount)
        for value in fields.values {
            if case .string(let text) = value { try expect(!text.contains(secret), "window title leaked") }
        }
    }

    // MARK: - Store result handling

    private final class Gate: @unchecked Sendable {
        let semaphore = DispatchSemaphore(value: 0)
    }

    @MainActor private static func makeStore(
        activator: WindowActivator, tracker: MRUTracker, catalog: MockWindowCatalog
    ) -> SwitcherStore {
        SwitcherStore(
            catalog: catalog, activator: activator, permissionService: MockPermissionService(),
            userDefaults: makeIsolatedUserDefaults(), mruTracker: tracker,
            focusedRankUpgradeDelayNanoseconds: 5_000_000_000,
            workspaceNotificationCenter: NotificationCenter(),
            initialFrontmostAppPID: 100, switchBladePID: 999
        )
    }

    @MainActor private static func commitAndWait(
        _ store: SwitcherStore, selecting id: CGWindowID,
        whileRunning: (() -> Void)? = nil, started: LockedValue<Bool>? = nil, gate: Gate? = nil
    ) async throws -> [String: PerformanceMetricValue] {
        let dispatched = LockedValue<[String: PerformanceMetricValue]?>(nil)
        let previous = PerformanceDiagnostics.testObserver.value
        PerformanceDiagnostics.testObserver.value = { event, fields in
            previous?(event, fields)
            if event == "selection_action_dispatch" || event == "selection_action_failed" || event == "window_action_superseded" { dispatched.value = fields }
        }
        defer { PerformanceDiagnostics.testObserver.value = previous }
        await openSwitcher(store)
        store.selectedID = id
        store.commitSelection()
        if let started, let gate {
            try await waitUntil { started.value }
            whileRunning?()
            gate.semaphore.signal()
        }
        try await waitUntil { dispatched.value != nil }
        return dispatched.value ?? [:]
    }

    /// `focusedIndex: nil` makes the focused window unreadable.
    private static func targetApp(focusedIndex: Int?) -> WindowActivator {
        activator(candidates: [window(2), window(3)], focusedIndex: focusedIndex, focusError: -25204)
    }

    private static let crossAppWindows: [WindowItem] = [
        makeItem(id: 1, pid: 100, title: "W1", isFrontmostApp: true, bounds: frameB, bundleIdentifier: "fixture.source"),
        makeItem(id: 2, pid: 200, title: "W2", bounds: frameA, bundleIdentifier: "fixture.target"),
        makeItem(id: 3, pid: 200, title: "W3", bounds: frameB, bundleIdentifier: "fixture.target")
    ]

    @MainActor static func storeApplicationOnlyDoesNotRemember() async throws {
        let catalog = MockWindowCatalog()
        let tracker = MRUTracker(userDefaults: makeIsolatedUserDefaults())
        let store = makeStore(activator: targetApp(focusedIndex: nil), tracker: tracker, catalog: catalog)
        defer { store.cancel() }
        for item in [crossAppWindows[2], crossAppWindows[1], crossAppWindows[0]] { tracker.trackFocusedWindowActivation(item) }
        catalog.visibleItems = crossAppWindows
        let fields = try await commitAndWait(store, selecting: 2)
        try expectEqual(string(fields, "result"), "application-only")
        try expect(!store.isVisible, "unreadable focus after a real switch must not bring the panel back")
        try expect(tracker.recentWindowIDs.first != 2, "unverified focus must not rank the intended window as exact")
    }

    @MainActor static func storeSameAppApplicationOnlyKeepsRanks() async throws {
        let catalog = MockWindowCatalog()
        let tracker = MRUTracker(userDefaults: makeIsolatedUserDefaults())
        let windows = [makeItem(id: 1, pid: 100, title: "W1", isFrontmostApp: true, bounds: frameB),
                       makeItem(id: 2, pid: 100, title: "W2", isFrontmostApp: true, bounds: frameA)]
        let activator = activator(candidates: [window(2), window(1)],
                                  focusedIndex: 1, alreadyActive: true)
        let store = makeStore(activator: activator, tracker: tracker, catalog: catalog)
        defer { store.cancel() }
        for item in windows.reversed() { tracker.trackFocusedWindowActivation(item) }
        catalog.visibleItems = windows
        let ranksBefore = tracker.recentWindowIDs
        _ = try await commitAndWait(store, selecting: 2)
        try expectEqual(tracker.recentWindowIDs, ranksBefore, "same-app focus stayed on the sibling")
    }

    @MainActor static func storeVerifiedSelectionIsRemembered() async throws {
        let catalog = MockWindowCatalog()
        let tracker = MRUTracker(userDefaults: makeIsolatedUserDefaults())
        let store = makeStore(activator: targetApp(focusedIndex: 0), tracker: tracker, catalog: catalog)
        defer { store.cancel() }
        for item in [crossAppWindows[2], crossAppWindows[1], crossAppWindows[0]] { tracker.trackFocusedWindowActivation(item) }
        catalog.visibleItems = crossAppWindows
        _ = try await commitAndWait(store, selecting: 2)
        try expectEqual(tracker.recentWindowIDs.first, 2)
    }

    @MainActor static func storeOnlySelectedWindowsSheetCompletesSwitch() async throws {
        for sheetOwnerIndex in [0, 1] {
            let catalog = MockWindowCatalog()
            let tracker = MRUTracker(userDefaults: makeIsolatedUserDefaults())
            let activator = WindowActivator(
                activateApplicationOverride: { _ in true },
                isApplicationActiveOverride: { _ in false },
                matchCandidatesOverride: { _ in ([window(2), window(3)], 2) },
                focusSampleOverride: { _, matchedIndex in
                    .init(targetApplicationActive: true, focusedWindowError: 0,
                          focusedWindowIsMatchedElement: false,
                          focusedSheetBelongsToMatchedElement: matchedIndex == sheetOwnerIndex)
                },
                restoreFocusOverride: { _, _ in false },
                focusObservationBudgetSeconds: 0
            )
            let store = makeStore(activator: activator, tracker: tracker, catalog: catalog)
            defer { store.cancel() }
            catalog.visibleItems = crossAppWindows
            let fields = try await commitAndWait(store, selecting: 2)
            if sheetOwnerIndex == 0 {
                try expectEqual(string(fields, "result"), "selected-target")
                try expect(!store.isVisible, "the selected window's sheet should leave the panel closed")
                try expectEqual(tracker.recentWindowIDs.first, 2)
            } else {
                try expectEqual(string(fields, "result"), nil, "the other window's sheet should fail selection")
                try expect(store.isVisible, "a failed switch should reopen the panel")
            }
        }
    }

    @MainActor static func storeLateVerifiedResultCannotOverrideNewerFocus() async throws {
        let catalog = MockWindowCatalog()
        let tracker = MRUTracker(userDefaults: makeIsolatedUserDefaults())
        let started = LockedValue(false)
        let gate = Gate()
        // Verification itself passed; the user moved on before the store ran
        // the completion on the main actor.
        let activator = WindowActivator(
            activateApplicationOverride: { _ in
                started.value = true
                return gate.semaphore.wait(timeout: .now() + 2) == .success
            },
            matchCandidatesOverride: { _ in ([window(2), window(3)], 2) },
            focusSampleOverride: { _, index in sample(matched: index == 0) }
        )
        let store = makeStore(activator: activator, tracker: tracker, catalog: catalog)
        defer { gate.semaphore.signal(); store.cancel() }
        let windows = crossAppWindows + [makeItem(id: 4, pid: 300, title: "W4", bundleIdentifier: "fixture.newer")]
        for item in windows.reversed() { tracker.trackFocusedWindowActivation(item) }
        catalog.visibleItems = windows
        var ranksBeforeCompletion: [CGWindowID] = []
        let fields = try await commitAndWait(store, selecting: 2, whileRunning: {
            store.handleAppActivation(pid: 200)
            store.handleAppActivation(pid: 300)
            ranksBeforeCompletion = tracker.recentWindowIDs
        }, started: started, gate: gate)
        try expectEqual(string(fields, "result"), "superseded")
        try expectEqual(tracker.recentWindowIDs, ranksBeforeCompletion,
                        "an older verified result must not move ahead of newer external focus")
    }

    /// The store, not the activator, knows how many rows the user saw for the
    /// app and whether Accessibility was granted when the action started.
    @MainActor static func storeTargetCarriesRowCountAndPermission() async throws {
        for accessibility in [true, false] {
            let catalog = MockWindowCatalog()
            let tracker = MRUTracker(userDefaults: makeIsolatedUserDefaults())
            let captured = LockedValue<WindowActionTarget?>(nil)
            let permissions = MockPermissionService()
            permissions.state = PermissionState(hasAccessibility: accessibility, hasScreenRecording: true)
            let store = SwitcherStore(
                catalog: catalog,
                activator: WindowActivator(raiseWindowOverride: { item in captured.value = item; return true },
                                           activateApplicationOverride: { _ in true }),
                permissionService: permissions, userDefaults: makeIsolatedUserDefaults(), mruTracker: tracker,
                focusedRankUpgradeDelayNanoseconds: 5_000_000_000, workspaceNotificationCenter: NotificationCenter(),
                initialFrontmostAppPID: 100, switchBladePID: 999
            )
            defer { store.cancel() }
            catalog.visibleItems = crossAppWindows
            _ = try await commitAndWait(store, selecting: 2)
            try expectEqual(captured.value?.applicationRowCount, 2)
            try expectEqual(captured.value?.accessibilityUnavailable, !accessibility)
        }
    }

    @MainActor static func storeDispatchSeparatesQueueAndExecution() async throws {
        let catalog = MockWindowCatalog()
        let tracker = MRUTracker(userDefaults: makeIsolatedUserDefaults())
        let store = makeStore(activator: targetApp(focusedIndex: 0), tracker: tracker, catalog: catalog)
        defer { store.cancel() }
        catalog.visibleItems = crossAppWindows
        let fields = try await commitAndWait(store, selecting: 2)
        for key in ["queue_ms", "execution_ms", "action_ms"] {
            guard case .double(let value)? = fields[key] else { return try expect(false, "missing \(key)") }
            try expectGreaterThanOrEqual(value, 0.0)
        }
    }

    /// Codex review of 07d987f: the user returned to the source app while the
    /// action ran. PID equality saw "source is current" and promoted the old
    /// selection ahead of the source window.
    @MainActor static func storeReturnToSourceIsNotOverridden() async throws {
        let catalog = MockWindowCatalog()
        let tracker = MRUTracker(userDefaults: makeIsolatedUserDefaults())
        let started = LockedValue(false)
        let gate = Gate()
        let activator = WindowActivator(
            activateApplicationOverride: { _ in
                started.value = true
                return gate.semaphore.wait(timeout: .now() + 2) == .success
            },
            matchCandidatesOverride: { _ in ([window(2), window(3)], 2) },
            focusSampleOverride: { _, index in sample(matched: index == 0) }
        )
        let store = makeStore(activator: activator, tracker: tracker, catalog: catalog)
        defer { gate.semaphore.signal(); store.cancel() }
        for item in crossAppWindows.reversed() { tracker.trackFocusedWindowActivation(item) }
        catalog.visibleItems = crossAppWindows
        // The previous fixture left this probe nil, bypassing the stale
        // outgoing-source update even though the selected rank was protected.
        catalog.focusedWindowItemsByPID[100] = crossAppWindows[0]
        try expectEqual(tracker.recentWindowIDs, [1, 2, 3])
        var ranksBeforeCompletion: [CGWindowID] = []
        let fields = try await commitAndWait(store, selecting: 2, whileRunning: {
            store.handleAppActivation(pid: 200)
            store.handleAppActivation(pid: 100)
            ranksBeforeCompletion = tracker.recentWindowIDs
        }, started: started, gate: gate)
        try expectEqual(string(fields, "result"), "superseded")
        try expectEqual(tracker.recentWindowIDs, ranksBeforeCompletion,
                        "the newer return to the source app must keep its place")
        try expect(tracker.recentWindowIDs.first != 2)
    }

    @MainActor static func storeOneCorrelationID() async throws {
        let catalog = MockWindowCatalog()
        let tracker = MRUTracker(userDefaults: makeIsolatedUserDefaults())
        let store = makeStore(activator: targetApp(focusedIndex: 0), tracker: tracker, catalog: catalog)
        defer { store.cancel() }
        catalog.visibleItems = crossAppWindows
        let rows = LockedValue<[String: [String: PerformanceMetricValue]]>([:])
        let previous = PerformanceDiagnostics.testObserver.value
        PerformanceDiagnostics.testObserver.value = { event, fields in
            previous?(event, fields)
            if ["activation_request", "activation_verification"].contains(event) { rows.withValue { $0[event] = fields } }
        }
        defer { PerformanceDiagnostics.testObserver.value = previous }
        let dispatch = try await commitAndWait(store, selecting: 2)
        let id = string(dispatch, "correlation_id")
        try expectNotNil(id, "dispatch row needs the operation ID")
        try expectEqual(string(rows.value["activation_verification"], "correlation_id"), id,
                        "off-main verification must carry the same operation ID")
        try expectEqual(string(rows.value["activation_request"], "correlation_id"), id)
        try expectEqual(string(rows.value["activation_verification"], "diagnostic_context"), "selection-activate")
    }

    @MainActor private static func waitUntil(_ predicate: () -> Bool) async throws {
        for _ in 0..<400 {
            if predicate() { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        try expect(false, "operation did not reach the expected state")
    }
}
