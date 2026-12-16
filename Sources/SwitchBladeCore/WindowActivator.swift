import AppKit
import ApplicationServices
import os.log

final class WindowActivator: WindowActivating, @unchecked Sendable {
    private static let axMessagingTimeoutSeconds: Float = 0.25
    private static let maximumAXCandidateWindows = 32
    private static let maximumAXCandidateScanSeconds: TimeInterval = 2.0
    private static let activationConfirmationAttempts = 100
    private static let activationConfirmationIntervalMicroseconds: useconds_t = 20_000

    struct ScreenGeometry: Equatable {
        let frame: CGRect
        let visibleFrame: CGRect
    }

    struct WindowMatchCandidate: Equatable {
        let title: String?
        let frame: CGRect?
        let isMain: Bool
        let isFocused: Bool
        var windowID: CGWindowID? = nil
    }

    struct WindowMatchDecision: Equatable {
        let index: Int
        let reason: String
        let titleMatchCount: Int
        let frameMatchCount: Int
        let frameDistanceBucket: String
        let chosenIsMain: Bool
        let chosenIsFocused: Bool
    }

    struct DockApplicationCandidate: Equatable {
        let title: String?
        let applicationURL: URL?
        let isRunning: Bool?
    }

    /// Concrete windows use WindowServer identity within the owning process.
    /// Synthetic minimized rows have no concrete ID and require unique title /
    /// frame evidence over a complete readable candidate list.
    struct WindowMatchEvidence: Equatable, Sendable {
        let isUnique: Bool
        let basis: String

        static func unique(_ basis: String) -> Self { Self(isUnique: true, basis: basis) }
        static func weak(_ basis: String) -> Self { Self(isUnique: false, basis: basis) }
    }

    /// One observation of whether the AX element matched for activation is the
    /// target application's focused window. `nil` means the focused window
    /// could not be read; it is neither a match nor a mismatch.
    struct MatchedElementFocusSample: Equatable, Sendable {
        let targetApplicationActive: Bool
        let focusedWindowError: Int32
        let focusedWindowIsMatchedElement: Bool?
        var focusedSheetBelongsToMatchedElement = false
    }

    /// Focus of the matched window or its attached sheet. Target identity
    /// still requires independent `WindowMatchEvidence`.
    enum MatchedElementFocus: String, Sendable {
        case focused = "matched-element-focused"
        case attachedSheetFocused = "attached-sheet-focused"
        case otherWindowFocused = "other-window-focused"
        case targetApplicationInactive = "target-application-inactive"
        case unknown
        case notObserved = "not-observed"

        var confirmsMatchedWindow: Bool {
            self == .focused || self == .attachedSheetFocused
        }
    }

    struct MatchedElementFocusObservation: Equatable, Sendable {
        let outcome: MatchedElementFocus
        let samples: Int
        let elapsedMs: Double
        let budgetExhausted: Bool
        let lastSample: MatchedElementFocusSample?

        static let notObserved = Self(outcome: .notObserved, samples: 0, elapsedMs: 0,
                                      budgetExhausted: false, lastSample: nil)
    }

    private struct MatchedWindow {
        let element: AXUIElement
        let decision: WindowMatchDecision
        let candidateCount: Int
        let candidateTotal: Int
        let candidates: [WindowMatchCandidate]
    }

    /// Everything the activation result needs from AX targeting. The matched
    /// element stays inside this one off-main operation and is never stored.
    private struct ActivationTargeting {
        let targeted: Bool
        let element: AXUIElement?
        let matchedIndex: Int?
        let evidence: WindowMatchEvidence
        let matchReason: String
        let candidateCount: Int
        let candidateTotal: Int
        let axResults: [String: Int]
        /// The match was only a closest/fallback guess, so nothing was
        /// unminimized, raised or focused.
        var raiseWithheld = false

        static func unmatched(candidateTotal: Int = -1) -> Self {
            Self(targeted: false, element: nil, matchedIndex: nil, evidence: .weak("no-match"),
                 matchReason: "none", candidateCount: -1, candidateTotal: candidateTotal, axResults: [:])
        }

        static func withheld(
            matchedIndex: Int, evidence: WindowMatchEvidence, matchReason: String,
            candidateCount: Int, candidateTotal: Int
        ) -> Self {
            Self(targeted: false, element: nil, matchedIndex: matchedIndex, evidence: evidence,
                 matchReason: matchReason, candidateCount: candidateCount, candidateTotal: candidateTotal,
                 axResults: [:], raiseWithheld: true)
        }
    }

    private let raiseWindowOverride: ((WindowActionTarget) -> Bool)?
    private let activateApplicationOverride: ((pid_t) -> Bool)?
    private let reopenApplicationOverride: ((pid_t) -> Bool)?
    private let isApplicationActiveOverride: ((pid_t) -> Bool)?
    private let matchCandidatesOverride: ((WindowActionTarget) -> (candidates: [WindowMatchCandidate], total: Int))?
    private let restoreFocusOverride: ((WindowActionTarget, Int?) -> Bool)?
    private let focusSampleOverride: ((WindowActionTarget, Int?) -> MatchedElementFocusSample)?
    private let focusObservationBudgetSeconds: TimeInterval
    private let focusObservationIntervalSeconds: TimeInterval

    /// `raiseWindowOverride` replaces targeting with an injected outcome and no
    /// AX element, so focus is not observed unless `focusSampleOverride` is set.
    /// `matchCandidatesOverride` runs the real decision/evidence logic over
    /// injected candidates; `focusSampleOverride` receives the matched index.
    init(
        raiseWindowOverride: ((WindowActionTarget) -> Bool)? = nil,
        activateApplicationOverride: ((pid_t) -> Bool)? = nil,
        reopenApplicationOverride: ((pid_t) -> Bool)? = nil,
        isApplicationActiveOverride: ((pid_t) -> Bool)? = nil,
        matchCandidatesOverride: ((WindowActionTarget) -> (candidates: [WindowMatchCandidate], total: Int))? = nil,
        focusSampleOverride: ((WindowActionTarget, Int?) -> MatchedElementFocusSample)? = nil,
        restoreFocusOverride: ((WindowActionTarget, Int?) -> Bool)? = nil,
        focusObservationBudgetSeconds: TimeInterval = 0.15,
        focusObservationIntervalSeconds: TimeInterval = 0.015
    ) {
        self.raiseWindowOverride = raiseWindowOverride
        self.activateApplicationOverride = activateApplicationOverride
        self.reopenApplicationOverride = reopenApplicationOverride
        self.isApplicationActiveOverride = isApplicationActiveOverride
        self.matchCandidatesOverride = matchCandidatesOverride
        self.focusSampleOverride = focusSampleOverride
        self.restoreFocusOverride = restoreFocusOverride
        self.focusObservationBudgetSeconds = focusObservationBudgetSeconds
        self.focusObservationIntervalSeconds = focusObservationIntervalSeconds
    }

    func activate(_ item: WindowActionTarget) -> Bool {
        activateWithResult(item) == .selectedTarget
    }

    func activateWithResult(_ item: WindowActionTarget) -> WindowActivationResult {
        guard WindowActionIntent.permitsSideEffect else { return .failed }
        log(action: "activate", item: item)
        let start = ProcessInfo.processInfo.systemUptime
        // Select the target window first, then activate the app. AX raise/focus
        // alone does not make many apps frontmost, while app activation before
        // AX targeting can raise the app's previously-main sibling window.
        let targetWasActive = isApplicationActive(pid: item.pid)
        let targeting = targetWindow(item)
        guard WindowActionIntent.permitsSideEffect else { return .failed }
        let targeted = ProcessInfo.processInfo.systemUptime
        // An unidentified target becomes an app-level switch only when that
        // cannot expose an unselected sibling: the app has a single listed row,
        // or Accessibility is unavailable and no window identity can exist.
        let unidentified = !targeting.targeted || targeting.raiseWithheld
        let applicationLevelIsSafe = Self.allowsApplicationLevelFallback(for: item)
        let fallbackAllowed = unidentified && applicationLevelIsSafe
        let activationAttempted = !unidentified || fallbackAllowed
        let activated = activationAttempted ? activateTargetApplicationIfNeeded(item) : false
        let applicationActivated = ProcessInfo.processInfo.systemUptime
        // App activation can restore its old main window after AX targeting.
        // Observe the retained target, never pick another candidate on recovery.
        var focus = activated && targeting.targeted
            ? observeMatchedElementFocus(item, targeting: targeting)
            : .notObserved
        var restoredFocus = false
        if !targetWasActive, targeting.evidence.basis == "window-id",
           focus.outcome == .otherWindowFocused,
           focus.lastSample?.targetApplicationActive == true {
            restoredFocus = restoreMatchedWindowFocus(item, targeting: targeting)
            if restoredFocus { focus = observeMatchedElementFocus(item, targeting: targeting) }
        }
        let classification = Self.classifyActivation(
            applicationActivated: activated, targeted: targeting.targeted,
            evidence: targeting.evidence, focus: focus.outcome, raiseWithheld: targeting.raiseWithheld,
            activationAttempted: activationAttempted, applicationLevelIsSafe: applicationLevelIsSafe
        )
        let result = classification.result
        // The pre-verification rule raised every match, including withheld
        // guesses. Its outcome is unknown when activation was not attempted.
        let legacyResult: String = !activationAttempted
            ? "activation-skipped"
            : (activated
                ? (targeting.targeted || targeting.raiseWithheld ? WindowActivationResult.selectedTarget
                    : .applicationOnly)
                : .failed).rawValue
        var fields: [String: PerformanceMetricValue] = [
            "window_id": .int(Int(item.id)),
            "focus_restored_after_activation": .bool(restoredFocus),
            "pid": .int(Int(item.pid)),
            "window_pid": .int(Int(item.windowProcessIdentifier)),
            "snapshot_frontmost": .bool(item.isFrontmostApp),
            "match_reason": .string(targeting.matchReason),
            "candidate_count": .int(targeting.candidateCount),
            "candidate_total": .int(targeting.candidateTotal),
            "candidate_scan_bounded": .bool(targeting.candidateCount >= 0
                && targeting.candidateCount < targeting.candidateTotal),
            "match_evidence": .string(targeting.evidence.isUnique ? "unique" : "weak"),
            "match_evidence_basis": .string(targeting.evidence.basis),
            "targeted": .bool(targeting.targeted),
            "application_activated": .bool(activated),
            "matched_element_focus": .string(focus.outcome.rawValue),
            "focus_samples": .int(focus.samples),
            "focus_budget_exhausted": .bool(focus.budgetExhausted),
            "focus_verification_ms": .double(focus.elapsedMs),
            "targeting_ms": .double((targeted - start) * 1000),
            "application_activation_ms": .double((applicationActivated - targeted) * 1000),
            "activation_total_ms": .double((ProcessInfo.processInfo.systemUptime - start) * 1000),
            "legacy_result": .string(legacyResult),
            "activation_attempted": .bool(activationAttempted),
            "application_fallback_allowed": .bool(fallbackAllowed),
            "application_row_count": .int(item.applicationRowCount ?? -1),
            "accessibility_unavailable": .bool(item.accessibilityUnavailable),
            "result": .string(result.rawValue),
            "result_reason": .string(classification.reason),
            "raise_withheld": .bool(targeting.raiseWithheld)
        ]
        if let sample = focus.lastSample {
            fields["target_application_active_at_check"] = .bool(sample.targetApplicationActive)
            fields["focused_window_error"] = .int(Int(sample.focusedWindowError))
        }
        for (key, value) in targeting.axResults { fields[key] = .int(value) }
        PerformanceDiagnostics.record("activation_verification", fields: fields)
        Logger.activator.info(
            "activate result pid=\(item.pid, privacy: .public) windowID=\(item.id, privacy: .public) raised=\(targeting.targeted, privacy: .public) appActivated=\(activated, privacy: .public) evidence=\(targeting.evidence.basis, privacy: .public) matchedElementFocus=\(focus.outcome.rawValue, privacy: .public) result=\(result.rawValue, privacy: .public) reason=\(classification.reason, privacy: .public)"
        )
        return result
    }

    /// `selectedTarget` needs all three independent facts: the app is active,
    /// the AX match had unique evidence over a complete readable candidate
    /// list, and focus was observed on that window or its attached sheet.
    ///
    /// An unidentified target that may not fall back to the app is `failed`
    /// without any activation attempt. For an exact window-ID target, only an
    /// observed *other* focused sibling is `failed`: an unreadable focused
    /// window or a later departure is not evidence that a sibling opened.
    static func classifyActivation(
        applicationActivated: Bool,
        targeted: Bool,
        evidence: WindowMatchEvidence,
        focus: MatchedElementFocus,
        raiseWithheld: Bool = false,
        activationAttempted: Bool = true,
        applicationLevelIsSafe: Bool = false
    ) -> (result: WindowActivationResult, reason: String) {
        let targetingReason = raiseWithheld ? "raise-withheld-\(evidence.basis)" : "ax-targeting-failed"
        guard activationAttempted else { return (.failed, "activation-skipped-\(targetingReason)") }
        guard applicationActivated else { return (.failed, "application-activation-unconfirmed") }
        guard !raiseWithheld, targeted else { return (.applicationOnly, targetingReason) }
        guard evidence.isUnique else { return (.applicationOnly, "match-evidence-\(evidence.basis)") }
        guard focus.confirmsMatchedWindow else {
            let listedSiblingMayBeFocused = evidence.basis == "window-id" && focus == .otherWindowFocused
                && !applicationLevelIsSafe
            return (listedSiblingMayBeFocused ? .failed : .applicationOnly, "matched-element-\(focus.rawValue)")
        }
        return (.selectedTarget, focus == .attachedSheetFocused
            ? "verified-unique-match-attached-sheet-focused" : "verified-unique-match-focused")
    }

    /// App activation raises the app's own choice of window. Allow it for an
    /// unidentified target only when no unselected sibling can be exposed (a
    /// single listed row) or when no window identity can exist at all.
    static func allowsApplicationLevelFallback(for item: WindowActionTarget) -> Bool {
        !item.isOffSpaceSibling && (item.accessibilityUnavailable || item.applicationRowCount == 1)
    }

    /// Classifies uniqueness over the whole candidate list. Closest-frame and
    /// first-candidate choices are never unique evidence; a bounded scan or any
    /// unreadable title/frame the rule depends on makes uniqueness unprovable.
    static func matchEvidence(
        for item: WindowActionTarget,
        candidates: [WindowMatchCandidate],
        chosenIndex: Int?,
        candidateScanIsComplete: Bool
    ) -> WindowMatchEvidence {
        guard let chosenIndex, candidates.indices.contains(chosenIndex) else { return .weak("no-match") }
        if !SyntheticWindowID.isSynthetic(item.id), candidates.contains(where: { $0.windowID != nil }) {
            let matches = candidates.indices.filter { candidates[$0].windowID == item.id }
            guard matches.count == 1, matches[0] == chosenIndex else { return .weak("window-id-not-unique") }
            return .unique("window-id")
        }
        guard candidateScanIsComplete else { return .weak("candidate-scan-bounded") }
        let evidenceIndex: Int
        let basis: String
        if !item.title.isEmpty {
            guard candidates.allSatisfy({ $0.title != nil }) else { return .weak("candidate-title-unavailable") }
            let titled = candidates.indices.filter { candidates[$0].title == item.title }
            switch titled.count {
            case 0:
                return .weak("title-not-found")
            case 1:
                evidenceIndex = titled[0]
                basis = "unique-title"
            default:
                guard titled.allSatisfy({ candidates[$0].frame != nil }) else {
                    return .weak("candidate-frame-unavailable")
                }
                let framed = titled.filter { framesAreClose(candidates[$0].frame!, item.bounds) }
                guard framed.count == 1 else { return .weak("duplicate-title-ambiguous") }
                evidenceIndex = framed[0]
                basis = "unique-title-frame"
            }
        } else {
            guard candidates.allSatisfy({ $0.frame != nil }) else { return .weak("candidate-frame-unavailable") }
            let framed = candidates.indices.filter { framesAreClose(candidates[$0].frame!, item.bounds) }
            switch framed.count {
            case 0:
                return .weak("frame-not-found")
            case 1:
                evidenceIndex = framed[0]
                basis = "unique-untitled-frame"
            default:
                return .weak("untitled-frame-ambiguous")
            }
        }
        guard evidenceIndex == chosenIndex else { return .weak("decision-differs-from-evidence") }
        return .unique(basis)
    }

    static func classifyFocusSample(_ sample: MatchedElementFocusSample) -> MatchedElementFocus {
        guard sample.targetApplicationActive else { return .targetApplicationInactive }
        guard let isMatched = sample.focusedWindowIsMatchedElement else { return .unknown }
        if isMatched { return .focused }
        return sample.focusedSheetBelongsToMatchedElement ? .attachedSheetFocused : .otherWindowFocused
    }

    /// Polls within a soft budget until focus confirms the matched window. An
    /// in-flight AX read can outlast the budget (per-call messaging timeout);
    /// the last sample decides any non-focused outcome, so unknown stays unknown.
    static func observeMatchedElementFocus(
        budgetSeconds: TimeInterval,
        intervalSeconds: TimeInterval,
        now: () -> TimeInterval,
        wait: (TimeInterval) -> Void,
        sample: () -> MatchedElementFocusSample
    ) -> MatchedElementFocusObservation {
        let start = now()
        var samples = 0
        while true {
            let current = sample()
            samples += 1
            let outcome = classifyFocusSample(current)
            let elapsed = now() - start
            if outcome.confirmsMatchedWindow || elapsed + intervalSeconds > budgetSeconds {
                return MatchedElementFocusObservation(
                    outcome: outcome, samples: samples, elapsedMs: elapsed * 1000,
                    budgetExhausted: !outcome.confirmsMatchedWindow, lastSample: current
                )
            }
            wait(intervalSeconds)
        }
    }

    /// At most one correction, only after a background app activated and
    /// reported a different focused sibling. Recheck identity and active app
    /// immediately before acting; a closed target or departure cancels it.
    private func restoreMatchedWindowFocus(_ item: WindowActionTarget, targeting: ActivationTargeting) -> Bool {
        guard WindowActionIntent.permitsSideEffect else { return false }
        if let restoreFocusOverride { return restoreFocusOverride(item, targeting.matchedIndex) }
        guard WindowActionIntent.permitsSideEffect, isApplicationActive(pid: item.pid), let window = targeting.element,
              AXWindowIdentity.windowID(of: window) == item.id else { return false }
        guard WindowActionIntent.permitsSideEffect else { return false }
        let raise = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        guard WindowActionIntent.permitsSideEffect else { return false }
        let main = AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        guard WindowActionIntent.permitsSideEffect else { return false }
        let focus = AXUIElementSetAttributeValue(window, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        return Self.activationTargetingSucceeded(raiseResult: raise, mainResult: main, focusResult: focus)
    }

    private func observeMatchedElementFocus(
        _ item: WindowActionTarget,
        targeting: ActivationTargeting
    ) -> MatchedElementFocusObservation {
        let sample: () -> MatchedElementFocusSample
        if let focusSampleOverride {
            sample = { focusSampleOverride(item, targeting.matchedIndex) }
        } else if let element = targeting.element {
            sample = { self.matchedElementFocusSample(item, matched: element) }
        } else {
            return .notObserved
        }
        return Self.observeMatchedElementFocus(
            budgetSeconds: focusObservationBudgetSeconds,
            intervalSeconds: focusObservationIntervalSeconds,
            now: { ProcessInfo.processInfo.systemUptime },
            wait: { usleep(useconds_t($0 * 1_000_000)) },
            sample: sample
        )
    }

    /// Reads the owning process's focused window. The system-wide AX element is
    /// deliberately not used: a messaging timeout on it would change the
    /// process-wide default for every other AX caller.
    private func matchedElementFocusSample(
        _ item: WindowActionTarget,
        matched: AXUIElement
    ) -> MatchedElementFocusSample {
        let active = isApplicationActive(pid: item.pid)
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(
            appElement(for: item.windowProcessIdentifier), kAXFocusedWindowAttribute as CFString, &value
        )
        guard error == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return MatchedElementFocusSample(
                targetApplicationActive: active,
                focusedWindowError: error == .success ? AXError.noValue.rawValue : error.rawValue,
                focusedWindowIsMatchedElement: nil
            )
        }
        let isMatched = CFEqual(value, matched)
        let isAttachedSheet = active && !isMatched && isSheet(value as! AXUIElement, attachedTo: matched)
        return MatchedElementFocusSample(targetApplicationActive: active, focusedWindowError: 0,
                                         focusedWindowIsMatchedElement: isMatched,
                                         focusedSheetBelongsToMatchedElement: isAttachedSheet)
    }

    private func isSheet(_ focused: AXUIElement, attachedTo matched: AXUIElement) -> Bool {
        guard axString(kAXRoleAttribute, on: focused) == kAXSheetRole else { return false }
        var parent: CFTypeRef?
        guard AXUIElementCopyAttributeValue(focused, kAXParentAttribute as CFString, &parent) == .success,
              let parent, CFGetTypeID(parent) == AXUIElementGetTypeID() else { return false }
        return CFEqual(parent, matched)
    }

    private func isApplicationActive(pid: pid_t) -> Bool {
        if let isApplicationActiveOverride { return isApplicationActiveOverride(pid) }
        return NSRunningApplication(processIdentifier: pid)?.isActive == true
    }

    private func activateTargetApplicationIfNeeded(_ item: WindowActionTarget) -> Bool {
        // isFrontmostApp belongs to the window snapshot. Showing our panel can
        // steal activation afterward, even when the target is the same app.
        // Skip activation only while that app is still actually active, so an
        // already-active sibling keeps its AX-targeted selection.
        let wasActive = isApplicationActive(pid: item.pid)
        let requiresActivation = !item.isFrontmostApp || !wasActive
        let activated = requiresActivation ? performApplicationActivation(pid: item.pid) : true
        PerformanceDiagnostics.record(
            "activation_focus_restore",
            fields: [
                "pid": .int(Int(item.pid)),
                "snapshot_frontmost": .bool(item.isFrontmostApp),
                "was_active": .bool(wasActive),
                "activation_required": .bool(requiresActivation),
                "activated": .bool(activated)
            ]
        )
        return activated
    }

    func activateApplication(pid: pid_t) -> Bool {
        Logger.activator.info("activate app pid=\(pid, privacy: .public)")
        let activated = performApplicationActivation(pid: pid)
        Logger.activator.info("activate app result pid=\(pid, privacy: .public) appActivated=\(activated, privacy: .public)")
        return activated
    }

    func reopenApplication(pid: pid_t) -> Bool {
        Logger.activator.info("reopen app pid=\(pid, privacy: .public)")
        let reopened = performApplicationReopen(pid: pid)
        // The Dock press normally activates the app by itself. Repeat explicit
        // activation with all-windows semantics so a delayed reopen cannot
        // leave the target behind the previously frontmost application.
        let activated = performApplicationActivation(pid: pid, options: [.activateAllWindows])
        let succeeded = reopened && activated
        PerformanceDiagnostics.record(
            "activation_app_reopen",
            fields: [
                "activated": .bool(activated),
                "pid": .int(Int(pid)),
                "reopened": .bool(reopened),
                "succeeded": .bool(succeeded)
            ]
        )
        Logger.activator.info(
            "reopen app result pid=\(pid, privacy: .public) reopened=\(reopened, privacy: .public) appActivated=\(activated, privacy: .public) succeeded=\(succeeded, privacy: .public)"
        )
        return succeeded
    }

    func snap(_ item: WindowActionTarget, to edge: WindowSnapEdge) -> Bool {
        log(action: "snap \(edge.rawValue)", item: item)

        let appElement = appElement(for: item.windowProcessIdentifier)
        guard let match = matchingWindow(
            for: appElement,
            item: item,
            requireUniqueEvidence: true,
            action: "snap"
        ) else {
            return false
        }
        let window = match.element

        var unminimized = true
        if item.isMinimized {
            guard WindowActionIntent.permitsSideEffect else { return false }
            unminimized = AXUIElementSetAttributeValue(
                window,
                kAXMinimizedAttribute as CFString,
                kCFBooleanFalse
            ) == .success
        }

        let currentFrame = axFrame(on: window) ?? item.bounds
        let screenGeometries = Self.axScreenGeometries(from: NSScreen.screens)
        guard let screen = Self.bestScreen(for: currentFrame, candidates: screenGeometries) else {
            return false
        }

        let targetFrame = Self.snapFrame(
            inVisibleFrame: screen.visibleFrame,
            screenFrame: screen.frame,
            to: edge
        )
        guard WindowActionIntent.permitsSideEffect else { return false }
        guard setFrame(targetFrame, on: window) else {
            return false
        }

        guard WindowActionIntent.permitsSideEffect else { return false }
        let raiseResult = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        guard WindowActionIntent.permitsSideEffect else { return false }
        let mainResult = AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        guard WindowActionIntent.permitsSideEffect else { return false }
        let focusResult = AXUIElementSetAttributeValue(window, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        let activated = activateTargetApplicationIfNeeded(item)
        let succeeded = unminimized
            && raiseResult == .success
            && mainResult == .success
            && focusResult == .success
            && activated
        logMatchDecision(
            action: "snap",
            item: item,
            match: match,
            raiseResult: raiseResult,
            mainResult: mainResult,
            focusResult: focusResult
        )
        Logger.activator.info(
            "snap result pid=\(item.pid, privacy: .public) windowID=\(item.id, privacy: .public) unminimized=\(unminimized, privacy: .public) appActivated=\(activated, privacy: .public) succeeded=\(succeeded, privacy: .public)"
        )
        return succeeded
    }

    func close(_ item: WindowActionTarget) -> Bool {
        log(action: "close", item: item)
        // Only close the window via AX — never terminate the app process.
        let closed = closeMatchingWindow(item)
        Logger.activator.info(
            "close result pid=\(item.pid, privacy: .public) windowID=\(item.id, privacy: .public) closed=\(closed, privacy: .public)"
        )
        return closed
    }

    func quit(_ item: WindowActionTarget) -> Bool {
        log(action: "quit", item: item)
        // Never quit SwitchBlade itself.
        guard item.pid != getpid(),
              let app = NSRunningApplication(processIdentifier: item.pid) else { return false }
        guard WindowActionIntent.permitsSideEffect else { return false }
        let requestAccepted = app.terminate()
        let confirmed = Self.confirmRequest(
            requestAccepted: requestAccepted,
            attempts: Self.activationConfirmationAttempts,
            isComplete: { app.isTerminated },
            wait: { usleep(Self.activationConfirmationIntervalMicroseconds) }
        )
        Logger.activator.info(
            "quit result pid=\(item.pid, privacy: .public) requestAccepted=\(requestAccepted, privacy: .public) confirmed=\(confirmed, privacy: .public)"
        )
        return confirmed
    }

    func hide(_ item: WindowActionTarget) -> Bool {
        log(action: "hide", item: item)
        guard item.pid != getpid(),
              let app = NSRunningApplication(processIdentifier: item.pid) else { return false }
        guard WindowActionIntent.permitsSideEffect else { return false }
        let requestAccepted = app.hide()
        let confirmed = Self.confirmRequest(
            requestAccepted: requestAccepted,
            attempts: Self.activationConfirmationAttempts,
            isComplete: { app.isHidden },
            wait: { usleep(Self.activationConfirmationIntervalMicroseconds) }
        )
        Logger.activator.info(
            "hide result pid=\(item.pid, privacy: .public) requestAccepted=\(requestAccepted, privacy: .public) confirmed=\(confirmed, privacy: .public)"
        )
        return confirmed
    }

    /// One log helper for all four actions so the format stays consistent and
    /// we never accidentally log a pid without a title.
    private func log(action: String, item: WindowActionTarget) {
        Logger.activator.info(
            "\(action, privacy: .public) pid=\(item.pid, privacy: .public) windowPID=\(item.windowProcessIdentifier, privacy: .public) title=\(item.title, privacy: .private)"
        )
    }

    private func raiseMatchingWindow(_ item: WindowActionTarget) -> ActivationTargeting {
        let appElement = appElement(for: item.windowProcessIdentifier)
        let matchStart = Date()
        guard let match = matchingWindow(
            for: appElement,
            item: item,
            preferNonMainOnTies: item.isFrontmostApp,
            action: "activate"
        ) else {
            let matchMs = Date().timeIntervalSince(matchStart) * 1000
            Logger.activator.notice(
                "AX match failed pid=\(item.pid, privacy: .public) windowPID=\(item.windowProcessIdentifier, privacy: .public) windowID=\(item.id, privacy: .public) matchMs=\(matchMs, format: .fixed(precision: 1), privacy: .public)"
            )
            return .unmatched()
        }
        let matchMs = Date().timeIntervalSince(matchStart) * 1000
        let window = match.element
        let evidence = Self.matchEvidence(
            for: item, candidates: match.candidates, chosenIndex: match.decision.index,
            candidateScanIsComplete: match.candidateCount == match.candidateTotal
        )
        guard evidence.isUnique else {
            PerformanceDiagnostics.record(
                "activation_ax_target",
                fields: [
                    "candidate_count": .int(match.candidateCount),
                    "match_ms": .double(matchMs),
                    "pid": .int(Int(item.pid)),
                    "raise_withheld": .bool(true),
                    "targeted": .bool(false),
                    "window_pid": .int(Int(item.windowProcessIdentifier)),
                    "window_id": .int(Int(item.id))
                ]
            )
            Logger.activator.notice(
                "AX raise withheld pid=\(item.pid, privacy: .public) windowID=\(item.id, privacy: .public) reason=\(match.decision.reason, privacy: .public) evidence=\(evidence.basis, privacy: .public)"
            )
            return .withheld(matchedIndex: match.decision.index, evidence: evidence,
                             matchReason: match.decision.reason, candidateCount: match.candidateCount,
                             candidateTotal: match.candidateTotal)
        }

        var unminimizeResult: AXError?
        var unminimizeMs: Double?
        if item.isMinimized {
            let start = Date()
            guard WindowActionIntent.permitsSideEffect else { return .unmatched() }
            unminimizeResult = AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            unminimizeMs = Date().timeIntervalSince(start) * 1000
        }
        let raiseStart = Date()
        guard WindowActionIntent.permitsSideEffect else { return .unmatched() }
        let raiseResult = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        let raiseMs = Date().timeIntervalSince(raiseStart) * 1000
        let mainStart = Date()
        guard WindowActionIntent.permitsSideEffect else { return .unmatched() }
        let mainResult = AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        let mainMs = Date().timeIntervalSince(mainStart) * 1000
        let focusStart = Date()
        guard WindowActionIntent.permitsSideEffect else { return .unmatched() }
        let focusResult = AXUIElementSetAttributeValue(window, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        let focusMs = Date().timeIntervalSince(focusStart) * 1000
        let directTargetingSucceeded = Self.activationTargetingSucceeded(
            raiseResult: raiseResult,
            mainResult: mainResult,
            focusResult: focusResult
        )
        let targeted = Self.activationTargetingSucceeded(
            raiseResult: raiseResult,
            mainResult: mainResult,
            focusResult: focusResult,
            itemWasMinimized: item.isMinimized,
            unminimizeResult: unminimizeResult
        )
        PerformanceDiagnostics.record(
            "activation_ax_target",
            fields: [
                "candidate_count": .int(match.candidateCount),
                "focus_ms": .double(focusMs),
                "focus_result": .int(Int(focusResult.rawValue)),
                "main_ms": .double(mainMs),
                "main_result": .int(Int(mainResult.rawValue)),
                "match_ms": .double(matchMs),
                "minimized_transition_recovered": .bool(targeted && !directTargetingSucceeded),
                "pid": .int(Int(item.pid)),
                "raise_ms": .double(raiseMs),
                "raise_result": .int(Int(raiseResult.rawValue)),
                "targeted": .bool(targeted),
                "unminimize_ms": .double(unminimizeMs ?? 0),
                "unminimize_result": .int(Int(unminimizeResult?.rawValue ?? Int32.min)),
                "window_pid": .int(Int(item.windowProcessIdentifier)),
                "window_id": .int(Int(item.id))
            ]
        )
        logMatchDecision(
            action: "activate",
            item: item,
            match: match,
            raiseResult: raiseResult,
            mainResult: mainResult,
            focusResult: focusResult,
            unminimizeResult: unminimizeResult
        )
        var axResults = [
            "raise_result": Int(raiseResult.rawValue),
            "main_result": Int(mainResult.rawValue),
            "focus_result": Int(focusResult.rawValue)
        ]
        if let unminimizeResult { axResults["unminimize_result"] = Int(unminimizeResult.rawValue) }
        return ActivationTargeting(
            targeted: targeted,
            element: window,
            matchedIndex: match.decision.index,
            evidence: evidence,
            matchReason: match.decision.reason,
            candidateCount: match.candidateCount,
            candidateTotal: match.candidateTotal,
            axResults: axResults
        )
    }

    private func targetWindow(_ item: WindowActionTarget) -> ActivationTargeting {
        if let raiseWindowOverride {
            // Injected outcome without AX candidates; evidence is assumed so
            // tests can isolate focus and application-activation handling.
            let targeted = raiseWindowOverride(item)
            return targeted
                ? ActivationTargeting(targeted: true, element: nil, matchedIndex: nil,
                                      evidence: .unique("injected-target"), matchReason: "injected",
                                      candidateCount: -1, candidateTotal: -1, axResults: [:])
                : .unmatched()
        }
        if let matchCandidatesOverride {
            let injected = matchCandidatesOverride(item)
            let complete = injected.candidates.count == injected.total
            // Mirror production: concrete rows match by window ID only.
            guard let decision = Self.bestMatchDecision(
                for: item, candidates: injected.candidates,
                preferNonMainOnTies: item.isFrontmostApp, candidateScanIsComplete: complete,
                requireWindowIdentity: !SyntheticWindowID.isSynthetic(item.id)
            ) else { return .unmatched(candidateTotal: injected.total) }
            let evidence = Self.matchEvidence(for: item, candidates: injected.candidates,
                                              chosenIndex: decision.index, candidateScanIsComplete: complete)
            guard evidence.isUnique else {
                return .withheld(matchedIndex: decision.index, evidence: evidence, matchReason: decision.reason,
                                 candidateCount: injected.candidates.count, candidateTotal: injected.total)
            }
            return ActivationTargeting(
                targeted: true, element: nil, matchedIndex: decision.index,
                evidence: evidence,
                matchReason: decision.reason, candidateCount: injected.candidates.count,
                candidateTotal: injected.total, axResults: [:]
            )
        }
        return raiseMatchingWindow(item)
    }

    @discardableResult
    private func activateRunningApplication(
        pid: pid_t,
        options: NSApplication.ActivationOptions = []
    ) -> Bool {
        guard pid != getpid(),
              let app = NSRunningApplication(processIdentifier: pid) else {
            Logger.activator.notice("App activation unavailable pid=\(pid, privacy: .public)")
            return false
        }

        let start = Date()
        guard WindowActionIntent.permitsSideEffect else { return false }
        let requestAccepted = app.activate(options: options)
        // NSRunningApplication.activate only acknowledges the request. Real
        // telemetry has p95=84ms and p99=1.79s from request to frontmost
        // observation, so wait up to 2s before mutating MRU/hiding the panel.
        let activated = Self.confirmRequest(
            requestAccepted: requestAccepted,
            attempts: Self.activationConfirmationAttempts,
            isComplete: { app.isActive },
            wait: { usleep(Self.activationConfirmationIntervalMicroseconds) }
        )
        let elapsedMs = Date().timeIntervalSince(start) * 1000
        PerformanceDiagnostics.record(
            "activation_app_activate",
            fields: [
                "activated": .bool(activated),
                "app_activate_ms": .double(elapsedMs),
                "pid": .int(Int(pid)),
                "request_accepted": .bool(requestAccepted)
            ]
        )
        Logger.activator.info(
            "App activate timing pid=\(pid, privacy: .public) requestAccepted=\(requestAccepted, privacy: .public) confirmed=\(activated, privacy: .public) elapsed=\(elapsedMs, format: .fixed(precision: 1), privacy: .public)ms"
        )
        return activated
    }

    static func confirmActivationRequest(
        requestAccepted: Bool,
        attempts: Int,
        isActive: () -> Bool,
        wait: () -> Void
    ) -> Bool {
        confirmRequest(
            requestAccepted: requestAccepted,
            attempts: attempts,
            isComplete: isActive,
            wait: wait
        )
    }

    static func activationTargetingSucceeded(
        raiseResult: AXError,
        mainResult: AXError,
        focusResult: AXError,
        itemWasMinimized: Bool = false,
        unminimizeResult: AXError? = nil
    ) -> Bool {
        // Some valid application windows report AXRaise as attributeUnsupported.
        // If both selection attributes accepted the target, that unavailable
        // raise is a no-op rather than a failed selection. Other AX errors stay
        // fail-closed.
        let raiseAccepted = raiseResult == .success || raiseResult == .attributeUnsupported
        let directTargetingSucceeded = raiseAccepted
            && mainResult == .success
            && focusResult == .success
        if directTargetingSucceeded { return true }

        // During a real minimized-window restore, macOS can accept unminimize
        // and focus, then return AXError.cannotComplete for raise/main while the
        // WindowServer row is transitioning back on-screen. The exact matched
        // target has already been restored and focused; app activation confirms
        // the visible result in `activate`. Accept only this narrow transition
        // shape so unrelated AX failures still restore the switcher panel.
        guard itemWasMinimized,
              unminimizeResult == .success,
              focusResult == .success else {
            return false
        }
        let transitionRaiseAccepted = raiseAccepted || raiseResult == .cannotComplete
        let transitionMainAccepted = mainResult == .success || mainResult == .cannotComplete
        return transitionRaiseAccepted && transitionMainAccepted
    }

    static func confirmRequest(
        requestAccepted: Bool,
        attempts: Int,
        isComplete: () -> Bool,
        wait: () -> Void
    ) -> Bool {
        guard requestAccepted, attempts > 0 else { return false }
        for attempt in 0 ..< attempts {
            if isComplete() { return true }
            if attempt + 1 < attempts { wait() }
        }
        return false
    }

    @discardableResult
    private func performApplicationActivation(
        pid: pid_t,
        options: NSApplication.ActivationOptions = []
    ) -> Bool {
        guard WindowActionIntent.permitsSideEffect else { return false }
        if let activateApplicationOverride {
            return activateApplicationOverride(pid)
        }
        return activateRunningApplication(pid: pid, options: options)
    }

    @discardableResult
    private func performApplicationReopen(pid: pid_t) -> Bool {
        guard WindowActionIntent.permitsSideEffect else { return false }
        if let reopenApplicationOverride {
            return reopenApplicationOverride(pid)
        }
        return pressRunningApplicationDockItem(pid: pid)
    }

    private func pressRunningApplicationDockItem(pid: pid_t) -> Bool {
        guard pid != getpid(),
              let targetApplication = NSRunningApplication(processIdentifier: pid),
              !targetApplication.isTerminated,
              let dockApplication = NSRunningApplication.runningApplications(
                  withBundleIdentifier: "com.apple.dock"
              ).first else {
            Logger.activator.notice("Dock reopen unavailable pid=\(pid, privacy: .public)")
            return false
        }

        let startedAt = ProcessInfo.processInfo.systemUptime
        let deadline = startedAt + 1.0
        let maximumElements = 256
        var queue: [(element: AXUIElement, depth: Int)] = [
            (appElement(for: dockApplication.processIdentifier), 0)
        ]
        var candidates: [(element: AXUIElement, descriptor: DockApplicationCandidate)] = []
        var scanned = 0

        while !queue.isEmpty,
              scanned < maximumElements,
              ProcessInfo.processInfo.systemUptime < deadline {
            let current = queue.removeFirst()
            scanned += 1
            applyAXMessagingTimeout(to: current.element)

            if axString(kAXSubroleAttribute, on: current.element)
                == (kAXApplicationDockItemSubrole as String) {
                candidates.append((
                    element: current.element,
                    descriptor: DockApplicationCandidate(
                        title: axString(kAXTitleAttribute, on: current.element),
                        applicationURL: axURL(on: current.element),
                        isRunning: axOptionalBool(
                            kAXIsApplicationRunningAttribute,
                            on: current.element
                        )
                    )
                ))
            }

            guard current.depth < 4 else { continue }
            for child in axChildren(on: current.element) {
                queue.append((child, current.depth + 1))
            }
        }

        let targetIndex = Self.bestDockApplicationCandidateIndex(
            targetTitle: targetApplication.localizedName,
            targetURL: targetApplication.bundleURL,
            candidates: candidates.map(\.descriptor)
        )
        let pressResult: AXError
        if let targetIndex {
            guard WindowActionIntent.permitsSideEffect else { return false }
            pressResult = AXUIElementPerformAction(
                candidates[targetIndex].element,
                kAXPressAction as CFString
            )
        } else {
            pressResult = .noValue
        }
        let elapsedMs = (ProcessInfo.processInfo.systemUptime - startedAt) * 1000
        let succeeded = pressResult == .success
        PerformanceDiagnostics.record(
            "activation_dock_reopen",
            fields: [
                "candidate_count": .int(candidates.count),
                "elapsed_ms": .double(elapsedMs),
                "matched": .bool(targetIndex != nil),
                "pid": .int(Int(pid)),
                "press_result": .int(Int(pressResult.rawValue)),
                "scanned": .int(scanned),
                "succeeded": .bool(succeeded)
            ]
        )
        return succeeded
    }

    static func bestDockApplicationCandidateIndex(
        targetTitle: String?,
        targetURL: URL?,
        candidates: [DockApplicationCandidate]
    ) -> Int? {
        let eligible = candidates.indices.filter { candidates[$0].isRunning != false }
        if let targetURL {
            let normalizedTargetURL = targetURL.standardizedFileURL
            if let exactURLMatch = eligible.first(where: { index in
                candidates[index].applicationURL?.standardizedFileURL == normalizedTargetURL
            }) {
                return exactURLMatch
            }
        }
        guard let targetTitle, !targetTitle.isEmpty else { return nil }
        return eligible.first(where: { candidates[$0].title == targetTitle })
    }

    private func axChildren(on element: AXUIElement) -> [AXUIElement] {
        var rawValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element,
            kAXChildrenAttribute as CFString,
            &rawValue
        ) == .success,
        let children = rawValue as? [AXUIElement] else {
            return []
        }
        return children
    }

    private func axURL(on element: AXUIElement) -> URL? {
        var rawValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element,
            kAXURLAttribute as CFString,
            &rawValue
        ) == .success,
        let rawValue else {
            return nil
        }
        if CFGetTypeID(rawValue) == CFURLGetTypeID() {
            return rawValue as? URL
        }
        if let stringValue = rawValue as? String {
            return URL(string: stringValue)
        }
        return nil
    }

    private func axOptionalBool(_ attribute: String, on element: AXUIElement) -> Bool? {
        var rawValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &rawValue) == .success,
              let rawValue,
              CFGetTypeID(rawValue) == CFBooleanGetTypeID() else {
            return nil
        }
        return CFBooleanGetValue((rawValue as! CFBoolean))
    }

    private func closeMatchingWindow(_ item: WindowActionTarget) -> Bool {
        let appElement = appElement(for: item.windowProcessIdentifier)
        guard let match = matchingWindow(
            for: appElement,
            item: item,
            requireUniqueEvidence: true,
            action: "close"
        ) else {
            return false
        }

        let requestAccepted = pressCloseButton(on: match.element)
        return Self.confirmRequest(
            requestAccepted: requestAccepted,
            attempts: 20,
            isComplete: { Self.isInvalidAXElement(match.element) },
            wait: { usleep(Self.activationConfirmationIntervalMicroseconds) }
        )
    }

    private static func isInvalidAXElement(_ element: AXUIElement) -> Bool {
        var role: CFTypeRef?
        return AXUIElementCopyAttributeValue(
            element,
            kAXRoleAttribute as CFString,
            &role
        ) == .invalidUIElement
    }

    private func pressCloseButton(on window: AXUIElement) -> Bool {
        applyAXMessagingTimeout(to: window)
        var closeButtonValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXCloseButtonAttribute as CFString, &closeButtonValue) == .success,
              let closeButtonValue,
              CFGetTypeID(closeButtonValue) == AXUIElementGetTypeID() else {
            return false
        }

        let closeButton = closeButtonValue as! AXUIElement
        applyAXMessagingTimeout(to: closeButton)

        guard WindowActionIntent.permitsSideEffect else { return false }
        return AXUIElementPerformAction(closeButton, kAXPressAction as CFString) == .success
    }

    private func appElement(for pid: pid_t) -> AXUIElement {
        let appElement = AXUIElementCreateApplication(pid)
        applyAXMessagingTimeout(to: appElement)
        return appElement
    }

    private func applyAXMessagingTimeout(to element: AXUIElement) {
        _ = AXUIElementSetMessagingTimeout(element, Self.axMessagingTimeoutSeconds)
    }

    private func windows(for appElement: AXUIElement) -> (windows: [AXUIElement]?, error: AXError, isWindowArray: Bool) {
        var rawValue: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &rawValue)
        guard result == .success, let windows = rawValue as? [AXUIElement] else {
            Logger.activator.notice("AX windows fetch failed result=\(result.rawValue, privacy: .public)")
            return (nil, result, false)
        }

        return (windows, result, true)
    }

    private func matchingWindow(
        for appElement: AXUIElement,
        item: WindowActionTarget,
        preferNonMainOnTies: Bool = false,
        requireUniqueEvidence: Bool = false,
        action: String
    ) -> MatchedWindow? {
        let ownerPID = item.windowProcessIdentifier
        let aliveAtStart = WindowLookupDiagnostics.processExists(ownerPID)
        let windowsStart = Date()
        let listRead = windows(for: appElement)
        let windowsMs = Date().timeIntervalSince(windowsStart) * 1000
        guard var windows = listRead.windows else {
            recordLookup(WindowLookupDiagnostics(
                action: action, windowListError: listRead.error.rawValue,
                windowListOutcome: WindowLookupDiagnostics.windowListOutcome(
                    error: listRead.error.rawValue, isWindowArray: listRead.isWindowArray, count: 0),
                candidateTotal: -1, candidateCount: 0, candidateScanBounded: false, identityReads: [],
                targetWindowID: item.id, processAliveAtStart: aliveAtStart,
                processAliveAtEnd: WindowLookupDiagnostics.processExists(ownerPID),
                windowsMs: windowsMs, candidatesMs: 0, decisionMs: 0, matched: false
            ), item: item)
            return nil
        }

        // An inactive desktop can disappear from AXWindows while its exact
        // AX element remains valid. Never use a retained handle for close/snap.
        if action == "activate", let retained = AXWindowIdentity.retainedSibling(for: item),
           !windows.contains(where: { CFEqual($0, retained) }) {
            windows.insert(retained, at: 0)
        }
        let candidatesStart = Date()
        let candidateDeadline = ProcessInfo.processInfo.systemUptime
            + Self.maximumAXCandidateScanSeconds
        var candidates: [(element: AXUIElement, candidate: WindowMatchCandidate)] = []
        var identityReads: [(id: CGWindowID?, error: Int32)] = []
        let needsLegacyMetadata = SyntheticWindowID.isSynthetic(item.id)
        for window in windows.prefix(Self.maximumAXCandidateWindows) {
            guard ProcessInfo.processInfo.systemUptime < candidateDeadline else { break }
            applyAXMessagingTimeout(to: window)
            let identity = AXWindowIdentity.read(window)
            identityReads.append(identity)
            candidates.append((
                element: window,
                candidate: WindowMatchCandidate(
                    title: needsLegacyMetadata ? axString(kAXTitleAttribute, on: window) : nil,
                    frame: needsLegacyMetadata ? axFrame(on: window) : nil,
                    isMain: needsLegacyMetadata && axBool(kAXMainAttribute, on: window),
                    isFocused: needsLegacyMetadata && axBool(kAXFocusedAttribute, on: window),
                    windowID: identity.id
                )
            ))
        }
        let candidatesMs = Date().timeIntervalSince(candidatesStart) * 1000
        let candidateScanWasBounded = candidates.count < windows.count

        let decisionStart = Date()
        let decision = Self.bestMatchDecision(
            for: item,
            candidates: candidates.map(\.candidate),
            preferNonMainOnTies: preferNonMainOnTies,
            requireUniqueEvidence: requireUniqueEvidence,
            candidateScanIsComplete: !candidateScanWasBounded,
            requireWindowIdentity: !SyntheticWindowID.isSynthetic(item.id)
        )
        let decisionMs = Date().timeIntervalSince(decisionStart) * 1000
        recordLookup(WindowLookupDiagnostics(
            action: action, windowListError: listRead.error.rawValue,
            windowListOutcome: WindowLookupDiagnostics.windowListOutcome(
                error: listRead.error.rawValue, isWindowArray: true, count: windows.count),
            candidateTotal: windows.count, candidateCount: candidates.count,
            candidateScanBounded: candidateScanWasBounded, identityReads: identityReads,
            targetWindowID: item.id, processAliveAtStart: aliveAtStart,
            processAliveAtEnd: WindowLookupDiagnostics.processExists(ownerPID),
            windowsMs: windowsMs, candidatesMs: candidatesMs, decisionMs: decisionMs, matched: decision != nil
        ), item: item)
        if let decision {
            return MatchedWindow(
                element: candidates[decision.index].element,
                decision: decision,
                candidateCount: candidates.count,
                candidateTotal: windows.count,
                candidates: candidates.map(\.candidate)
            )
        }

        let titleMatchCount = candidates.reduce(0) { count, candidate in
            count + (Self.titleMatches(item.title, candidateTitle: candidate.candidate.title) ? 1 : 0)
        }
        let frameMatchCount = candidates.reduce(0) { count, candidate in
            guard let frame = candidate.candidate.frame else { return count }
            return count + (Self.framesAreClose(frame, item.bounds) ? 1 : 0)
        }
        Logger.activator.notice(
            "AX no matching window pid=\(item.pid, privacy: .public) windowPID=\(item.windowProcessIdentifier, privacy: .public) windowID=\(item.id, privacy: .public) appWindows=\(windows.count, privacy: .public) scanned=\(candidates.count, privacy: .public) bounded=\(candidateScanWasBounded, privacy: .public) titleMatches=\(titleMatchCount, privacy: .public) frameMatches=\(frameMatchCount, privacy: .public) windowsMs=\(windowsMs, format: .fixed(precision: 1), privacy: .public) candidatesMs=\(candidatesMs, format: .fixed(precision: 1), privacy: .public) decisionMs=\(decisionMs, format: .fixed(precision: 1), privacy: .public)"
        )
        return nil
    }

    /// Every window lookup (activate, close, snap), matched or not, in one
    /// `activation_ax_match` row under the caller's correlation ID.
    private func recordLookup(_ lookup: WindowLookupDiagnostics, item: WindowActionTarget) {
        var fields = lookup.fields
        fields["pid"] = .int(Int(item.pid))
        fields["window_pid"] = .int(Int(item.windowProcessIdentifier))
        fields["window_id"] = .int(Int(item.id))
        PerformanceDiagnostics.record("activation_ax_match", fields: fields)
    }

    private func logMatchDecision(
        action: String,
        item: WindowActionTarget,
        match: MatchedWindow,
        raiseResult: AXError,
        mainResult: AXError,
        focusResult: AXError,
        unminimizeResult: AXError? = nil
    ) {
        let unminimizeRaw = unminimizeResult?.rawValue ?? Int32.min
        if match.decision.reason == "window-id" {
            // Identity match reads no title/frame/main/focus metadata.
            Logger.activator.info(
                "AX target action=\(action, privacy: .public) pid=\(item.pid, privacy: .public) windowPID=\(item.windowProcessIdentifier, privacy: .public) windowID=\(item.id, privacy: .public) candidates=\(match.candidateCount, privacy: .public) chosenIndex=\(match.decision.index, privacy: .public) reason=window-id raiseResult=\(raiseResult.rawValue, privacy: .public) mainResult=\(mainResult.rawValue, privacy: .public) focusResult=\(focusResult.rawValue, privacy: .public) unminimizeResult=\(unminimizeRaw, privacy: .public)"
            )
            return
        }
        Logger.activator.info(
            "AX target action=\(action, privacy: .public) pid=\(item.pid, privacy: .public) windowPID=\(item.windowProcessIdentifier, privacy: .public) windowID=\(item.id, privacy: .public) candidates=\(match.candidateCount, privacy: .public) chosenIndex=\(match.decision.index, privacy: .public) reason=\(match.decision.reason, privacy: .public) titleMatches=\(match.decision.titleMatchCount, privacy: .public) frameMatches=\(match.decision.frameMatchCount, privacy: .public) frameDistance=\(match.decision.frameDistanceBucket, privacy: .public) chosenMain=\(match.decision.chosenIsMain, privacy: .public) chosenFocused=\(match.decision.chosenIsFocused, privacy: .public) raiseResult=\(raiseResult.rawValue, privacy: .public) mainResult=\(mainResult.rawValue, privacy: .public) focusResult=\(focusResult.rawValue, privacy: .public) unminimizeResult=\(unminimizeRaw, privacy: .public)"
        )
    }

    private func axString(_ attribute: String, on element: AXUIElement) -> String? {
        var rawValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &rawValue) == .success else {
            return nil
        }

        return rawValue as? String
    }

    private func axBool(_ attribute: String, on element: AXUIElement) -> Bool {
        var rawValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &rawValue) == .success,
              let rawValue,
              CFGetTypeID(rawValue) == CFBooleanGetTypeID() else {
            return false
        }

        return CFBooleanGetValue((rawValue as! CFBoolean))
    }

    private func axFrame(on element: AXUIElement) -> CGRect? {
        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?

        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionValue) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeValue) == .success,
              let positionValue,
              let sizeValue,
              CFGetTypeID(positionValue) == AXValueGetTypeID(),
              CFGetTypeID(sizeValue) == AXValueGetTypeID() else {
            return nil
        }

        let positionAX = positionValue as! AXValue
        let sizeAX = sizeValue as! AXValue

        var point = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(positionAX, .cgPoint, &point)
        AXValueGetValue(sizeAX, .cgSize, &size)

        return CGRect(origin: point, size: size)
    }

    private func setFrame(_ frame: CGRect, on window: AXUIElement) -> Bool {
        var origin = frame.origin
        var size = frame.size
        guard let positionValue = AXValueCreate(.cgPoint, &origin),
              let sizeValue = AXValueCreate(.cgSize, &size) else {
            return false
        }

        guard WindowActionIntent.permitsSideEffect else { return false }
        let positionResult = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, positionValue)
        guard WindowActionIntent.permitsSideEffect else { return false }
        let sizeResult = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeValue)
        return positionResult == .success && sizeResult == .success
    }

    /// Internal so tests can verify the tolerance logic without going through
    /// a real AX walk.
    static func framesAreClose(_ lhs: CGRect, _ rhs: CGRect, tolerance: CGFloat = 12) -> Bool {
        return abs(lhs.origin.x - rhs.origin.x) < tolerance
            && abs(lhs.origin.y - rhs.origin.y) < tolerance
            && abs(lhs.width - rhs.width) < tolerance
            && abs(lhs.height - rhs.height) < tolerance
    }

    static func bestMatchIndex(
        for item: WindowActionTarget,
        candidates: [WindowMatchCandidate],
        preferNonMainOnTies: Bool = false,
        requireUniqueEvidence: Bool = false
    ) -> Int? {
        bestMatchDecision(
            for: item,
            candidates: candidates,
            preferNonMainOnTies: preferNonMainOnTies,
            requireUniqueEvidence: requireUniqueEvidence
        )?.index
    }

    static func bestMatchIndex(
        for item: WindowItem,
        candidates: [WindowMatchCandidate],
        preferNonMainOnTies: Bool = false,
        requireUniqueEvidence: Bool = false
    ) -> Int? {
        bestMatchIndex(
            for: item.actionTarget,
            candidates: candidates,
            preferNonMainOnTies: preferNonMainOnTies,
            requireUniqueEvidence: requireUniqueEvidence
        )
    }

    static func bestMatchDecision(
        for item: WindowActionTarget,
        candidates: [WindowMatchCandidate],
        preferNonMainOnTies: Bool = false,
        requireUniqueEvidence: Bool = false,
        candidateScanIsComplete: Bool = true,
        requireWindowIdentity: Bool = false
    ) -> WindowMatchDecision? {
        guard !candidates.isEmpty else { return nil }
        if !SyntheticWindowID.isSynthetic(item.id),
           requireWindowIdentity || candidates.contains(where: { $0.windowID != nil }) {
            let matches = candidates.enumerated().filter { $0.element.windowID == item.id }
            guard matches.count == 1, let match = matches.first else { return nil }
            return decision((index: match.offset, candidate: match.element), reason: "window-id",
                            item: item, titleMatchCount: 0, frameMatchCount: 0)
        }
        // Uniqueness in a prefix is not proof of identity. Close/snap must not
        // act on a sibling when the actual target was beyond the scan budget.
        guard !requireUniqueEvidence || candidateScanIsComplete else { return nil }

        let indexedCandidates = candidates.enumerated().map { (index: $0.offset, candidate: $0.element) }
        let exactTitleMatches = indexedCandidates.filter {
            titleMatches(item.title, candidateTitle: $0.candidate.title)
        }

        if requireUniqueEvidence {
            return uniqueEvidenceDecision(
                for: item,
                indexedCandidates: indexedCandidates,
                exactTitleMatches: exactTitleMatches
            )
        }
        let titleFiltered = exactTitleMatches.isEmpty ? indexedCandidates : exactTitleMatches

        let exactFrameMatches = titleFiltered.filter { indexedCandidate in
            guard let frame = indexedCandidate.candidate.frame else { return false }
            return framesAreClose(frame, item.bounds)
        }
        if let bestFrameMatch = bestFrameCandidate(
            in: exactFrameMatches,
            for: item,
            preferNonMainOnTies: preferNonMainOnTies
        ) {
            return decision(
                bestFrameMatch,
                reason: "frame-close",
                item: item,
                titleMatchCount: exactTitleMatches.count,
                frameMatchCount: exactFrameMatches.count
            )
        }

        let frameFallbackCandidates = titleFiltered.filter { $0.candidate.frame != nil }
        if let bestFrameFallback = bestFrameCandidate(
            in: frameFallbackCandidates,
            for: item,
            preferNonMainOnTies: preferNonMainOnTies
        ) {
            return decision(
                bestFrameFallback,
                reason: exactTitleMatches.isEmpty ? "closest-frame-no-title" : "closest-frame",
                item: item,
                titleMatchCount: exactTitleMatches.count,
                frameMatchCount: exactFrameMatches.count
            )
        }

        guard let fallback = bestFallbackCandidate(
            in: titleFiltered,
            for: item,
            preferNonMainOnTies: preferNonMainOnTies
        ) else { return nil }
        return decision(
            fallback,
            reason: exactTitleMatches.isEmpty ? "fallback-no-title" : "fallback-title",
            item: item,
            titleMatchCount: exactTitleMatches.count,
            frameMatchCount: exactFrameMatches.count
        )
    }

    private static func uniqueEvidenceDecision(
        for item: WindowActionTarget,
        indexedCandidates: [(index: Int, candidate: WindowMatchCandidate)],
        exactTitleMatches: [(index: Int, candidate: WindowMatchCandidate)]
    ) -> WindowMatchDecision? {
        let frameMatches = indexedCandidates.filter { indexedCandidate in
            guard let frame = indexedCandidate.candidate.frame else { return false }
            return framesAreClose(frame, item.bounds)
        }

        if !item.title.isEmpty, exactTitleMatches.count == 1, let match = exactTitleMatches.first {
            return decision(
                match,
                reason: "unique-title",
                item: item,
                titleMatchCount: 1,
                frameMatchCount: frameMatches.count
            )
        }

        if !item.title.isEmpty, exactTitleMatches.count > 1 {
            let titleAndFrameMatches = exactTitleMatches.filter { indexedCandidate in
                guard let frame = indexedCandidate.candidate.frame else { return false }
                return framesAreClose(frame, item.bounds)
            }
            guard titleAndFrameMatches.count == 1, let match = titleAndFrameMatches.first else {
                return nil
            }
            return decision(
                match,
                reason: "unique-title-frame",
                item: item,
                titleMatchCount: exactTitleMatches.count,
                frameMatchCount: 1
            )
        }

        guard frameMatches.count == 1, let match = frameMatches.first else {
            return nil
        }
        return decision(
            match,
            reason: "unique-frame",
            item: item,
            titleMatchCount: item.title.isEmpty ? 0 : exactTitleMatches.count,
            frameMatchCount: 1
        )
    }

    private static func bestFrameCandidate(
        in candidates: [(index: Int, candidate: WindowMatchCandidate)],
        for item: WindowActionTarget,
        preferNonMainOnTies: Bool
    ) -> (index: Int, candidate: WindowMatchCandidate)? {
        guard !candidates.isEmpty else { return nil }

        return candidates.min { lhs, rhs in
            guard let lhsFrame = lhs.candidate.frame,
                  let rhsFrame = rhs.candidate.frame else {
                return lhs.index < rhs.index
            }

            let lhsDistance = frameDistance(lhsFrame, item.bounds)
            let rhsDistance = frameDistance(rhsFrame, item.bounds)
            if lhsDistance != rhsDistance {
                return lhsDistance < rhsDistance
            }

            return prefers(
                lhs.candidate,
                over: rhs.candidate,
                preferNonMainOnTies: preferNonMainOnTies,
                lhsIndex: lhs.index,
                rhsIndex: rhs.index
            )
        }
    }

    private static func bestFallbackCandidate(
        in candidates: [(index: Int, candidate: WindowMatchCandidate)],
        for item: WindowActionTarget,
        preferNonMainOnTies: Bool
    ) -> (index: Int, candidate: WindowMatchCandidate)? {
        guard !candidates.isEmpty else { return nil }

        return candidates.min { lhs, rhs in
            prefers(
                lhs.candidate,
                over: rhs.candidate,
                preferNonMainOnTies: preferNonMainOnTies,
                lhsIndex: lhs.index,
                rhsIndex: rhs.index
            )
        }
    }

    private static func titleMatches(_ itemTitle: String, candidateTitle: String?) -> Bool {
        itemTitle.isEmpty || candidateTitle == itemTitle
    }

    private static func frameDistance(_ lhs: CGRect, _ rhs: CGRect) -> CGFloat {
        abs(lhs.origin.x - rhs.origin.x)
            + abs(lhs.origin.y - rhs.origin.y)
            + abs(lhs.width - rhs.width)
            + abs(lhs.height - rhs.height)
    }

    private static func frameDistanceBucket(_ distance: CGFloat?) -> String {
        guard let distance else { return "none" }
        switch distance {
        case ..<12:
            return "lt12"
        case ..<50:
            return "lt50"
        case ..<200:
            return "lt200"
        default:
            return "gte200"
        }
    }

    private static func decision(
        _ match: (index: Int, candidate: WindowMatchCandidate),
        reason: String,
        item: WindowActionTarget,
        titleMatchCount: Int,
        frameMatchCount: Int
    ) -> WindowMatchDecision {
        let distance = match.candidate.frame.map { frameDistance($0, item.bounds) }
        return WindowMatchDecision(
            index: match.index,
            reason: reason,
            titleMatchCount: titleMatchCount,
            frameMatchCount: frameMatchCount,
            frameDistanceBucket: frameDistanceBucket(distance),
            chosenIsMain: match.candidate.isMain,
            chosenIsFocused: match.candidate.isFocused
        )
    }

    private static func prefers(
        _ lhs: WindowMatchCandidate,
        over rhs: WindowMatchCandidate,
        preferNonMainOnTies: Bool,
        lhsIndex: Int,
        rhsIndex: Int
    ) -> Bool {
        if preferNonMainOnTies {
            let lhsPenalty = currentWindowPenalty(lhs)
            let rhsPenalty = currentWindowPenalty(rhs)
            if lhsPenalty != rhsPenalty {
                return lhsPenalty < rhsPenalty
            }
        }

        return lhsIndex < rhsIndex
    }

    private static func currentWindowPenalty(_ candidate: WindowMatchCandidate) -> Int {
        (candidate.isMain ? 1 : 0) + (candidate.isFocused ? 1 : 0)
    }

    static func snapFrame(inVisibleFrame visibleFrame: CGRect, screenFrame: CGRect, to edge: WindowSnapEdge) -> CGRect {
        let halfWidth = visibleFrame.width / 2
        let halfHeight = visibleFrame.height / 2
        let topY = visibleFrame.minY
        let bottomY = topY + halfHeight

        switch edge {
        case .left:
            return CGRect(
                x: visibleFrame.minX,
                y: topY,
                width: halfWidth,
                height: visibleFrame.height
            )
        case .right:
            return CGRect(
                x: visibleFrame.midX,
                y: topY,
                width: halfWidth,
                height: visibleFrame.height
            )
        case .top:
            return CGRect(
                x: visibleFrame.minX,
                y: topY,
                width: visibleFrame.width,
                height: halfHeight
            )
        case .bottom:
            return CGRect(
                x: visibleFrame.minX,
                y: bottomY,
                width: visibleFrame.width,
                height: halfHeight
            )
        }
    }

    static func toAXScreenRect(_ rect: CGRect, rootScreenFrame: CGRect) -> CGRect {
        CGRect(
            x: rect.minX,
            y: rootScreenFrame.maxY - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }

    private static func axScreenGeometries(from screens: [NSScreen]) -> [ScreenGeometry] {
        axScreenGeometries(from: screens.map { ScreenGeometry(frame: $0.frame, visibleFrame: $0.visibleFrame) })
    }

    /// NSScreen.screens lists the primary display first. Quartz/AX's origin is
    /// that display's top-left, even when another display extends above it.
    static func axScreenGeometries(from screens: [ScreenGeometry]) -> [ScreenGeometry] {
        guard let primary = screens.first else { return [] }
        return screens.map { screen in
            ScreenGeometry(
                frame: toAXScreenRect(screen.frame, rootScreenFrame: primary.frame),
                visibleFrame: toAXScreenRect(screen.visibleFrame, rootScreenFrame: primary.frame)
            )
        }
    }

    static func bestScreen(for windowFrame: CGRect, candidates: [ScreenGeometry]) -> ScreenGeometry? {
        guard !candidates.isEmpty else { return nil }

        let midpoint = CGPoint(x: windowFrame.midX, y: windowFrame.midY)
        var bestCandidate = candidates[0]
        var bestScore = intersectionArea(windowFrame, candidates[0].visibleFrame)

        for candidate in candidates.dropFirst() {
            let score = intersectionArea(windowFrame, candidate.visibleFrame)
            if score > bestScore {
                bestCandidate = candidate
                bestScore = score
            }
        }

        if bestScore > 0 {
            return bestCandidate
        }

        if let containing = candidates.first(where: { $0.visibleFrame.contains(midpoint) }) {
            return containing
        }

        return candidates.min {
            centerDistanceSquared(from: $0.visibleFrame, to: midpoint) < centerDistanceSquared(from: $1.visibleFrame, to: midpoint)
        }
    }

    private static func intersectionArea(_ lhs: CGRect, _ rhs: CGRect) -> CGFloat {
        let intersection = lhs.intersection(rhs)
        guard !intersection.isNull else { return 0 }
        return intersection.width * intersection.height
    }

    private static func centerDistanceSquared(from rect: CGRect, to point: CGPoint) -> CGFloat {
        let dx = rect.midX - point.x
        let dy = rect.midY - point.y
        return dx * dx + dy * dy
    }
}
