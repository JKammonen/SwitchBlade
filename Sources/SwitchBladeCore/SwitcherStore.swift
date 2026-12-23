import Carbon.HIToolbox
import Combine
import Foundation
import os.log
import SwiftUI

actor WindowActionCoordinator {
    private var isRunning = false

    /// nil means another window operation still owns the single action lane.
    /// The lane stays occupied until detached AX/AppKit work actually returns,
    /// even when the caller task is cancelled meanwhile.
    func run<Result: Sendable>(
        priority: TaskPriority = .userInitiated,
        operation: @escaping @Sendable () -> Result
    ) async -> Result? {
        guard !isRunning else { return nil }
        isRunning = true
        defer { isRunning = false }
        return await Task.detached(priority: priority, operation: operation).value
    }
}

/// Serialize observation scans so rapid same-app focus events cannot fan out
/// concurrent AX walks. Cancelled queued observations do no work.
private actor WindowFocusResolutionLane {
    func resolve(_ capture: WindowFocusCapture) -> WindowItem? {
        let start = ProcessInfo.processInfo.systemUptime
        let cancelledBefore = Task.isCancelled
        let item = cancelledBefore ? nil : capture.resolve()
        PerformanceDiagnostics.record("foreground_focus_resolution", fields: [
            "pid": .int(Int(capture.pid)), "window_id": .int(Int(item?.id ?? 0)),
            "outcome": .string(cancelledBefore ? "cancelled-before-resolution" : (item == nil ? "unresolved" : "resolved")),
            "cancelled_after": .bool(Task.isCancelled),
            "milliseconds": .double((ProcessInfo.processInfo.systemUptime - start) * 1_000)
        ])
        return item
    }
}

/// Observable store backing the SwitcherView. Holds the visible items + the
/// current selection and coordinates between the catalog (window listing),
/// activator (window activation/close/quit/hide), and permission service.
///
/// Preview caching and MRU bookkeeping live in dedicated helper types
/// (`PreviewCacheStore`, `MRUTracker`) — this class only orchestrates them.
@MainActor
final class SwitcherStore: ObservableObject {
    @Published private(set) var items: [WindowItem] = [] {
        didSet {
            // Minimized-window and stale-cache refreshes may change the row count
            // after the panel is already on screen. Keep its frame in sync.
            guard oldValue.count != items.count, !items.isEmpty, isVisible else { return }
            onVisibleItemCountChanged?(items.count)
        }
    }
    @Published private(set) var isVisible = false
    @Published private(set) var permissionState: PermissionState
    @Published private(set) var panelColumnCount = 1
    @Published private(set) var panelTileWidth: CGFloat = 220
    @Published var selectedID: WindowItem.ID?
    @Published private var failedActivationID: WindowItem.ID?

    var selectedWindowActivationFailed: Bool {
        failedActivationID != nil && selectedID == failedActivationID
    }

    var onShow: (() -> Void)?
    var onHide: (() -> Void)?
    /// A finished window action left the panel on screen; it needs the keyboard back.
    var onPanelNeedsFocus: (() -> Void)?
    /// The panel closed without a switch. Activates the given app if SwitchBlade
    /// is still the active app without a window; returns whether it did.
    var onReturnFocus: ((pid_t) -> Bool)?
    var onOpenSettings: (() -> Void)?
    var onOpenPermissionSettings: ((PermissionKind) -> Void)?
    var onPreparePanel: ((Int) -> Void)?
    var onVisibleItemCountChanged: ((Int) -> Void)?

    var relevantMissingPermissions: [PermissionKind] {
        permissionState.missingPermissions(for: SwitchBladeSettings.shared.previewMode)
    }

    var primaryMissingPermission: PermissionKind? {
        relevantMissingPermissions.first
    }

    var permissionMessage: String? {
        permissionState.message(for: SwitchBladeSettings.shared.previewMode)
    }

    /// True from the moment the first Cmd+Tab fires until the panel is hidden.
    /// Used so Command-release is detected even when the async show is still in flight.
    /// Derived from `phase` (anything but `.idle`); kept as public surface for
    /// `AppDelegate`'s modifier-release tracking and the test suite.
    var isSwitching: Bool { phase != .idle }

    /// Single source of truth for the open lifecycle. Folded in the formerly
    /// interacting booleans `hasPreparedHiddenOpen` / `commitWhenOpenCompletes` /
    /// `isShowingStaleCachedItems`. `isSwitching` is derived from this (above) and
    /// `isVisible` is mirrored into a `@Published` (below) for surface stability.
    private enum OpenPhase: Equatable {
        case idle                                  // not switching, not visible
        case resolving(commitWhenReady: Bool)      // off-main items resolution in flight
        case previewHidden(showingStale: Bool)     // items resolved, panel deferred for fast release
        case visible(showingStale: Bool)           // panel on screen
    }

    private var phase: OpenPhase = .idle {
        didSet {
            let nowVisible: Bool
            if case .visible = phase { nowVisible = true } else { nowVisible = false }
            if isVisible != nowVisible { isVisible = nowVisible }
            recordFocusDiagnostic("focus_tracking_phase", fields: [
                "previous_phase": .string(focusPhaseName(oldValue))
            ])
        }
    }

    private let catalog: WindowSnapshotProviding
    private let activator: WindowActivating
    private let permissionService: PermissionProviding
    private let previewCache: PreviewCacheStore
    private let mruTracker: MRUTracker
    private let performanceMetrics: SwitcherPerformanceMetrics
    private let switchBladePID: pid_t
    private let bundleIdentifierForPID: @MainActor (pid_t) -> String?

    private var previewLoadTask: Task<Void, Never>?
    private var pendingPreviewRefreshIDs: Set<CGWindowID> = []
    private var minimizedMergeTask: Task<Void, Never>?
    private var openRefreshTask: Task<Void, Never>?
    private var staleCacheHealTask: Task<Void, Never>?
    private var contentCacheWarmupTask: Task<Void, Never>?
    private var openItemsWarmupTask: Task<Void, Never>?
    private var panelShowTimer: PanelShowTimer?
    private var panelShowScheduleID = 0
    private var previewWarmupTask: Task<Void, Never>?
    private var launchPreviewsPending = false
    private var focusedRankUpgradeTask: Task<Void, Never>?
    private var backgroundedFocusRankTask: Task<Void, Never>?
    /// External app use must survive a panel open. App history is recorded
    /// immediately; exact AX focus waits until the panel/action releases it.
    private var deferredFocusedWindowPID: pid_t?
    private var focusDiagnosticTask: Task<Void, Never>?
    private var lastFocusDiagnosticState: String?
    private var lastFocusDiagnosticUptime: TimeInterval = 0
    private var windowActionTask: Task<Void, Never>?
    private var windowActionID: UUID?
    private var windowActionGeneration = 0
    private let windowActionCoordinator: WindowActionCoordinator
    /// Main-actor mirror of the coordinator lane. `hide()` drops
    /// `windowActionTask` while detached AX work still owns the lane, so the
    /// task handle alone cannot tell whether a new action would be accepted.
    private var isWindowActionLaneBusy = false
    /// The panel may take key status only while no window action is running: a
    /// switch in flight has already handed activation to its target.
    var panelMayTakeFocus: Bool { isVisible && windowActionTask == nil && !isWindowActionLaneBusy }
    /// Modifier release seen while a close was running; replayed when it ends.
    private var releasedDuringClose = false
    private var activeActionIsClose = false
    /// Quit and hide send one request and then wait up to 2 s for its effect,
    /// for example while the app asks about unsaved work. They never touch
    /// window focus, so they run beside the window-action lane instead of
    /// blocking navigation and later switches.
    private struct AppRequest {
        enum Kind: String { case quit, hide }
        let id = UUID()
        let kind: Kind
        let pid: pid_t
        let itemID: WindowItem.ID
    }
    private var pendingAppRequests: [AppRequest] = []
    /// Apps that quit or were hidden while this panel was open. They must not
    /// get focus back, and a scan from before a quit must not list them again.
    private var departedApps: [pid_t: AppRequest.Kind] = [:]
    private struct DeferredCycle {
        let startedAt: UInt64
        var delta: Int
        var presses = 1
        var released = false
    }
    private enum DeferredCycleOutcome { case success, recovery, unverified }
    private var deferredCycle: DeferredCycle?
    private var deferredOpening: DeferredCycle?
    private var deferredOpeningAllowsCommit = true
    private var activeActivationTargetPID: pid_t?
    private var activeActionIntent: WindowActionIntent?
    // Previous-switch gestures are serialized by isResolvingPreviousSwitch.
    private var previousSwitchWasSuperseded = false
    private var previousSwitchIntentGeneration = 0
    // Injected by tests; AppDelegate also reconciles the monitor's release edge
    // with this live read, so a delayed old release cannot commit a recovery panel.
    var deferredInputClock: () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }
    var deferredModifierFlags: () -> CGEventFlags = { CGEventSource.flagsState(.combinedSessionState) }
    var shouldTrackModifierRelease: Bool { isVisible || isSwitching || deferredCycle != nil }

    private func deferredAge(_ input: DeferredCycle) -> Double {
        HotkeyMonitor.eventDelayMilliseconds(from: input.startedAt, to: deferredInputClock())
    }
    private func logDeferredCycle(_ input: DeferredCycle, outcome: String) {
        PerformanceDiagnostics.record("hotkey_deferred_action_in_flight", fields: [
            "age_ms": .double(deferredAge(input)), "press_count": .int(input.presses),
            "cycle_delta": .int(input.delta), "released": .bool(input.released),
            "outcome": .string(outcome)
        ])
    }
    private func discardDeferredCycle(_ reason: String) {
        if let input = deferredCycle { logDeferredCycle(input, outcome: reason) }
        if let input = deferredOpening { logDeferredCycle(input, outcome: reason) }
        deferredCycle = nil
        deferredOpening = nil
    }
    private func deferCycle(_ delta: Int, timestamp: UInt64) {
        if let input = deferredCycle, deferredAge(input) > 400 { discardDeferredCycle("expired-before-next-press") }
        if var input = deferredCycle {
            // The deadline belongs to the first press, not to key repeat.
            input.delta = max(-1024, min(1024, input.delta + delta))
            input.presses = min(1024, input.presses + 1)
            input.released = false
            deferredCycle = input
        } else { deferredCycle = DeferredCycle(startedAt: timestamp, delta: delta) }
        logDeferredCycle(deferredCycle!, outcome: "queued")
    }
    private func resumeDeferredCycle(_ outcome: DeferredCycleOutcome) {
        guard !isWindowActionLaneBusy, windowActionTask == nil, let input = deferredCycle else { return }
        guard input.startedAt <= deferredInputClock(), deferredAge(input) <= 400 else {
            discardDeferredCycle("expired"); return
        }
        // Sampling the configured modifier wins over a missed/reordered edge.
        let held = deferredModifierFlags().contains(SwitchBladeSettings.shared.modifier.cgFlag)
        deferredCycle = nil
        var observed = input
        observed.released = !held
        logDeferredCycle(observed, outcome: "resumed-\(held ? "held" : "released")-\(outcome)")
        if isVisible {
            moveSelection(input.delta)
            // A failure/recovery panel never commits an already-released gesture.
            return
        }
        if outcome == .unverified {
            // Cancelled native work may still have moved focus. The old completion
            // deliberately did not publish MRU facts; use normal fresh opening.
            cachedOpenItems = []
            cachedOpenItemsNeedResnapshot = true
        }
        deferredOpening = input
        deferredOpeningAllowsCommit = held || outcome != .recovery
        beginCycle(delta: input.delta, commitWhenReady: !held && outcome != .recovery)
    }

    private var settingsCancellables: Set<AnyCancellable> = []
    private var inFlightVisibleSnapshot: InFlightVisibleSnapshot?
    private var previewGeneration = 0
    private var settingsGeneration = 0
    private var pendingOpenRequestedAt: Date?
    private var pendingOpenCycleDelta: Int?
    private var activeOpenRequestedAt: Date?
    private var currentOpenSource: String?
    private var cachedOpenItems: [WindowItem] = []
    private var cachedOpenItemsUpdatedAt: Date?
    private var minimizedCache = MinimizedWindowCache()
    /// Set when app focus changes outside the switcher after the cache was
    /// built. The cached list may still be young by timestamp, but its first
    /// item can now point at the wrong frontmost app for a fast Cmd+Tab.
    private var cachedOpenItemsNeedResnapshot = false
    private let workspaceNotificationCenter: NotificationCenter
    nonisolated(unsafe) private var activationObserver: Any?
    /// Prevents the tile under the mouse from stealing selection when the panel first appears.
    private var hoverEnabled = false
    private var currentAppPID: pid_t?
    private var previousAppPID: pid_t?
    private var pendingActivationMeasurements: [pid_t: [PendingActivationMeasurement]] = [:]
    /// True while a previous-app switch is resolving its off-main snapshot.
    /// Serializes the gesture so a second rapid double-tap can't run against the
    /// PID the first one is about to mutate.
    private var isResolvingPreviousSwitch = false

    /// Timestamp of the most recent Cmd+Tab cycle. Used by handleAppActivation
    /// to decide whether the user is actively switcher-using and therefore
    /// worth keeping the SCKit cache warm for. Initialised so the first launch
    /// gets a warmup grace window after `applicationDidFinishLaunching`.
    private var lastSwitcherUse: Date = Date()
    /// Don't warm SCKit for app activations more than this long after the user
    /// last touched the switcher. Keeps the cost truly zero for idle users.
    /// Injectable so tests can shorten the window without sleeping for a minute.
    private let activationWarmupWindow: TimeInterval
    private let cachedOpenItemsMaxAge: TimeInterval
    private let initialPanelShowDelayNanoseconds: UInt64
    private let deferredPreviewCaptureBudget: Int
    private let focusedRankUpgradeDelayNanoseconds: UInt64

    private final class InFlightVisibleSnapshot {
        let diagnosticID: String
        let startedUptime = ProcessInfo.processInfo.systemUptime
        let task: Task<VisibleWindowSnapshot, Never>

        init(diagnosticID: String, task: Task<VisibleWindowSnapshot, Never>) {
            self.diagnosticID = diagnosticID
            self.task = task
        }
    }

    private var openDiagnosticID = UUID().uuidString
    private var lastReturnedSnapshotDiagnosticID: String?
    private var lastReturnedSnapshotFocus: WindowItem?
    private var lastReturnedSnapshotStartedUptime: TimeInterval = 0
    private var openRequestedUptime: TimeInterval = 0
    /// Exact source focus observed before this open's panel can deactivate it.
    /// This is open-scoped evidence, never cached membership or a late AX guess.
    private struct OpenSourceFocus {
        let openID: String
        let settingsGeneration: Int
        let item: WindowItem
    }
    private var sourceFocusBeforePanel: OpenSourceFocus?
    private let windowFocusObserver: WindowFocusObserving?
    private struct ForegroundFocus {
        let id = UUID()
        let pid: pid_t
        let task: Task<WindowItem?, Never>
    }
    private var foregroundFocus: ForegroundFocus?
    private var focusHistoryGeneration = 0
    /// Recent app activations in notification order. A selection completing
    /// after another app activated is stale even if that app is its source.
    private var appActivationSequence = 0
    private var recentAppActivations: [(sequence: Int, pid: pid_t)] = []
    /// Bumped by every open and selection; an outcome probe of an older
    /// selection is discarded rather than measuring a newer switch.
    private var activationOutcomeGeneration = 0
    /// Keep the signed step until membership settles. With one visible row
    /// both Tab and Shift-Tab initially resolve to zero. Until the user moves
    /// the selection, a membership reconciliation re-applies this *step*, not
    /// the stale row's ID: a newly discovered frontmost window shifts every
    /// row down by one, a closed source window shifts them up.
    private var openingCycleDelta: Int?
    private var selectionMovedSinceOpen = false
    private var activationOutcomeProbeTask: Task<Void, Never>?
    private let windowStackReader: WindowStackReading
    private let activationOutcomeProbeDelayNanoseconds: UInt64
    private var focusMembershipInvalidatedAt: TimeInterval?
    private let focusResolutionLane = WindowFocusResolutionLane()

    private final class PanelShowTimer: @unchecked Sendable {
        let workItem: DispatchWorkItem

        init(workItem: DispatchWorkItem) {
            self.workItem = workItem
        }

        func cancel() {
            workItem.cancel()
        }
    }

    private struct PendingActivationMeasurement {
        let id: UUID
        let requestedAt: Date
        let context: String
        let source: String
        let windowID: WindowItem.ID?
    }

    init(
        catalog: WindowSnapshotProviding,
        activator: WindowActivating,
        permissionService: PermissionProviding,
        windowFocusObserver: WindowFocusObserving? = nil,
        userDefaults: UserDefaults = .standard,
        previewCache: PreviewCacheStore = PreviewCacheStore(),
        mruTracker: MRUTracker? = nil,
        performanceMetrics: SwitcherPerformanceMetrics = SwitcherPerformanceMetrics(),
        activationWarmupWindow: TimeInterval = 60,
        cachedOpenItemsMaxAge: TimeInterval = 30,
        initialPanelShowDelayNanoseconds: UInt64 = 0,
        deferredPreviewCaptureBudget: Int = 12,
        focusedRankUpgradeDelayNanoseconds: UInt64 = 150_000_000,
        workspaceNotificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        initialFrontmostAppPID: pid_t? = NSWorkspace.shared.frontmostApplication?.processIdentifier,
        switchBladePID: pid_t = getpid(),
        bundleIdentifierForPID: @escaping @MainActor (pid_t) -> String? = {
            NSRunningApplication(processIdentifier: $0)?.bundleIdentifier
        },
        windowStackReader: WindowStackReading = SystemWindowStackReader(),
        activationOutcomeProbeDelayNanoseconds: UInt64 = 150_000_000,
        windowActionCoordinator: WindowActionCoordinator = WindowActionCoordinator()
    ) {
        self.windowActionCoordinator = windowActionCoordinator
        self.windowStackReader = windowStackReader
        self.activationOutcomeProbeDelayNanoseconds = activationOutcomeProbeDelayNanoseconds
        self.catalog = catalog
        self.windowFocusObserver = windowFocusObserver
        self.activator = activator
        self.permissionService = permissionService
        self.permissionState = permissionService.currentState()
        self.previewCache = previewCache
        self.mruTracker = mruTracker ?? MRUTracker(userDefaults: userDefaults)
        self.performanceMetrics = performanceMetrics
        self.activationWarmupWindow = activationWarmupWindow
        self.cachedOpenItemsMaxAge = cachedOpenItemsMaxAge
        self.initialPanelShowDelayNanoseconds = initialPanelShowDelayNanoseconds
        self.deferredPreviewCaptureBudget = max(0, deferredPreviewCaptureBudget)
        self.focusedRankUpgradeDelayNanoseconds = focusedRankUpgradeDelayNanoseconds
        self.workspaceNotificationCenter = workspaceNotificationCenter
        self.currentAppPID = initialFrontmostAppPID
        self.switchBladePID = switchBladePID
        self.bundleIdentifierForPID = bundleIdentifierForPID
        windowFocusObserver?.shouldCaptureFocus = { [weak self] in
            guard let self else { return false }
            return !self.isSwitching && !self.isVisible && self.windowActionTask == nil && !self.isWindowActionLaneBusy
        }
        windowFocusObserver?.onMembershipInvalidated = { [weak self] pid in
            guard let self, pid == self.currentAppPID, !self.isSwitching,
                  !self.isVisible, !self.isWindowActionLaneBusy else { return }
            self.cachedOpenItemsNeedResnapshot = true
            self.focusMembershipInvalidatedAt = ProcessInfo.processInfo.systemUptime
        }
        windowFocusObserver?.onFocus = { [weak self] capture in
            self?.handleWindowFocus(capture)
        }
        windowFocusObserver?.observe(pid: initialFrontmostAppPID)
        startFocusDiagnosticSamplingIfNeeded()

        activationObserver = workspaceNotificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            // Pull the pid out before bridging actors so we don't transfer the
            // non-Sendable Notification across the isolation boundary. queue:
            // .main guarantees we're already on the main thread; assumeIsolated
            // just appeases the compiler.
            let pid = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?
                .processIdentifier
            MainActor.assumeIsolated {
                guard let self, let pid else { return }
                self.handleAppActivation(pid: pid)
            }
        }

        Publishers.CombineLatest4(
            SwitchBladeSettings.shared.$previewMode,
            SwitchBladeSettings.shared.$windowScope,
            SwitchBladeSettings.shared.$hiddenAppsText,
            SwitchBladeSettings.shared.$sortOrder
        )
        .dropFirst()
        .sink { [weak self] _ in
            MainActor.assumeIsolated {
                self?.invalidateDisplayCachesForSettingsChange()
            }
        }
        .store(in: &settingsCancellables)
    }

    /// Internal entry point for the NSWorkspace activation observer, also
    /// callable directly from tests so the notification queue / RunLoop
    /// plumbing doesn't have to be exercised under XCTest.
    func handleAppActivation(pid: pid_t) {
        startFocusDiagnosticSamplingIfNeeded()
        let pendingSelfActivation = recordObservedActivationIfNeeded(pid: pid)
        // Our own focus return can be reported after the next switch started.
        // It is not a newer user choice and must not make that switch stale.
        if pendingSelfActivation?.source != Self.focusReturnSource {
            appActivationSequence &+= 1
            recentAppActivations.append((appActivationSequence, pid))
            if recentAppActivations.count > 32 { recentAppActivations.removeFirst() }
        }
        departedApps[pid] = nil
        if pid != switchBladePID, pid != activeActivationTargetPID, pendingSelfActivation == nil {
            activeActionIntent?.invalidate()
            previousSwitchIntentGeneration &+= 1
            let wasOpening = deferredOpening != nil
            discardDeferredCycle("external-activation")
            // The app asked to quit came forward itself, normally to ask about
            // unsaved work. It owns the keyboard now, so the panel must go.
            if wasOpening || (isVisible && pendingAppRequests.contains { $0.pid == pid }) { hide() }
        }
        let externalWhileSwitching = pid != switchBladePID && isSwitching && pendingSelfActivation == nil
        let exactSelectionActivation = activeActivationTargetPID == pid && pendingSelfActivation?.windowID != nil
        let disposition: String
        if pid == switchBladePID { disposition = "ignored-own-app" }
        else if externalWhileSwitching { disposition = isVisible ? "deferred-focus-visible" : "deferred-focus-switching" }
        else if exactSelectionActivation { disposition = "exact-self-activation" }
        else if isVisible { disposition = "ignored-visible" }
        else if isSwitching { disposition = "ignored-switching" }
        else if pendingSelfActivation?.windowID != nil { disposition = "exact-self-activation" }
        else { disposition = "track-app-and-resolve-focus" }
        recordFocusDiagnostic("app_activation_received", fields: [
            "pid": .int(Int(pid)), "outcome": .string(disposition),
            "self_activation": .bool(pendingSelfActivation != nil),
            "target_window_id": .int(Int(pendingSelfActivation?.windowID ?? 0))
        ])
        if pid != switchBladePID, !isSwitching || externalWhileSwitching || exactSelectionActivation {
            // A newer external activation supersedes any deferred app, even
            // when its PID equals the tracked one. Own panel activation does not.
            deferredFocusedWindowPID = nil
            if externalWhileSwitching {
                // A real visit, including a return to the source PID, makes
                // the original pre-panel window capture stale.
                sourceFocusBeforePanel = nil
            }
            if currentAppPID != pid {
                let backgroundedPID = currentAppPID
                let departingFocus = foregroundFocus
                foregroundFocus = nil
                focusHistoryGeneration &+= 1
                // Do NOT discard the backgrounded app's cached preview here.
                // Dropping it made that app — usually the next Cmd+Tab target —
                // flash its icon for a beat until a fresh capture landed. Keep the
                // preview and let the next open's capture replace it in place
                // (stale-while-revalidate); a briefly-stale thumbnail beats a blank.
                previousAppPID = currentAppPID
                currentAppPID = pid
                cachedOpenItemsNeedResnapshot = true
                // An exact self-initiated window switch already moved the
                // selected rank to the front through rememberSelection. Do not
                // reinterpret the previous app's post-transition AX focus as a
                // second user focus event: multi-window apps such as Outlook can
                // report a different sibling after the programmatic raise/focus.
                if !isSwitching, pendingSelfActivation?.windowID == nil,
                   let backgroundedPID,
                   backgroundedPID != switchBladePID {
                    scheduleBackgroundedWindowRankUpgrade(
                        pid: backgroundedPID,
                        expectedCurrentPID: pid, capturedFocus: departingFocus
                    )
                }
            }
            // A window-targeted self-activation was already recorded exactly by
            // rememberSelection at commit; re-tracking it would only stack an
            // identity-only rank on top of the concrete one. App-level self
            // switches (windowID nil, e.g. the fast previous-app path) fall
            // through on purpose: the exact window is unknown, so they need
            // the same coarse track + AX upgrade as an external activation.
            if pendingSelfActivation?.windowID == nil {
                let bundleIdentifier = bundleIdentifierForPID(pid)
                mruTracker.trackSystemActivation(pid, in: items, bundleIdentifier: bundleIdentifier)
                if isSwitching {
                    deferredFocusedWindowPID = pid
                } else {
                    scheduleFocusedWindowRankUpgrade(pid: pid)
                }
            }
        }
        windowFocusObserver?.observe(pid: pid == switchBladePID ? nil : currentAppPID)
        recordFocusDiagnostic("app_activation_processed", fields: [
            "pid": .int(Int(pid)), "outcome": .string(disposition),
            "observer_requested_pid": .int(Int(pid == switchBladePID ? -1 : (currentAppPID ?? -1)))
        ])
        // Opportunistic cache warmup — gated on recent-use so we don't burn
        // cycles for users who haven't touched the switcher in a while.
        guard Date().timeIntervalSince(lastSwitcherUse) < activationWarmupWindow else { return }
        scheduleContentCacheWarmup(delayNanoseconds: 250_000_000)
        scheduleOpenItemsCacheWarmup(context: "app activation", delayNanoseconds: 250_000_000)
        schedulePreviewCacheWarmup(context: "app activation", delayNanoseconds: 250_000_000)
    }

    private func resumeDeferredFocusedWindowTracking() {
        guard !isSwitching, windowActionTask == nil, !isWindowActionLaneBusy,
              let pid = deferredFocusedWindowPID else { return }
        guard currentAppPID == pid else {
            deferredFocusedWindowPID = nil
            recordFocusDiagnostic("deferred_focus_upgrade", fields: [
                "pid": .int(Int(pid)), "outcome": .string("discarded-newer-app")
            ])
            return
        }
        recordFocusDiagnostic("deferred_focus_upgrade", fields: [
            "pid": .int(Int(pid)), "outcome": .string("resumed")
        ])
        windowFocusObserver?.observe(pid: pid)
        scheduleFocusedWindowRankUpgrade(pid: pid)
    }

    deinit {
        contentCacheWarmupTask?.cancel()
        openItemsWarmupTask?.cancel()
        openRefreshTask?.cancel()
        panelShowTimer?.cancel()
        staleCacheHealTask?.cancel()
        activationOutcomeProbeTask?.cancel()
        previewWarmupTask?.cancel()
        focusedRankUpgradeTask?.cancel()
        backgroundedFocusRankTask?.cancel()
        focusDiagnosticTask?.cancel()
        windowActionTask?.cancel()
        minimizedMergeTask?.cancel()
        if let activationObserver {
            workspaceNotificationCenter.removeObserver(activationObserver)
        }
    }

    @discardableResult
    func refreshPermissionState(_ state: PermissionState? = nil) -> Bool {
        let current = state ?? permissionService.currentState()
        guard current != permissionState else { return false }
        permissionState = current
        if !isSwitching, current.hasAccessibility {
            windowFocusObserver?.observe(pid: currentAppPID)
        }
        return true
    }

    func invalidateCaptureCache(reason: String) async {
        await catalog.invalidateContentCache(reason: reason)
    }

    func handleActiveSpaceChange() async {
        // A fresh-in-time cache can still belong to a different Space. Drop
        // membership and in-flight work before any actor suspension.
        invalidateDisplayCachesForSettingsChange(preserveConcretePreviews: true)
        cancelPanelShow()
        let generation = settingsGeneration
        let openID = openDiagnosticID
        let wasVisible = isVisible
        if isSwitching {
            let commitWhenReady: Bool
            if case .resolving(let pendingCommit) = phase {
                commitWhenReady = pendingCommit
            } else {
                commitWhenReady = false
            }
            // Releasing the modifier during the transition must resolve a new
            // target, never activate an old Space's selected window.
            enterResolving(commitWhenReady: commitWhenReady)
            items = []
            if wasVisible { onHide?() }
        }
        PerformanceDiagnostics.record("active_space_changed", fields: [
            "visible": .bool(wasVisible),
            "switching": .bool(isSwitching)
        ])
        await invalidateCaptureCache(reason: "active space changed")
        // Coalesce fullscreen transition notifications before enumerating.
        try? await Task.sleep(nanoseconds: 150_000_000)
        guard !Task.isCancelled, settingsGeneration == generation,
              isSwitching, openDiagnosticID == openID else { return }

        let startedAt = Date()
        let snapshot = await snapshotVisibleOnlyOffMain(priority: .userInitiated)
        guard !Task.isCancelled, settingsGeneration == generation,
              isSwitching, !isVisible, openDiagnosticID == openID else { return }
        let fallbacks = await openingFallbacks(for: snapshot)
        guard !Task.isCancelled, settingsGeneration == generation,
              isSwitching, !isVisible, openDiagnosticID == openID else { return }
        let ordered = orderItems(mruTracker.orderedForDisplay(
            from: snapshot, context: "space-change", snapshotDiagnosticID: lastReturnedSnapshotDiagnosticID
        ))
        openFromOrderedItems(
            ordered, openStart: startedAt, queueMs: nil, permissionMs: 0,
            snapshotMs: Date().timeIntervalSince(startedAt) * 1000,
            orderMs: 0, source: "space-change", openingFallbacks: fallbacks
        )
    }

    /// `limit` nil captures every capturable window in scope: used after a
    /// launch, when the in-memory preview cache is empty (previews are never
    /// persisted). Routine warmups keep the cheap four-window budget.
    func warmPreviewCache(context: String, limit: Int? = 4) async {
        guard SwitchBladeSettings.shared.previewMode != .iconsOnly else { return }
        guard !isVisible, !isSwitching else { return }
        let generation = settingsGeneration

        let visibleSnapshot = await snapshotVisibleOnlyOffMain()
        guard !Task.isCancelled,
              settingsGeneration == generation,
              !isVisible,
              !isSwitching else { return }
        let orderedItems = orderItems(mruTracker.orderedForDisplay(from: visibleSnapshot, context: "warm-preview", snapshotDiagnosticID: lastReturnedSnapshotDiagnosticID))
        let stabilizedItems = includingRetainedCurrentAppWindows(
            orderedItems,
            context: context
        )
        let cacheItems = updateCachedOpenItems(stabilizedItems)
        let windowIDs = stabilizedItems
            .filter { !$0.isMinimized && $0.canCapturePreview }
            .map(\.windowID)
        if limit == nil { launchPreviewsPending = true }
        let initialWindowIDs = launchPreviewsPending ? windowIDs : Array(windowIDs.prefix(limit ?? windowIDs.count))
        await warmVisiblePreviews(initialWindowIDs, cacheItems: cacheItems, generation: generation, context: context)
        guard launchPreviewsPending || stabilizedItems.contains(where: \.isOffSpaceSibling),
              !Task.isCancelled, settingsGeneration == generation,
              !isVisible, !isSwitching else { return }
        await warmRetainedPreviews(visible: stabilizedItems, generation: generation)
        guard !Task.isCancelled, settingsGeneration == generation, !isVisible, !isSwitching else { return }
        launchPreviewsPending = false
    }

    private func warmVisiblePreviews(_ initialWindowIDs: [CGWindowID], cacheItems: [WindowItem],
                                     generation: Int, context: String) async {
        guard !initialWindowIDs.isEmpty else { return }
        guard !Task.isCancelled else { return }

        let start = Date()
        let previews = await catalog.capturePreviews(
            for: initialWindowIDs,
            maxCount: nil,
            maxConcurrentCaptures: min(4, initialWindowIDs.count),
            allowedOffscreenWindowIDs: []
        )
        guard !Task.isCancelled,
              settingsGeneration == generation,
              !isVisible,
              !isSwitching else { return }
        let classifications = await PreviewCacheStore.classifyCapturedFrames(previews)
        guard !Task.isCancelled,
              settingsGeneration == generation,
              !isVisible,
              !isSwitching else { return }
        recordRejectedBlankFrames(classifications)
        let acceptedPreviews = previewCache.record(
            previews,
            liveItems: cacheItems,
            classifications: classifications
        )
        primeHiddenDisplayItems(cacheItems)
        let ms = Date().timeIntervalSince(start) * 1000
        Logger.switcher.info(
            "Preview cache warmup (\(context, privacy: .public)): \(acceptedPreviews.count, privacy: .public)/\(initialWindowIDs.count, privacy: .public) in \(ms, format: .fixed(precision: 1), privacy: .public) ms"
        )
    }

    /// Relaunch restores observations, never pixels. Verify membership afresh
    /// without adding synthetic rows to the visible snapshot or changing MRU.
    private func warmRetainedPreviews(visible: [WindowItem], generation: Int) async {
        let hosts = Set(visible.map(\.pid))
        let siblings = visible.filter(\.isOffSpaceSibling)
        let includeFallbacks = launchPreviewsPending && catalog.hasOffSpaceCandidates(excluding: hosts)
        guard !siblings.isEmpty || includeFallbacks else { return }
        // A cold AX lookup can exhaust the opening deadline. Retry once off
        // the interaction path, also covering deferred first-white frames.
        for attempt in 1...2 {
            let rows = includeFallbacks ? await catalog.verifiedOpeningFallbacks(excluding: hosts) : []
            guard !Task.isCancelled, settingsGeneration == generation, !isVisible, !isSwitching else { return }
            var owners: [CGWindowID: pid_t] = [:]
            for row in rows + siblings where !row.isTitleRedacted {
                guard let key = row.retainedPreviewKey,
                      previewCache.hydrated(row, liveItems: rows).preview == nil else { continue }
                owners[key.windowID] = key.ownerPID
            }
            if owners.isEmpty && !includeFallbacks { return }
            if !owners.isEmpty {
                let previews = await catalog.captureRetainedPreviews(owners: owners)
                let classifications = await PreviewCacheStore.classifyCapturedFrames(previews)
                guard !Task.isCancelled, settingsGeneration == generation, !isVisible, !isSwitching else { return }
                recordRejectedBlankFrames(classifications)
                let accepted = previewCache.record(previews, liveItems: visible,
                    classifications: classifications, retainedOwners: owners)
                PerformanceDiagnostics.record(launchPreviewsPending ? "launch_retained_previews" : "sibling_previews", fields: [
                    "requested": .int(owners.count), "accepted": .int(accepted.count), "attempt": .int(attempt)
                ])
                let resolvedHosts = hosts.union(rows.map(\.pid))
                if accepted.count == owners.count,
                   !includeFallbacks || !catalog.hasOffSpaceCandidates(excluding: resolvedHosts) { return }
            }
            guard attempt == 1, !Task.isCancelled else { return }
            do { try await Task.sleep(nanoseconds: 80_000_000) } catch { return }
        }
    }

    /// Moves the selection while the panel is visible. The cold-open path lives
    /// in `requestCycle`; `requestCycle` only calls this once `isVisible` is true,
    /// so there is no synchronous-open branch here anymore.
    func cycle(forward: Bool) {
        Logger.switcher.notice("cycle: enter isVisible=\(self.isVisible, privacy: .public)")
        // Mark "the user is using the switcher right now" so handleAppActivation
        // knows it's worth warming the SCKit cache on app switches for the next
        // ~minute. Idle users (haven't pressed Cmd+Tab in a while) skip the warmup.
        lastSwitcherUse = Date()
        contentCacheWarmupTask?.cancel()
        openItemsWarmupTask?.cancel()
        previewWarmupTask?.cancel()
        permissionState = permissionService.currentState()

        moveSelection(forward ? 1 : -1)
    }

    /// Entry point for the CGEventTap hotkey callback. Keep this cheap so
    /// macOS does not disable the tap while SwitchBlade enumerates windows.
    func requestCycle(forward: Bool, eventTimestamp: UInt64? = nil) {
        // An owned native lane still defers this input. A previous gesture
        // merely awaiting membership must not run after this newer open.
        if isResolvingPreviousSwitch && !isWindowActionLaneBusy { previousSwitchIntentGeneration &+= 1 }
        windowFocusObserver?.cancelPendingFocusReads()
        startFocusDiagnosticSamplingIfNeeded()
        Logger.switcher.notice("requestCycle: enter isVisible=\(self.isVisible, privacy: .public) isSwitching=\(self.isSwitching, privacy: .public)")
        // A close leaves the panel open, so navigation there needs no waiting.
        if windowActionTask != nil || isWindowActionLaneBusy, !(isVisible && activeActionIsClose) {
            deferCycle(forward ? 1 : -1, timestamp: eventTimestamp ?? deferredInputClock())
            return
        }
        if isVisible {
            cycle(forward: forward)
            return
        }
        if case .previewHidden = phase {
            showPreparedPanelIfNeeded()
            moveSelection(forward ? 1 : -1)
            return
        }
        // Preserve navigation input while the first off-main snapshot is still
        // resolving. Starting another open would duplicate the work, but dropping
        // the key-down makes rapid Cmd+Tab stop one window early.
        if isSwitching {
            // A fresh explicit gesture owns this opening now; do not let the
            // previous released recovery gesture suppress its new release.
            if let input = deferredOpening {
                logDeferredCycle(input, outcome: "superseded-by-new-open-input")
                deferredOpening = nil
            }
            pendingOpenCycleDelta = (pendingOpenCycleDelta ?? 0) + (forward ? 1 : -1)
            return
        }

        beginCycle(delta: forward ? 1 : -1, commitWhenReady: false)
    }

    private func beginCycle(delta: Int, commitWhenReady: Bool) {
        lastSwitcherUse = Date()
        contentCacheWarmupTask?.cancel()
        openItemsWarmupTask?.cancel()
        openRefreshTask?.cancel()
        cancelPanelShow()
        previewWarmupTask?.cancel()
        pendingOpenRequestedAt = Date()
        openRequestedUptime = ProcessInfo.processInfo.systemUptime
        pendingOpenCycleDelta = delta
        activeOpenRequestedAt = pendingOpenRequestedAt
        enterResolving(commitWhenReady: commitWhenReady)

        staleCacheHealTask?.cancel()
        staleCacheHealTask = nil
        activationOutcomeGeneration &+= 1
        openDiagnosticID = UUID().uuidString
        sourceFocusBeforePanel = nil
        PerformanceDiagnostics.record("open_cache_decision", fields: [
            "open_id": .string(openDiagnosticID),
            "cached_count": .int(cachedOpenItems.count),
            "current_pid": .int(Int(currentAppPID ?? -1)),
            "cached_current_app_count": .int(cachedOpenItems.filter { $0.pid == currentAppPID }.count),
            "cache_fresh": .bool(isCachedOpenItemsFresh()),
            "needs_resnapshot": .bool(cachedOpenItemsNeedResnapshot)
        ])

        if !cachedOpenItems.isEmpty {
            if focusMembershipInvalidatedAt != nil || cachedOpenItems.contains(where: \.isOffSpaceSibling) ||
                catalog.hasOffSpaceCandidates(excluding: Set(cachedOpenItems.map(\.pid))) {
                openFromFreshSnapshotOffMain()
                return
            }
            if cachedOpenItemsNeedResnapshot {
                if let rebasedItems = rebasedCachedOpenItemsForCurrentApp() {
                    Logger.switcher.info(
                        "Using rebased cached open items after external activation"
                    )
                    let openStart = Date()
                    let queueMs = pendingOpenRequestedAt.map { openStart.timeIntervalSince($0) * 1000 } ?? 0
                    pendingOpenRequestedAt = nil
                    openFromOrderedItems(
                        rebasedItems,
                        openStart: openStart,
                        queueMs: queueMs,
                        permissionMs: 0,
                        snapshotMs: 0,
                        orderMs: 0,
                        source: "rebased-cached",
                        updateCachedItems: false,
                        showingStaleCachedItems: true
                    )
                    scheduleStaleCacheHealingIfNeeded()
                    Task { @MainActor [weak self] in
                        await Task.yield()
                        self?.refreshPermissionState()
                    }
                    return
                }
                Logger.switcher.info(
                    "Bypassing cached open items after external activation changed the frontmost app"
                )
                openFromFreshSnapshotOffMain()
                return
            }
            if cachedOpenItemsRequireFreshSnapshotForCurrentApp() {
                Logger.switcher.info(
                    "Bypassing cached open items: current app has several or no cached rows"
                )
                openFromFreshSnapshotOffMain()
                return
            }
            let cacheIsFresh = isCachedOpenItemsFresh()
            let openStart = Date()
            let queueMs = pendingOpenRequestedAt.map { openStart.timeIntervalSince($0) * 1000 } ?? 0
            pendingOpenRequestedAt = nil
            openFromOrderedItems(
                cachedOpenItems,
                openStart: openStart,
                queueMs: queueMs,
                permissionMs: 0,
                snapshotMs: 0,
                orderMs: 0,
                source: cacheIsFresh ? "cached" : "stale-cached",
                updateCachedItems: false,
                showingStaleCachedItems: true
            )
            // Age measures preview freshness, not membership. A window may
            // appear or close without an app activation or an AX notification.
            // Keep immediate first paint, then reconcile a fresh scope snapshot.
            scheduleStaleCacheHealingIfNeeded()
            Task { @MainActor [weak self] in
                await Task.yield()
                self?.refreshPermissionState()
            }
            return
        }

        openFromFreshSnapshotOffMain()
    }

    func handleKeyDown(_ event: NSEvent) -> Bool {
        guard isVisible else {
            return false
        }

        let switcherModifier = SwitchBladeSettings.shared.modifier.nsFlag
        let snapModifier = Self.snapShortcutModifier(for: switcherModifier)
        guard !Self.isVoiceOverChord(event.modifierFlags) else {
            return false
        }
        switch Int(event.keyCode) {
        case Int(kVK_RightArrow) where Self.panelShortcutMatches(
            flags: event.modifierFlags,
            required: snapModifier,
            switcherModifier: switcherModifier
        ):
            snapSelected(to: .right)
            return true
        case Int(kVK_LeftArrow) where Self.panelShortcutMatches(
            flags: event.modifierFlags,
            required: snapModifier,
            switcherModifier: switcherModifier
        ):
            snapSelected(to: .left)
            return true
        case Int(kVK_UpArrow) where Self.panelShortcutMatches(
            flags: event.modifierFlags,
            required: snapModifier,
            switcherModifier: switcherModifier
        ):
            snapSelected(to: .top)
            return true
        case Int(kVK_DownArrow) where Self.panelShortcutMatches(
            flags: event.modifierFlags,
            required: snapModifier,
            switcherModifier: switcherModifier
        ):
            snapSelected(to: .bottom)
            return true
        case Int(kVK_Tab) where Self.panelShortcutMatches(
            flags: event.modifierFlags,
            required: .shift,
            switcherModifier: switcherModifier
        ):
            moveSelection(-1)
            return true
        case Int(kVK_Tab) where Self.panelShortcutMatches(
            flags: event.modifierFlags,
            required: [],
            switcherModifier: switcherModifier
        ):
            moveSelection(1)
            return true
        case Int(kVK_RightArrow) where Self.panelShortcutMatches(
            flags: event.modifierFlags,
            required: [],
            switcherModifier: switcherModifier
        ):
            moveGridSelection(.right)
            return true
        case Int(kVK_LeftArrow) where Self.panelShortcutMatches(
            flags: event.modifierFlags,
            required: [],
            switcherModifier: switcherModifier
        ):
            moveGridSelection(.left)
            return true
        case Int(kVK_DownArrow) where Self.panelShortcutMatches(
            flags: event.modifierFlags,
            required: [],
            switcherModifier: switcherModifier
        ):
            moveGridSelection(.down)
            return true
        case Int(kVK_UpArrow) where Self.panelShortcutMatches(
            flags: event.modifierFlags,
            required: [],
            switcherModifier: switcherModifier
        ):
            moveGridSelection(.up)
            return true
        case Int(kVK_Home) where Self.panelShortcutMatches(
            flags: event.modifierFlags,
            required: [],
            switcherModifier: switcherModifier
        ):
            selectFirst()
            return true
        case Int(kVK_End) where Self.panelShortcutMatches(
            flags: event.modifierFlags,
            required: [],
            switcherModifier: switcherModifier
        ):
            selectLast()
            return true
        case Int(kVK_ANSI_Q) where Self.panelShortcutMatches(
            flags: event.modifierFlags,
            required: .command,
            switcherModifier: switcherModifier
        ):
            quitSelectedApp()
            return true
        case Int(kVK_ANSI_H) where Self.panelShortcutMatches(
            flags: event.modifierFlags,
            required: .command,
            switcherModifier: switcherModifier
        ):
            hideSelectedApp()
            return true
        case Int(kVK_ANSI_Comma) where Self.panelShortcutMatches(
            flags: event.modifierFlags,
            required: .command,
            switcherModifier: switcherModifier
        ):
            openSettings()
            return true
        case Int(kVK_Return) where Self.panelShortcutMatches(
            flags: event.modifierFlags,
            required: [],
            switcherModifier: switcherModifier
        ):
            commitSelection()
            return true
        case Int(kVK_Space) where Self.panelShortcutMatches(
            flags: event.modifierFlags,
            required: [],
            switcherModifier: switcherModifier
        ):
            commitSelection()
            return true
        case Int(kVK_Escape) where Self.panelShortcutMatches(
            flags: event.modifierFlags,
            required: [],
            switcherModifier: switcherModifier
        ):
            cancel()
            return true
        default:
            return false
        }
    }

    static func panelShortcutMatches(
        flags: NSEvent.ModifierFlags,
        required: NSEvent.ModifierFlags,
        switcherModifier: NSEvent.ModifierFlags
    ) -> Bool {
        let relevant: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
        let actual = flags.intersection(relevant)
        return actual == required || actual == required.union(switcherModifier)
    }

    static func isVoiceOverChord(_ flags: NSEvent.ModifierFlags) -> Bool {
        let actual = flags.intersection([.command, .option, .control, .shift])
        return actual.contains(.control) && actual.contains(.option)
    }

    /// Control+Option is reserved for VoiceOver. When Control is the configured
    /// switcher modifier, use Shift+Arrow for keyboard snapping so both features
    /// remain reachable without stealing VoiceOver input.
    static func snapShortcutModifier(
        for switcherModifier: NSEvent.ModifierFlags
    ) -> NSEvent.ModifierFlags {
        switcherModifier == .control ? .shift : .option
    }

    enum GridNavigationDirection {
        case left
        case right
        case up
        case down
    }

    func updatePanelColumnCount(_ columns: Int) {
        panelColumnCount = max(1, columns)
    }

    func updatePanelLayout(columns: Int, tileWidth: CGFloat) {
        panelColumnCount = max(1, columns)
        panelTileWidth = tileWidth.isFinite && tileWidth > 0 ? tileWidth : 220
    }

    static func gridNavigationIndex(
        from currentIndex: Int,
        itemCount: Int,
        columns: Int,
        direction: GridNavigationDirection
    ) -> Int {
        guard itemCount > 0 else { return 0 }
        let index = min(max(0, currentIndex), itemCount - 1)
        let columnCount = max(1, columns)
        switch direction {
        case .left:
            return max((index / columnCount) * columnCount, index - 1)
        case .right:
            let rowEnd = min(itemCount - 1, ((index / columnCount) + 1) * columnCount - 1)
            return min(rowEnd, index + 1)
        case .up:
            return max(0, index - columnCount)
        case .down:
            return min(itemCount - 1, index + columnCount)
        }
    }

    private func moveGridSelection(_ direction: GridNavigationDirection) {
        guard !items.isEmpty else { return }
        let currentIndex = selectedID.flatMap { id in items.firstIndex { $0.id == id } } ?? 0
        let targetIndex = Self.gridNavigationIndex(
            from: currentIndex,
            itemCount: items.count,
            columns: panelColumnCount,
            direction: direction
        )
        selectedID = items[targetIndex].id
        selectionMovedSinceOpen = true
    }

    private func selectFirst() {
        guard let first = items.first else { return }
        selectedID = first.id
        selectionMovedSinceOpen = true
    }

    private func selectLast() {
        guard let last = items.last else { return }
        selectedID = last.id
        selectionMovedSinceOpen = true
    }

    func hover(_ item: WindowItem) {
        guard hoverEnabled else { return }
        if selectedID != item.id { selectionMovedSinceOpen = true }
        selectedID = item.id
    }

    func choose(_ item: WindowItem) {
        guard !isWindowActionLaneBusy else { return }
        Logger.switcher.info(
            "Choose item id=\(item.id, privacy: .public) pid=\(item.pid, privacy: .public)"
        )
        selectionMovedSinceOpen = true
        selectedID = item.id
        commitSelection()
    }

    func snap(_ item: WindowItem, to edge: WindowSnapEdge) {
        guard !item.isApplicationFallback else {
            Logger.switcher.info(
                "Snap ignored for app-only item id=\(item.id, privacy: .public) pid=\(item.pid, privacy: .public)"
            )
            return
        }
        selectedID = item.id
        performSelectionAction(for: item, actionName: "snap-\(edge.rawValue)") { activator, selectedItem in
            activator.snap(selectedItem, to: edge) ? .selectedTarget : .failed
        }
    }

    func close(_ item: WindowItem) {
        guard !item.isApplicationFallback else {
            Logger.switcher.info(
                "Close ignored for app-only item id=\(item.id, privacy: .public) pid=\(item.pid, privacy: .public)"
            )
            return
        }
        let activator = self.activator
        let target = item.actionTarget
        _ = startWindowAction(
            isClose: true,
            operation: { activator.close(target) },
            completion: { [weak self] succeeded in
                guard let self else { return }
                guard succeeded else {
                    Logger.switcher.notice(
                        "Close action failed id=\(item.id, privacy: .public) pid=\(item.pid, privacy: .public); keeping item visible"
                    )
                    return
                }
                self.removeItem(withID: item.id)
            }
        )
    }

    /// Quits the entire app of the selected window. The switcher closes once
    /// the app is gone, unless the user has already moved on to another row.
    private func quitSelectedApp() { startAppRequest(.quit) }

    /// Hides all windows of the selected app, keeping the app running. The
    /// switcher closes; the items list is intact for the next cold open.
    private func hideSelectedApp() { startAppRequest(.hide) }

    private func startAppRequest(_ kind: AppRequest.Kind) {
        guard let selected = selectedItem, !pendingAppRequests.contains(where: { $0.pid == selected.pid }),
              windowActionTask == nil, !isWindowActionLaneBusy else { return }
        let request = AppRequest(kind: kind, pid: selected.pid, itemID: selected.id)
        pendingAppRequests.append(request)
        // Acting on a row is an explicit choice; a late scan must not move it.
        selectionMovedSinceOpen = true
        let activator = self.activator
        let target = selected.actionTarget
        Task { @MainActor [weak self] in
            let succeeded = await Task.detached(priority: .userInitiated) {
                switch kind {
                case .quit: activator.quit(target)
                case .hide: activator.hide(target)
                }
            }.value
            self?.completeAppRequest(request, selected: selected, succeeded: succeeded)
        }
    }

    private func completeAppRequest(_ request: AppRequest, selected: WindowItem, succeeded: Bool) {
        // A panel dismissed since then no longer belongs to this request.
        let ownsPanel = pendingAppRequests.contains { $0.id == request.id }
            && selectedID == request.itemID && panelMayTakeFocus
        pendingAppRequests.removeAll { $0.id == request.id }
        guard succeeded else {
            Logger.switcher.notice(
                "App request failed kind=\(request.kind.rawValue, privacy: .public) id=\(selected.id, privacy: .public) pid=\(selected.pid, privacy: .public); keeping panel state"
            )
            return
        }
        if isSwitching { departedApps[request.pid] = request.kind }
        guard request.kind == .quit else {
            if ownsPanel { dismiss() }
            return
        }
        mruTracker.dropAllRanks(
            forAppIdentity: selected.bundleIdentifier ?? selected.appName,
            bundleIdentifier: selected.bundleIdentifier
        )
        cachedOpenItems.removeAll { $0.pid == request.pid }
        let selectedIndex = items.firstIndex { $0.id == selectedID } ?? 0
        items.removeAll { $0.pid == request.pid }
        recordDisplayOrder(context: "quit")
        guard isVisible else { return }
        guard !ownsPanel, !items.isEmpty else {
            dismiss()
            return
        }
        // The user is already on another row, or in a newer open: keep the panel.
        if !items.contains(where: { $0.id == selectedID }) {
            selectedID = items[min(selectedIndex, items.count - 1)].id
        }
        if panelMayTakeFocus { scheduleMinimizedMerge() }
    }

    /// The configured modifier went up. Unlike Enter or a click, that is not a
    /// request to switch to an app the user just told to quit or hide.
    func handleModifierRelease() {
        if isVisible, activeActionIsClose { releasedDuringClose = true }
        if panelMayTakeFocus, deferredCycle == nil,
           let request = pendingAppRequests.first(where: { $0.pid == selectedItem?.pid }) {
            // A quit may still be refused, so that app can take focus; a hide not.
            if request.kind == .hide { departedApps[request.pid] = .hide }
            dismiss()
            return
        }
        commitSelection()
    }

    func commitSelection() {
        if var input = deferredCycle {
            input.released = true
            deferredCycle = input
            logDeferredCycle(input, outcome: "modifier-released")
            return
        }
        guard !isWindowActionLaneBusy else { return }
        if isSwitching, !isVisible {
            if case .previewHidden = phase, let item = selectedItem {
                if hiddenStaleCommitNeedsFreshSnapshot(for: item) {
                    deferHiddenStaleCommitUntilFreshSnapshot(item)
                    return
                }
                Logger.switcher.info(
                    "Commit selection from prepared hidden open item id=\(item.id, privacy: .public) pid=\(item.pid, privacy: .public)"
                )
                performSelectionAction(
                    for: item,
                    actionName: "activate"
                ) { activator, selectedItem in
                    Self.activateSelectionTarget(selectedItem, using: activator)
                }
                return
            }
            Logger.switcher.info("Commit selection deferred until open completes")
            setCommitWhenReady()
            return
        }

        guard let item = selectedItem else {
            Logger.switcher.info("Commit selection cancelled: no selected item")
            cancel()
            return
        }

        Logger.switcher.info(
            "Commit selection item id=\(item.id, privacy: .public) pid=\(item.pid, privacy: .public) isVisible=\(self.isVisible, privacy: .public) isSwitching=\(self.isSwitching, privacy: .public)"
        )
        performSelectionAction(
            for: item,
            actionName: "activate"
        ) { activator, selectedItem in
            Self.activateSelectionTarget(selectedItem, using: activator)
        }
    }

    /// Pointer input or explicit focus shortcuts supersede pending work even within the
    /// same app. AX notifications cannot distinguish our own raises from that
    /// choice; the input edge arrives before a panel click starts a new intent.
    func handleUserInteraction() {
        let hiddenOpening = isSwitching && !isVisible
        guard activeActionIntent != nil || deferredCycle != nil || deferredOpening != nil || hiddenOpening || isResolvingPreviousSwitch else { return }
        cachedOpenItemsNeedResnapshot = true
        focusMembershipInvalidatedAt = ProcessInfo.processInfo.systemUptime
        activeActionIntent?.invalidate()
        previousSwitchIntentGeneration &+= 1
        let wasOpening = deferredOpening != nil
        discardDeferredCycle("user-interaction")
        if wasOpening || hiddenOpening { hide() }
    }

    /// `returningFocus` is false when the dismissing input itself picks the next
    /// app, for example a click in another app's window.
    func cancel(returningFocus: Bool = true) {
        if returningFocus { dismiss() } else { hide() }
    }

    /// Closes the panel without a switch. Showing it made SwitchBlade the active
    /// app, and macOS does not take activation back when the panel goes away:
    /// keystrokes would reach no window until the user activates something.
    private func dismiss(cancelWindowAction: Bool = true, scheduleWarmups: Bool = true) {
        let wasVisible = isVisible
        let departed = departedApps
        hide(cancelWindowAction: cancelWindowAction, scheduleWarmups: scheduleWarmups)
        guard wasVisible, let onReturnFocus else { return }
        // Without the source app, use the most recent app with a window here.
        // Activating one that is only on another desktop would switch desktops.
        let fallbacks = items.filter { !$0.isMinimized && !$0.isOffSpaceSibling && !$0.isApplicationFallback }
        var seen: Set<pid_t> = [switchBladePID]
        for pid in [currentAppPID].compactMap({ $0 }) + fallbacks.map(\.pid)
        where departed[pid] == nil && seen.insert(pid).inserted && onReturnFocus(pid) {
            // Our own request: its notification must not supersede a newer open.
            _ = markActivationRequest(pid: pid, context: "dismiss", source: Self.focusReturnSource, windowID: nil)
            return
        }
    }

    private static let focusReturnSource = "focus-return"

    func openSettings() {
        hide()
        onOpenSettings?()
    }

    func openPrimaryPermissionSettings() {
        refreshPermissionState()
        guard let permission = primaryMissingPermission else { return }
        hide()
        onOpenPermissionSettings?(permission)
    }

    func handleModifierMouseSwitch() {
        guard SwitchBladeSettings.shared.doubleModifierSwitchEnabled else {
            Logger.switcher.info("Modifier mouse switch ignored: setting disabled")
            return
        }

        guard !isVisible, !isSwitching else {
            Logger.switcher.info("Modifier mouse switch committing current selection")
            commitSelection()
            return
        }

        switchToPreviousApplication()
    }

    func switchToPreviousApplication() {
        let switchStart = Date()
        guard SwitchBladeSettings.shared.doubleModifierSwitchEnabled else {
            Logger.switcher.info("Double modifier switch ignored: setting disabled")
            return
        }
        guard !isVisible, !isSwitching else {
            Logger.switcher.info("Double modifier switch ignored: switcher is visible or opening")
            return
        }
        // Drop a second gesture that arrives while the first is still resolving
        // its off-main snapshot. The switch path doesn't set isVisible/isSwitching,
        // so without this guard two rapid double-taps would both run and the
        // second would read the currentAppPID the first just mutated — an extra,
        // unintended switch. The synchronous predecessor couldn't interleave.
        guard !isResolvingPreviousSwitch else {
            Logger.switcher.info("Double modifier switch ignored: previous-app switch already resolving")
            return
        }

        let requestGeneration = previousSwitchIntentGeneration
        let requestedActivationSequence = appActivationSequence
        let requestedSettingsGeneration = settingsGeneration
        let requestedActionGeneration = windowActionGeneration
        let sourcePID = currentAppPID

        if let targetPID = fastPreviousApplicationPIDFromCache() {
            isResolvingPreviousSwitch = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.isResolvingPreviousSwitch = false }
                guard self.previousSwitchIntentGeneration == requestGeneration,
                      self.appActivationSequence == requestedActivationSequence,
                      self.settingsGeneration == requestedSettingsGeneration,
                      self.windowActionGeneration == requestedActionGeneration,
                      self.currentAppPID == sourcePID, !self.isVisible, !self.isSwitching else { return }
                await self.performFastPreviousApplicationSwitch(
                    targetPID: targetPID,
                    switchStart: switchStart
                )
            }
            return
        }

        // Enumerate windows off the main thread. The previous-app switch is a
        // user-facing gesture (double-tap modifier / modifier+click); doing the
        // CGWindowList walk + NSRunningApplication lookups + icon copies inline
        // on @MainActor hitched the gesture with many windows open. Every other
        // open path already snapshots off-main — this one was the holdout.
        isResolvingPreviousSwitch = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isResolvingPreviousSwitch = false }
            let orderedItems = await self.itemsForPreviousSwitchTarget()
            guard self.previousSwitchIntentGeneration == requestGeneration,
                  self.appActivationSequence == requestedActivationSequence,
                  self.settingsGeneration == requestedSettingsGeneration,
                  self.windowActionGeneration == requestedActionGeneration,
                  self.currentAppPID == sourcePID, !self.isVisible, !self.isSwitching else {
                Logger.switcher.info("Double modifier switch aborted: request superseded during snapshot")
                return
            }
            await self.performPreviousApplicationSwitch(orderedItems: orderedItems, switchStart: switchStart)
        }
    }

    private func performPreviousApplicationSwitch(orderedItems: [WindowItem], switchStart: Date) async {
        var succeeded = false
        previousSwitchWasSuperseded = false
        defer { resumeDeferredCycle(succeeded ? .success : (previousSwitchWasSuperseded ? .unverified : .recovery)) }

        let effectiveCurrentPID = orderedItems.first?.pid ?? currentAppPID
        if let targetItem = previousSwitchTarget(from: orderedItems, currentPID: effectiveCurrentPID) {
            Logger.switcher.info(
                "Double modifier switching window current=\(effectiveCurrentPID ?? -1, privacy: .public) targetWindow=\(targetItem.id, privacy: .public) targetPID=\(targetItem.pid, privacy: .public)"
            )
            let activator = self.activator
            var actionTarget = targetItem.actionTarget
            actionTarget.applicationRowCount = orderedItems.filter { $0.pid == targetItem.pid }.count
            actionTarget.accessibilityUnavailable = permissionState.needsAccessibility
            let target = actionTarget
            let activationSequenceAtStart = appActivationSequence
            guard await runActivatorOperation({
                Self.activateSelectionTarget(target, using: activator) == .selectedTarget
            }, targetPID: target.pid) else {
                Logger.switcher.notice(
                    "Double modifier window activation failed targetWindow=\(targetItem.id, privacy: .public) targetPID=\(targetItem.pid, privacy: .public); preserving app history"
                )
                return
            }
            recordPreviousSwitchFocus(targetPID: targetItem.pid, sourcePID: effectiveCurrentPID,
                activationSequenceAtStart: activationSequenceAtStart, context: "modifier-window")
            lastSwitcherUse = Date()
            mruTracker.rememberSelection(targetItem.id, in: orderedItems, context: "double-modifier-window")
            if let effectiveCurrentPID, effectiveCurrentPID != switchBladePID, effectiveCurrentPID != targetItem.pid {
                previousAppPID = effectiveCurrentPID
            }
            currentAppPID = targetItem.pid
            if deferredCycle != nil { syncCachedOpenStateAfterSelection(targetItem, liveItems: orderedItems) }
            succeeded = true
            recordPreviousSwitchDispatch(
                context: "modifier-window",
                switchStart: switchStart,
                targetPID: targetItem.pid,
                windowID: targetItem.id
            )
            return
        }

        guard let targetPID = previousApplicationPID(currentPID: effectiveCurrentPID, orderedItems: orderedItems) else {
            Logger.switcher.info(
                "Double modifier switch ignored: no previous app current=\(effectiveCurrentPID ?? -1, privacy: .public) previous=\(self.previousAppPID ?? -1, privacy: .public)"
            )
            return
        }

        Logger.switcher.info(
            "Double modifier switching app current=\(effectiveCurrentPID ?? -1, privacy: .public) target=\(targetPID, privacy: .public)"
        )
        let activator = self.activator
        let activationRequestID = markActivationRequest(
            pid: targetPID,
            context: "modifier-app",
            source: "previous-switch",
            windowID: nil
        )
        let activationSequenceAtStart = appActivationSequence
        guard await runActivatorOperation({ activator.activateApplication(pid: targetPID) }, targetPID: targetPID) else {
            cancelActivationRequest(pid: targetPID, id: activationRequestID)
            Logger.switcher.notice(
                "Double modifier app activation failed target=\(targetPID, privacy: .public); preserving app history"
            )
            return
        }
        recordPreviousSwitchFocus(targetPID: targetPID, sourcePID: effectiveCurrentPID,
            activationSequenceAtStart: activationSequenceAtStart, context: "modifier-app")
        lastSwitcherUse = Date()
        if let effectiveCurrentPID, effectiveCurrentPID != switchBladePID {
            previousAppPID = effectiveCurrentPID
        }
        currentAppPID = targetPID
        if deferredCycle != nil { cachedOpenItemsNeedResnapshot = true }
        succeeded = true
        recordPreviousSwitchDispatch(
            context: "modifier-app",
            switchStart: switchStart,
            targetPID: targetPID,
            windowID: nil
        )
    }

    private func performFastPreviousApplicationSwitch(targetPID: pid_t, switchStart: Date) async {
        var succeeded = false
        previousSwitchWasSuperseded = false
        defer { resumeDeferredCycle(succeeded ? .success : (previousSwitchWasSuperseded ? .unverified : .recovery)) }

        guard let effectiveCurrentPID = currentAppPID else { return }
        Logger.switcher.info(
            "Fast previous-app switch current=\(effectiveCurrentPID, privacy: .public) target=\(targetPID, privacy: .public)"
        )
        let activator = self.activator
        let activationRequestID = markActivationRequest(
            pid: targetPID,
            context: "modifier-fast-app",
            source: "previous-switch",
            windowID: nil
        )
        let activationSequenceAtStart = appActivationSequence
        guard await runActivatorOperation({ activator.activateApplication(pid: targetPID) }, targetPID: targetPID) else {
            cancelActivationRequest(pid: targetPID, id: activationRequestID)
            Logger.switcher.notice(
                "Fast previous-app activation failed target=\(targetPID, privacy: .public); preserving app history"
            )
            return
        }
        recordPreviousSwitchFocus(targetPID: targetPID, sourcePID: effectiveCurrentPID,
            activationSequenceAtStart: activationSequenceAtStart, context: "modifier-fast-app")
        lastSwitcherUse = Date()
        previousAppPID = effectiveCurrentPID
        currentAppPID = targetPID
        if deferredCycle != nil { cachedOpenItemsNeedResnapshot = true }
        succeeded = true
        recordPreviousSwitchDispatch(
            context: "modifier-fast-app",
            switchStart: switchStart,
            targetPID: targetPID,
            windowID: nil
        )
    }

    private func runActivatorOperation(
        _ operation: @escaping @Sendable () -> Bool,
        targetPID: pid_t
    ) async -> Bool {
        guard !isWindowActionLaneBusy else {
            Logger.switcher.notice("Window action ignored while another detached action is still running")
            return false
        }
        isWindowActionLaneBusy = true
        activeActivationTargetPID = targetPID
        let intent = WindowActionIntent()
        activeActionIntent = intent
        windowFocusObserver?.cancelPendingFocusReads()
        defer {
            isWindowActionLaneBusy = false
            activeActivationTargetPID = nil
            activeActionIntent = nil
            resumeDeferredFocusedWindowTracking()
        }
        guard let result = await windowActionCoordinator.run(operation: {
            WindowActionIntent.$current.withValue(intent) { operation() }
        }) else {
            Logger.switcher.notice("Window action ignored while another detached action is still running")
            return false
        }
        previousSwitchWasSuperseded = !intent.isValid
        return intent.isValid && result
    }

    private func previousSwitchTarget(from orderedItems: [WindowItem], currentPID: pid_t?) -> WindowItem? {
        guard orderedItems.count > 1 else { return nil }

        guard let effectiveCurrentPID = currentPID else { return nil }
        let candidate = orderedItems[1]
        guard candidate.pid == effectiveCurrentPID, candidate.pid != switchBladePID else { return nil }
        return candidate
    }

    private func itemsForPreviousSwitchTarget() async -> [WindowItem] {
        let snapshot = await snapshotVisibleOnlyOffMain(priority: .userInitiated)
        return mruTracker.orderedForDisplay(from: snapshot, context: "previous-switch-target", snapshotDiagnosticID: lastReturnedSnapshotDiagnosticID)
    }

    private func previousApplicationPID(currentPID: pid_t?, orderedItems: [WindowItem]) -> pid_t? {
        if let previousAppPID,
           previousAppPID != switchBladePID,
           previousAppPID != currentPID {
            return previousAppPID
        }

        return orderedItems.first { item in
            item.pid != switchBladePID && item.pid != currentPID
        }?.pid
    }

    private func fastPreviousApplicationPIDFromCache() -> pid_t? {
        guard let currentAppPID,
              let previousAppPID,
              previousAppPID != switchBladePID,
              previousAppPID != currentAppPID,
              isCachedOpenItemsFresh() else {
            return nil
        }

        let currentAppWindowCount = cachedOpenItems.reduce(0) { count, item in
            count + (item.pid == currentAppPID ? 1 : 0)
        }
        guard currentAppWindowCount == 1 else { return nil }

        return previousAppPID
    }

    private func snapSelected(to edge: WindowSnapEdge) {
        guard let item = selectedItem else {
            cancel()
            return
        }

        snap(item, to: edge)
    }

    private var selectedItem: WindowItem? {
        items.first(where: { $0.id == selectedID })
    }

    private nonisolated static func activateSelectionTarget(
        _ item: WindowActionTarget,
        using activator: WindowActivating
    ) -> WindowActivationResult {
        if item.isApplicationFallback {
            return activator.reopenApplication(pid: item.pid) ? .selectedTarget : .failed
        }
        return activator.activateWithResult(item)
    }

    @discardableResult
    private func performSelectionAction(
        for item: WindowItem,
        liveItems: [WindowItem]? = nil,
        actionName: String,
        source: String? = nil,
        action: @escaping @Sendable (WindowActivating, WindowActionTarget) -> WindowActivationResult
    ) -> Bool {
        let actionStart = Date()
        let liveItems = liveItems ?? items
        let actionSource = source ?? currentOpenSource ?? "unknown"
        let activator = self.activator
        let catalog = self.catalog
        var actionTarget = item.actionTarget
        actionTarget.applicationRowCount = liveItems.filter { $0.pid == item.pid }.count
        actionTarget.accessibilityUnavailable = permissionState.needsAccessibility
        let target = actionTarget
        if actionName == "activate", !isWindowActionLaneBusy { failedActivationID = nil }
        let sourceAppPID = currentAppPID
        let backgroundedPID = sourceAppPID.flatMap { pid in
            pid != item.pid && pid != switchBladePID ? pid : nil
        }
        foregroundFocus = nil
        focusHistoryGeneration &+= 1
        let originalSourceFocus = sourceFocusBeforePanel.flatMap { capture -> OpenSourceFocus? in
            guard capture.openID == openDiagnosticID, capture.settingsGeneration == settingsGeneration,
                  capture.item.pid == sourceAppPID else { return nil }
            return capture
        }
        let capturedSource = originalSourceFocus.flatMap { capture -> WindowItem? in
            capture.item.pid == backgroundedPID ? capture.item : nil
        }
        let panelMayHaveChangedSourceFocus = isVisible && liveItems.filter { $0.pid == sourceAppPID }.count > 1
        let backgroundedFocusBeforeActivation = LockedValue<WindowItem?>(capturedSource)
        // Lane wait and the action itself, measured inside the detached work.
        let executionTiming = LockedValue<(queueMs: Double?, executionMs: Double?)>((nil, nil))
        let focusDiagnosticID = UUID().uuidString
        if let capturedSource {
            recordFocusRankDecision(item: capturedSource, diagnosticID: focusDiagnosticID,
                                    context: "pre-panel-source-focus", outcome: "used-for-selection")
        }
        // One ID ties the request, the off-main activation/verification and
        // the completion rows of this selection together.
        let actionDiagnosticID = UUID().uuidString
        activationOutcomeGeneration &+= 1
        let actionContext = "selection-\(actionName)"
        let activationSequenceAtStart = appActivationSequence
        let activationRequestID = item.pid != currentAppPID
            ? PerformanceDiagnostics.$correlationID.withValue(actionDiagnosticID) {
                markActivationRequest(
                    pid: item.pid,
                    context: actionContext,
                    source: actionSource,
                    windowID: item.id
                )
            }
            : nil
        Logger.switcher.info(
            "Begin selection action=\(actionName, privacy: .public) source=\(actionSource, privacy: .public) item id=\(item.id, privacy: .public) pid=\(item.pid, privacy: .public)"
        )
        let started = startWindowAction(
            activationTargetPID: item.pid,
            onRefused: { [weak self] in
                self?.recoverFromRefusedSelectionAction(item: item, liveItems: liveItems,
                    actionName: actionName, source: actionSource)
            },
            operation: {
                let operationStart = Date()
                executionTiming.withValue { $0.queueMs = operationStart.timeIntervalSince(actionStart) * 1000 }
                if capturedSource == nil, !panelMayHaveChangedSourceFocus, let backgroundedPID {
                    backgroundedFocusBeforeActivation.value = Self.diagnosticFocusedWindow(
                        catalog: catalog, pid: backgroundedPID,
                        diagnosticID: focusDiagnosticID, context: "pre-activation-backgrounded-focus"
                    )
                }
                let executionStart = Date()
                let result = PerformanceDiagnostics.$correlationID.withValue(actionDiagnosticID) {
                    PerformanceDiagnostics.$context.withValue(actionContext) { action(activator, target) }
                }
                executionTiming.withValue { $0.executionMs = Date().timeIntervalSince(executionStart) * 1000 }
                return result
            },
            completion: { [weak self] result in
                self?.completeSelectionAction(
                    result: result,
                    item: item,
                    liveItems: liveItems,
                    actionName: actionName,
                    actionSource: actionSource,
                    sourceAppPID: sourceAppPID,
                    actionStart: actionStart,
                    activationRequestID: activationRequestID,
                    backgroundedFocusBeforeActivation: backgroundedFocusBeforeActivation.value,
                    focusDiagnosticID: focusDiagnosticID,
                    backgroundedFocusWasRequested: backgroundedPID != nil,
                    originalSourceFocus: originalSourceFocus,
                    executionTiming: executionTiming.value,
                    activationSequenceAtStart: activationSequenceAtStart,
                    actionDiagnosticID: actionDiagnosticID
                )
            }
        )
        if !started {
            if let activationRequestID {
                cancelActivationRequest(pid: item.pid, id: activationRequestID)
            }
            recoverFromRefusedSelectionAction(item: item, liveItems: liveItems, actionName: actionName, source: actionSource)
        }
        return started
    }

    /// A refused action never ran, so it is handled like a failed one: a
    /// hidden open (released modifier, resolving or prepared) becomes the
    /// visible recovery panel instead of staying in an open phase that no
    /// later Cmd+Tab can leave. A visible panel simply stays for a retry.
    private func recoverFromRefusedSelectionAction(
        item: WindowItem,
        liveItems: [WindowItem],
        actionName: String,
        source: String
    ) {
        Logger.switcher.notice(
            "Selection action refused action=\(actionName, privacy: .public) source=\(source, privacy: .public) item id=\(item.id, privacy: .public) pid=\(item.pid, privacy: .public); window-action lane busy"
        )
        PerformanceDiagnostics.record(
            "selection_action_refused",
            fields: [
                "action": .string(actionName),
                "pid": .int(Int(item.pid)),
                "source": .string(source),
                "window_id": .int(Int(item.id))
            ]
        )
        guard !isVisible else { return }
        applyDisplayItems(hydratedForDisplay(liveItems), selectedID: item.id)
        enterPreviewHidden(stale: false)
        showPreparedPanelIfNeeded()
    }

    @discardableResult
    private func startWindowAction<Result: Sendable>(
        activationTargetPID: pid_t? = nil,
        isClose: Bool = false,
        onRefused: (@MainActor () -> Void)? = nil,
        operation: @escaping @Sendable () -> Result,
        completion: @escaping @MainActor (Result) -> Void
    ) -> Bool {
        guard windowActionTask == nil, !isWindowActionLaneBusy else {
            Logger.switcher.notice("Window action ignored while another action is in flight")
            return false
        }
        let generation = windowActionGeneration
        let actionID = UUID()
        windowActionID = actionID
        isWindowActionLaneBusy = true
        activeActionIsClose = isClose
        releasedDuringClose = false
        activeActivationTargetPID = activationTargetPID
        let intent = WindowActionIntent()
        activeActionIntent = intent
        windowFocusObserver?.cancelPendingFocusReads()
        windowActionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.windowActionCoordinator.run(operation: {
                WindowActionIntent.$current.withValue(intent) { operation() }
            })
            // The lane is free once detached work returns, even when hide()
            // already cancelled and detached this caller task.
            self.isWindowActionLaneBusy = false
            self.activeActionIsClose = false
            self.activeActivationTargetPID = nil
            self.activeActionIntent = nil
            if self.windowActionID == actionID {
                self.windowActionTask = nil
                self.windowActionID = nil
            }
            // Also drains after a cancelled detached action finally releases
            // its lane; hide() may have dropped its task handle earlier.
            defer { self.resumeDeferredFocusedWindowTracking() }
            guard !Task.isCancelled, intent.isValid,
                  self.windowActionGeneration == generation else {
                if !intent.isValid {
                    PerformanceDiagnostics.record("window_action_superseded", fields: ["result": .string("superseded")])
                }
                // Supersession is cancellation, never failed-action recovery.
                if self.isSwitching { self.dismiss(cancelWindowAction: false, scheduleWarmups: false) }
                self.resumeDeferredCycle(.unverified)
                return
            }
            guard let result else {
                Logger.switcher.error("Window action lane refused an action the store believed was free")
                onRefused?()
                self.resumeDeferredCycle(.recovery)
                return
            }
            let wasVisible = self.isVisible
            completion(result)
            let failed = (result as? WindowActivationResult) == .failed || (result as? Bool) == false
            self.resumeDeferredCycle(failed ? .recovery : .success)
            if wasVisible { self.settlePanelAfterAction() }
        }
        return true
    }

    /// The action ended with the panel still open. A release that arrived during
    /// a close now does what it would have done after it; otherwise the panel
    /// takes the keyboard back from whatever the action activated.
    private func settlePanelAfterAction() {
        let released = releasedDuringClose
        releasedDuringClose = false
        guard panelMayTakeFocus else { return }
        if released, !deferredModifierFlags().contains(SwitchBladeSettings.shared.modifier.cgFlag) {
            commitSelection()
        } else {
            onPanelNeedsFocus?()
        }
    }

    private func completeSelectionAction(
        result: WindowActivationResult,
        item: WindowItem,
        liveItems: [WindowItem],
        actionName: String,
        actionSource: String,
        sourceAppPID: pid_t?,
        actionStart: Date,
        activationRequestID: UUID?,
        backgroundedFocusBeforeActivation: WindowItem?,
        focusDiagnosticID: String,
        backgroundedFocusWasRequested: Bool,
        originalSourceFocus: OpenSourceFocus?,
        executionTiming: (queueMs: Double?, executionMs: Double?),
        activationSequenceAtStart: Int,
        actionDiagnosticID: String
    ) {
        let actionMs = Date().timeIntervalSince(actionStart) * 1000
        let timingFields: [String: PerformanceMetricValue] = [
            "queue_ms": .double(executionTiming.queueMs ?? -1),
            "execution_ms": .double(executionTiming.executionMs ?? -1)
        ]
        guard result != .failed else {
            recordFocusRankDecision(item: backgroundedFocusBeforeActivation, diagnosticID: focusDiagnosticID,
                                    context: "pre-activation-backgrounded-focus", outcome: "discarded-action-failed")
            if let activationRequestID {
                cancelActivationRequest(pid: item.pid, id: activationRequestID)
            }
            Logger.switcher.notice(
                "Selection action failed action=\(actionName, privacy: .public) source=\(actionSource, privacy: .public) item id=\(item.id, privacy: .public) pid=\(item.pid, privacy: .public); preserving state"
            )
            PerformanceDiagnostics.$correlationID.withValue(actionDiagnosticID) {
                PerformanceDiagnostics.record(
                    "selection_action_failed",
                    fields: timingFields.merging([
                        "action": .string(actionName),
                        "action_ms": .double(actionMs),
                        "pid": .int(Int(item.pid)),
                        "source": .string(actionSource),
                        "window_id": .int(Int(item.id))
                    ]) { _, new in new }
                )
            }
            if let originalSourceFocus,
               originalSourceFocus.openID == openDiagnosticID,
               originalSourceFocus.settingsGeneration == settingsGeneration,
               currentAppPID == sourceAppPID || currentAppPID == item.pid {
                sourceFocusBeforePanel = originalSourceFocus
            }
            if actionName == "activate" { failedActivationID = item.id }
            if !isVisible {
                if case .resolving = phase {
                    applyDisplayItems(hydratedForDisplay(liveItems), selectedID: item.id)
                    enterPreviewHidden(stale: false)
                }
                showPreparedPanelIfNeeded()
            }
            return
        }

        // Hidden quick releases can consume the activation notification while
        // still switching. Success must reconcile history and cache itself.
        // A notification already processed for this target keeps its previous
        // app; a newer external activation must not be overwritten here.
        // PID equality alone cannot see a return to the source app while the
        // action ran; any newer non-target activation makes this result stale.
        let newerActivationElsewhere = hasAppActivation(since: activationSequenceAtStart, otherThan: item.pid)
        let selectionStillOwnsFocus = !newerActivationElsewhere
            && (currentAppPID == sourceAppPID || currentAppPID == item.pid)
        recordFocusDiagnostic("selection_focus_ownership", fields: [
            "correlation_id": .string(actionDiagnosticID),
            "pid": .int(Int(item.pid)), "window_id": .int(Int(item.id)),
            "source_pid": .int(Int(sourceAppPID ?? -1)),
            "activation_sequence_at_start": .int(activationSequenceAtStart),
            "newer_activation_elsewhere": .bool(newerActivationElsewhere),
            "selection_owns_focus": .bool(selectionStillOwnsFocus),
            "backgrounded_window_id": .int(Int(backgroundedFocusBeforeActivation?.id ?? 0)),
            "backgrounded_rank_will_update": .bool(selectionStillOwnsFocus &&
                (backgroundedFocusBeforeActivation.map { !$0.isApplicationFallback } ?? false))
        ])
        if actionName == "activate", !item.isApplicationFallback {
            scheduleActivationOutcomeProbe(item: item, result: result, ownsFocus: selectionStillOwnsFocus,
                                           correlationID: actionDiagnosticID)
        }
        if selectionStillOwnsFocus, currentAppPID != item.pid {
            if let currentAppPID, currentAppPID != switchBladePID {
                previousAppPID = currentAppPID
            }
            currentAppPID = item.pid
        }

        if selectionStillOwnsFocus, result == .selectedTarget {
            // Exact self-selection is already verified. Never replace it with
            // a post-transition scan that can report an unvisited sibling.
            deferredFocusedWindowPID = nil
            foregroundFocus = ForegroundFocus(pid: item.pid, task: Task { item })
        }
        windowFocusObserver?.observe(pid: currentAppPID)
        let rememberStart = Date()
        // A verified result that completes after a newer external activation
        // must not move the old selection ahead of that newer focus.
        if result == .selectedTarget, selectionStillOwnsFocus {
            mruTracker.rememberSelection(
                item.id,
                in: liveItems,
                context: "selection-\(actionName)-source=\(actionSource)-stale=\(currentShowingStale)"
            )
        } else if result == .applicationOnly, selectionStillOwnsFocus,
                  sourceAppPID != item.pid, item.pid != switchBladePID {
            deferredFocusedWindowPID = nil
            // A different app is now frontmost but its exact window is
            // unverified. Record the same coarse app hint an external
            // activation gets, so the backgrounded window below lands directly
            // behind it, and let the delayed AX probe upgrade the hint to the
            // window that actually has focus. The notification path does not
            // record this switch: its pending self-activation carries a window ID.
            mruTracker.trackSystemActivation(item.pid, in: liveItems, bundleIdentifier: item.bundleIdentifier)
            scheduleFocusedWindowRankUpgrade(pid: item.pid)
        }
        if selectionStillOwnsFocus, let backgroundedFocusBeforeActivation,
           !backgroundedFocusBeforeActivation.isApplicationFallback {
            recordFocusRankDecision(item: backgroundedFocusBeforeActivation, diagnosticID: focusDiagnosticID,
                                    context: "pre-activation-backgrounded-focus", outcome: "accepted")
            mruTracker.trackBackgroundedWindowFocus(
                backgroundedFocusBeforeActivation,
                context: "pre-activation-backgrounded-focus"
            )
        } else if backgroundedFocusWasRequested {
            recordFocusRankDecision(item: backgroundedFocusBeforeActivation, diagnosticID: focusDiagnosticID,
                context: "pre-activation-backgrounded-focus", outcome: selectionStillOwnsFocus
                    ? "discarded-unresolved-or-fallback" : "discarded-stale-action")
        }
        let rememberMs = Date().timeIntervalSince(rememberStart) * 1000
        let cacheSyncStart = Date()
        if selectionStillOwnsFocus, result == .selectedTarget {
            syncCachedOpenStateAfterSelection(item, liveItems: liveItems)
        } else {
            // App-only success must not pin the unverified selected sibling.
            // Rebase a single-window cache or obtain fresh multi-window order.
            cachedOpenItemsNeedResnapshot = true
        }
        let cacheSyncMs = Date().timeIntervalSince(cacheSyncStart) * 1000
        let scheduledAt = Date()
        hide(cancelWindowAction: false)
        let dispatchDelayMs = Date().timeIntervalSince(scheduledAt) * 1000
        let preHideMs = scheduledAt.timeIntervalSince(actionStart) * 1000
        let totalPrepareMs = Date().timeIntervalSince(actionStart) * 1000
        PerformanceDiagnostics.$correlationID.withValue(actionDiagnosticID) {
            PerformanceDiagnostics.record(
                "selection_action_dispatch",
                fields: timingFields.merging([
                    "action": .string(actionName),
                    "action_ms": .double(actionMs),
                    "cache_sync_ms": .double(cacheSyncMs),
                    "dispatch_delay_ms": .double(dispatchDelayMs),
                    "hide_ms": .double(dispatchDelayMs),
                    "pid": .int(Int(item.pid)),
                    "pre_hide_ms": .double(preHideMs),
                    "remember_ms": .double(rememberMs),
                    "result": .string(result.rawValue),
                    "source": .string(actionSource),
                    "total_prepare_ms": .double(totalPrepareMs),
                    "window_id": .int(Int(item.id))
                ]) { _, new in new }
            )
        }
        Logger.switcher.info(
            "Dispatch selection action=\(actionName, privacy: .public) source=\(actionSource, privacy: .public) item id=\(item.id, privacy: .public) pid=\(item.pid, privacy: .public) delay=\(dispatchDelayMs, format: .fixed(precision: 1), privacy: .public)ms"
        )
    }

    /// Diagnostic only, debug logging only: ~150 ms after a reported switch,
    /// is the selected window on screen and which normal-level windows lie
    /// above it. Bound to this selection; a newer open/selection or a user
    /// departure discards it instead of measuring someone else's switch.
    /// The lane is not held: the read runs after the action completed.
    private func scheduleActivationOutcomeProbe(
        item: WindowItem, result: WindowActivationResult, ownsFocus: Bool, correlationID: String
    ) {
        guard PerformanceDiagnostics.isEnabled else { return }
        let generation = activationOutcomeGeneration
        guard ownsFocus else {
            recordActivationOutcomeDiscard("departed-before-completion", item: item, correlationID: correlationID)
            return
        }
        let sequence = appActivationSequence
        let reader = windowStackReader
        let delay = activationOutcomeProbeDelayNanoseconds
        let ownPID = switchBladePID
        let completedAt = ProcessInfo.processInfo.systemUptime
        activationOutcomeProbeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard let self else { return }
            if let reason = self.activationOutcomeDiscardReason(generation: generation, sequence: sequence,
                                                                targetPID: item.pid) {
                return self.recordActivationOutcomeDiscard(reason, item: item, correlationID: correlationID)
            }
            let readStart = ProcessInfo.processInfo.systemUptime
            let read = await Task.detached(priority: .utility) {
                (reader.onScreenSurfacesFrontToBack(), reader.frontmostApplicationPID())
            }.value
            let readEnd = ProcessInfo.processInfo.systemUptime
            if let reason = self.activationOutcomeDiscardReason(generation: generation, sequence: sequence,
                                                                targetPID: item.pid) {
                return self.recordActivationOutcomeDiscard(reason, item: item, correlationID: correlationID)
            }
            let measurement = ActivationOutcomeProbe.measure(
                targetWindowID: item.id, targetPID: item.pid, targetOwnerPID: item.windowProcessIdentifier,
                ownPID: ownPID, surfaces: read.0, frontmostPID: read.1
            )
            var fields = ActivationOutcomeProbe.fields(for: measurement, targetPID: item.pid)
            fields["window_id"] = .int(Int(item.id))
            fields["pid"] = .int(Int(item.pid))
            fields["result"] = .string(result.rawValue)
            fields["elapsed_ms"] = .double((readEnd - completedAt) * 1000)
            fields["read_ms"] = .double((readEnd - readStart) * 1000)
            PerformanceDiagnostics.$correlationID.withValue(correlationID) {
                PerformanceDiagnostics.record("activation_outcome_probe", fields: fields)
            }
        }
    }

    private func activationOutcomeDiscardReason(generation: Int, sequence: Int, targetPID: pid_t) -> String? {
        if activationOutcomeGeneration != generation { return "superseded" }
        if isSwitching { return "switcher-open" }
        if hasAppActivation(since: sequence, otherThan: targetPID) { return "user-departed" }
        return nil
    }

    private func recordActivationOutcomeDiscard(_ reason: String, item: WindowItem, correlationID: String) {
        PerformanceDiagnostics.$correlationID.withValue(correlationID) {
            PerformanceDiagnostics.record("activation_outcome_probe_discarded", fields: [
                "reason": .string(reason),
                "window_id": .int(Int(item.id)),
                "pid": .int(Int(item.pid))
            ])
        }
    }

    // MARK: - Relaunch

    /// Nothing in flight: no open switcher, no resolving open or previous-app
    /// switch, and the window-action lane is free (a dismissed panel can still
    /// own detached AX work).
    var isIdleForRelaunch: Bool {
        !isSwitching && !isVisible && windowActionTask == nil && !isWindowActionLaneBusy
            && !isResolvingPreviousSwitch
    }

    /// Every MRU rank, most recent first, for the relaunch handoff. Concrete
    /// owners are resolved from WindowServer at write time (so minimized and
    /// other-Space windows keep rank); synthetic minimized rows take the owner
    /// the switcher knows.
    func relaunchRanks() -> [RelaunchHandoff.Rank] {
        var owners: [CGWindowID: pid_t] = [:]
        for item in freshCachedMinimizedItems() + cachedOpenItems where SyntheticWindowID.isSynthetic(item.id) {
            owners[item.id] = item.windowProcessIdentifier
        }
        return mruTracker.handoffRanks.map {
            RelaunchHandoff.Rank(windowID: $0.windowID, appIdentity: $0.appIdentity,
                                 knownOwnerPID: $0.windowID.flatMap { owners[$0] })
        }
    }

    /// Restores validated ranks in their handed-over order.
    @discardableResult
    func applyRelaunchRanks(_ entries: [RelaunchHandoff.Entry]) -> Int {
        mruTracker.restoreHandedOverRanks(entries.map { ($0.windowID, $0.appIdentity) })
        return entries.count
    }

    private func hasAppActivation(since sequence: Int, otherThan targetPID: pid_t) -> Bool {
        guard appActivationSequence != sequence else { return false }
        // Entries older than the log cannot be checked; treat overflow as newer focus.
        guard let oldest = recentAppActivations.first, oldest.sequence <= sequence + 1 else { return true }
        return recentAppActivations.contains {
            $0.sequence > sequence && $0.pid != targetPID && $0.pid != switchBladePID
        }
    }

    private func syncCachedOpenStateAfterSelection(_ item: WindowItem, liveItems: [WindowItem]) {
        guard !liveItems.isEmpty else { return }

        let reorderedItems = [item] + liveItems.filter { $0.id != item.id }
        let frontmostAdjustedItems = reorderedItems.map { candidate in
            candidate.withFrontmostState(candidate.pid == item.pid)
        }
        updateCachedOpenItems(orderItems(mruTracker.orderedForDisplay(
            from: frontmostAdjustedItems, context: "selection-cache-sync"
        )))
    }

    private func hydratedForDisplay(_ sourceItems: [WindowItem]) -> [WindowItem] {
        guard SwitchBladeSettings.shared.previewMode != .iconsOnly else {
            return sourceItems.map { $0.withPreview(nil) }
        }
        return sourceItems.map { previewCache.hydrated($0, liveItems: sourceItems) }
    }

    private func invalidateDisplayCachesForSettingsChange(preserveConcretePreviews: Bool = false) {
        failedActivationID = nil
        activeActionIntent?.invalidate()
        previousSwitchIntentGeneration &+= 1
        let wasDeferredOpening = deferredOpening != nil
        discardDeferredCycle(preserveConcretePreviews ? "space-change" : "settings-change")
        if wasDeferredOpening { hide(scheduleWarmups: false) }
        sourceFocusBeforePanel = nil
        foregroundFocus = nil
        focusHistoryGeneration &+= 1
        lastReturnedSnapshotFocus = nil
        settingsGeneration &+= 1
        previewGeneration += 1
        previewLoadTask?.cancel()
        previewLoadTask = nil
        pendingPreviewRefreshIDs.removeAll()
        minimizedMergeTask?.cancel()
        minimizedMergeTask = nil
        staleCacheHealTask?.cancel()
        staleCacheHealTask = nil
        openRefreshTask?.cancel()
        openRefreshTask = nil
        openItemsWarmupTask?.cancel()
        openItemsWarmupTask = nil
        previewWarmupTask?.cancel()
        previewWarmupTask = nil
        // A detached snapshot already executing cannot be interrupted, but its
        // old filter/scope result must never be reused after this invalidation.
        inFlightVisibleSnapshot = nil
        cachedOpenItems = []
        cachedOpenItemsUpdatedAt = nil
        minimizedCache = MinimizedWindowCache()
        cachedOpenItemsNeedResnapshot = false
        if preserveConcretePreviews {
            previewCache.prepareForSpaceChange()
        } else {
            previewCache.removeAll()
        }

        if SwitchBladeSettings.shared.previewMode == .iconsOnly {
            items = items.map { $0.withPreview(nil) }
        } else if !isVisible, !isSwitching {
            items = []
            selectedID = nil
        }
    }

    private func defaultSelectedID(in orderedItems: [WindowItem]) -> WindowItem.ID? {
        orderedItems.isEmpty ? nil : orderedItems[openingIndex(for: 1, in: orderedItems)].id
    }

    /// Row that a signed opening step lands on. Normally row 0 is the window the
    /// user is in. The front app can also be without a listed window (its last
    /// one was just closed, Finder on the desktop, an app excluded in settings)
    /// or have only an old minimized one further down. Row 0 is then already the
    /// previous window and takes the first step.
    private func openingIndex(for delta: Int, in rows: [WindowItem]) -> Int {
        let sourceLeads = currentAppPID.map { pid in
            pid == switchBladePID || rows.first.map { $0.isFrontmostApp || $0.pid == pid } ?? true
        } ?? true
        return cycleIndex(delta > 0 && !sourceLeads ? delta - 1 : delta, count: rows.count)
    }

    /// A scan that starts after the panel took activation sees SwitchBlade as
    /// the frontmost app and flags no row. Restore the flag from tracked app
    /// history; without it ordering falls back to guessing the first row.
    private func flaggingSourceApp(_ snapshot: [WindowItem]) -> [WindowItem] {
        guard let currentAppPID, !snapshot.contains(where: \.isFrontmostApp) else { return snapshot }
        return snapshot.map {
            $0.pid == currentAppPID && !$0.isOffSpaceSibling ? $0.withFrontmostState(true) : $0
        }
    }

    private func pendingOpenSelectedID(in orderedItems: [WindowItem]) -> WindowItem.ID? {
        guard !orderedItems.isEmpty else { return nil }
        guard let pendingOpenCycleDelta else {
            if let selectedID, orderedItems.contains(where: { $0.id == selectedID }) {
                return selectedID
            }
            return defaultSelectedID(in: orderedItems)
        }

        return orderedItems[openingIndex(for: pendingOpenCycleDelta, in: orderedItems)].id
    }

    private func cycleIndex(_ delta: Int, count: Int) -> Int {
        ((delta % count) + count) % count
    }

    private func orderItems(_ sourceItems: [WindowItem]) -> [WindowItem] {
        guard let first = sourceItems.first else { return [] }
        let rest = Array(sourceItems.dropFirst())

        switch SwitchBladeSettings.shared.sortOrder {
        case .recentlyUsed:
            return sourceItems
        case .appGrouped:
            return [first] + rest.sorted {
                if $0.appName.localizedCaseInsensitiveCompare($1.appName) == .orderedSame {
                    return $0.displayTitle.localizedCaseInsensitiveCompare($1.displayTitle) == .orderedAscending
                }
                return $0.appName.localizedCaseInsensitiveCompare($1.appName) == .orderedAscending
            }
        case .alphabetical:
            return [first] + rest.sorted {
                $0.displayTitle.localizedCaseInsensitiveCompare($1.displayTitle) == .orderedAscending
            }
        }
    }

    // MARK: - Open-phase mutators
    //
    // `phase` is the single source of truth for the open lifecycle. Every
    // transition routes through one of these so the lifecycle reads as a state
    // machine, not a soup of interacting flags. `isVisible` is mirrored from
    // `phase` in its didSet; `isSwitching` is derived (`phase != .idle`).

    private func enterIdle(resumeDeferredFocus: Bool = true) {
        if let input = deferredOpening {
            logDeferredCycle(input, outcome: "opening-ended")
            deferredOpening = nil
        }
        sourceFocusBeforePanel = nil
        phase = .idle
        if resumeDeferredFocus { resumeDeferredFocusedWindowTracking() }
    }

    private func enterResolving(commitWhenReady: Bool) {
        phase = .resolving(commitWhenReady: commitWhenReady)
    }

    private func setCommitWhenReady() {
        guard case .resolving = phase else { return }
        phase = .resolving(commitWhenReady: true)
    }

    private func enterPreviewHidden(stale: Bool) {
        phase = .previewHidden(showingStale: stale)
    }

    private func enterVisible(stale: Bool) {
        phase = .visible(showingStale: stale) // didSet mirrors isVisible = true
    }

    private func setShowingStale(_ stale: Bool) {
        switch phase {
        case .previewHidden:
            phase = .previewHidden(showingStale: stale)
        case .visible:
            phase = .visible(showingStale: stale)
        case .idle, .resolving:
            break
        }
    }

    /// Stale flag carried by the current display phase (false while idle/resolving).
    private var currentShowingStale: Bool {
        switch phase {
        case .previewHidden(let stale), .visible(let stale):
            return stale
        case .idle, .resolving:
            return false
        }
    }

    private func hide(
        cancelWindowAction: Bool = true,
        scheduleWarmups: Bool = true
    ) {
        failedActivationID = nil
        pendingAppRequests.removeAll()
        departedApps.removeAll()
        releasedDuringClose = false
        if cancelWindowAction {
            activeActionIntent?.invalidate()
            previousSwitchIntentGeneration &+= 1
            discardDeferredCycle("cancelled-hide")
            windowActionGeneration &+= 1
            windowActionTask?.cancel()
            windowActionTask = nil
            windowActionID = nil
        }
        previewGeneration += 1
        previewLoadTask?.cancel()
        previewLoadTask = nil
        pendingPreviewRefreshIDs.removeAll()
        minimizedMergeTask?.cancel()
        minimizedMergeTask = nil
        openItemsWarmupTask?.cancel()
        openRefreshTask?.cancel()
        // Its snapshot predates the selection; post-hide warmups refresh the
        // cache from a scan that starts after this point.
        staleCacheHealTask?.cancel()
        staleCacheHealTask = nil
        cancelPanelShow()
        previewWarmupTask?.cancel()
        enterIdle(resumeDeferredFocus: false)
        hoverEnabled = false
        pendingOpenRequestedAt = nil
        pendingOpenCycleDelta = nil
        activeOpenRequestedAt = nil
        currentOpenSource = nil
        onHide?()
        resumeDeferredFocusedWindowTracking()
        if scheduleWarmups {
            schedulePostHideWarmups()
        }
    }

    private func schedulePostHideWarmups() {
        scheduleContentCacheWarmup(delayNanoseconds: 250_000_000)
        scheduleOpenItemsCacheWarmup(context: "after hide", delayNanoseconds: 250_000_000)
    }

    private func openFromOrderedItems(
        _ orderedItems: [WindowItem],
        openStart: Date,
        queueMs: Double?,
        permissionMs: Double,
        snapshotMs: Double,
        orderMs: Double,
        source: String,
        updateCachedItems: Bool = true,
        showingStaleCachedItems: Bool = false,
        openingFallbacks: [WindowItem] = []
    ) {
        currentOpenSource = source
        // Cache membership can still be usable after a focused-window upgrade
        // changes MRU. Re-rank before selecting/showing, without another scan.
        let rankedItems = orderItems(mruTracker.orderedForDisplay(
            from: flaggingSourceApp(orderedItems), context: "open:\(source)"
        ))
        var displayOrderedItems = updateCachedItems
            ? updateCachedOpenItems(rankedItems)
            : orderedItemsWithRememberedMinimizedItems(
                rankedItems,
                context: "cached-open-display"
            )
        if !openingFallbacks.isEmpty {
            let represented = Set(displayOrderedItems.map(\.pid))
            let additions = openingFallbacks.filter { $0.isApplicationFallback && !represented.contains($0.pid) }
            minimizedCache.replaceOpeningFallbacks(additions)
            displayOrderedItems = orderItems(mruTracker.orderedForDisplay(
                from: displayOrderedItems + additions, context: "open-offscreen"
            ))
        }
        guard !displayOrderedItems.isEmpty else {
            pendingOpenCycleDelta = nil
            enterIdle()
            Logger.switcher.notice("Cycle aborted: snapshot and remembered minimized windows are empty")
            return
        }
        // Display staleness is carried into the visible/previewHidden phase by the
        // mutators at the end of this method (enterPreviewHidden / enterVisible).
        openingCycleDelta = pendingOpenCycleDelta
        let preselectedID = pendingOpenSelectedID(in: displayOrderedItems)
        pendingOpenCycleDelta = nil

        if let input = deferredOpening {
            guard deferredAge(input) <= 400 else {
                discardDeferredCycle("expired-during-open")
                hide()
                return
            }
            let held = deferredModifierFlags().contains(SwitchBladeSettings.shared.modifier.cgFlag)
            enterResolving(commitWhenReady: !held && deferredOpeningAllowsCommit)
            deferredOpening = nil
        }

        // Quick Cmd+Tab release should not pay the panel show or preview path
        // once the target window has already been resolved off-main.
        if case .resolving(let commitWhenReady) = phase, commitWhenReady {
            logOpenOrdering(source: "\(source)-quick-release", orderedItems: displayOrderedItems, selectedID: preselectedID)
            let quickSwitchMs = Date().timeIntervalSince(openStart) * 1000
            if PerformanceLoggingState.mode != .off {
                if let queueMs {
                    Logger.switcher.info(
                        "Quick release before panel show: \(displayOrderedItems.count, privacy: .public) windows ready in \(quickSwitchMs, format: .fixed(precision: 1), privacy: .public) ms; source=\(source, privacy: .public), queue=\(queueMs, format: .fixed(precision: 1), privacy: .public), permission=\(permissionMs, format: .fixed(precision: 1), privacy: .public), snapshot=\(snapshotMs, format: .fixed(precision: 1), privacy: .public), order=\(orderMs, format: .fixed(precision: 1), privacy: .public)"
                    )
                } else {
                    Logger.switcher.info(
                        "Quick release before panel show: \(displayOrderedItems.count, privacy: .public) windows ready in \(quickSwitchMs, format: .fixed(precision: 1), privacy: .public) ms; source=\(source, privacy: .public), queue=n/a, permission=\(permissionMs, format: .fixed(precision: 1), privacy: .public), snapshot=\(snapshotMs, format: .fixed(precision: 1), privacy: .public), order=\(orderMs, format: .fixed(precision: 1), privacy: .public)"
                    )
                }
            }

            // Success clears commitWhenReady through hide() → enterIdle(). A
            // failed activation is converted into a visible prepared panel.
            guard let preselectedID,
                  let item = displayOrderedItems.first(where: { $0.id == preselectedID }) else {
                Logger.switcher.notice("Quick release aborted: no selected item after snapshot")
                hide()
                return
            }

            performSelectionAction(
                for: item,
                liveItems: displayOrderedItems,
                actionName: "activate",
                source: source
            ) { activator, selectedItem in
                Self.activateSelectionTarget(selectedItem, using: activator)
            }
            return
        }

        let hydrateStart = Date()
        let hydratedItems = hydratedForDisplay(displayOrderedItems)
        let hydrateMs = Date().timeIntervalSince(hydrateStart) * 1000
        // Preselect the second item so a tap-Cmd+Tab+release toggles between
        // the two most-recent windows. With only one item, select that.
        applyDisplayItems(hydratedItems, selectedID: preselectedID)
        selectionMovedSinceOpen = false
        logOpenOrdering(source: source, orderedItems: displayOrderedItems, selectedID: selectedID)

        let cachedHits = items.filter { $0.preview != nil }.count
        let coldMs = Date().timeIntervalSince(openStart) * 1000
        let coldSummary = performanceMetrics.recordColdOpen(milliseconds: coldMs)
        var coldFields: [String: PerformanceMetricValue] = [
            "cached_hits": .int(cachedHits),
            "hydrate_ms": .double(hydrateMs),
            "milliseconds": .double(coldMs),
            "order_ms": .double(orderMs),
            "permission_ms": .double(permissionMs),
            "source": .string(source),
            "window_count": .int(displayOrderedItems.count)
        ]
        if let queueMs {
            coldFields["queue_ms"] = .double(queueMs)
        }
        coldFields["snapshot_ms"] = .double(snapshotMs)
        PerformanceDiagnostics.record("cold_open", fields: coldFields)
        if PerformanceLoggingState.mode != .off {
            if let queueMs {
                Logger.switcher.info(
                    "Cold-open: \(displayOrderedItems.count, privacy: .public) windows in \(coldMs, format: .fixed(precision: 1), privacy: .public) ms, \(cachedHits, privacy: .public) from cache; source=\(source, privacy: .public), queue=\(queueMs, format: .fixed(precision: 1), privacy: .public), permission=\(permissionMs, format: .fixed(precision: 1), privacy: .public), snapshot=\(snapshotMs, format: .fixed(precision: 1), privacy: .public), order=\(orderMs, format: .fixed(precision: 1), privacy: .public), hydrate=\(hydrateMs, format: .fixed(precision: 1), privacy: .public); rolling n=\(coldSummary.count, privacy: .public), avg=\(coldSummary.average, format: .fixed(precision: 1), privacy: .public), p95=\(coldSummary.p95, format: .fixed(precision: 1), privacy: .public), p99=\(coldSummary.p99, format: .fixed(precision: 1), privacy: .public), max=\(coldSummary.max, format: .fixed(precision: 1), privacy: .public)"
                )
            } else {
                Logger.switcher.info(
                    "Cold-open: \(displayOrderedItems.count, privacy: .public) windows in \(coldMs, format: .fixed(precision: 1), privacy: .public) ms, \(cachedHits, privacy: .public) from cache; source=\(source, privacy: .public), queue=n/a, permission=\(permissionMs, format: .fixed(precision: 1), privacy: .public), snapshot=\(snapshotMs, format: .fixed(precision: 1), privacy: .public), order=\(orderMs, format: .fixed(precision: 1), privacy: .public), hydrate=\(hydrateMs, format: .fixed(precision: 1), privacy: .public); rolling n=\(coldSummary.count, privacy: .public), avg=\(coldSummary.average, format: .fixed(precision: 1), privacy: .public), p95=\(coldSummary.p95, format: .fixed(precision: 1), privacy: .public), p99=\(coldSummary.p99, format: .fixed(precision: 1), privacy: .public), max=\(coldSummary.max, format: .fixed(precision: 1), privacy: .public)"
                )
            }
        }
        enterPreviewHidden(stale: showingStaleCachedItems)
        schedulePreparedPanelShow()
        // Minimized merge is now scheduled inside showWithPreviews so it
        // captures the post-increment previewGeneration. Capturing here would
        // race the delay-path: schedulePreparedPanelShow defers showWithPreviews
        // by initialPanelShowDelayNanoseconds, so previewGeneration would
        // still be the pre-show value, and the eventual merge-guard
        // `previewGeneration == generation` would always fail.
    }

    private func openingFallbacks(for snapshot: [WindowItem]) async -> [WindowItem] {
        let hosts = Set(snapshot.map(\.pid))
        guard !snapshot.isEmpty, catalog.hasOffSpaceCandidates(excluding: hosts) else { return [] }
        return await catalog.verifiedOpeningFallbacks(excluding: hosts)
    }

    private func openFromFreshSnapshotOffMain() {
        openRefreshTask = Task { @MainActor [weak self] in
            guard let self else { return }

            let permissionStart = Date()
            self.permissionState = self.permissionService.currentState()
            let permissionMs = Date().timeIntervalSince(permissionStart) * 1000

            let openStart = Date()
            let queueMs = self.pendingOpenRequestedAt.map { openStart.timeIntervalSince($0) * 1000 } ?? 0
            self.pendingOpenRequestedAt = nil

            let snapshotStart = Date()
            // A snapshot started before this hotkey may predate a newly
            // opened window, even when the source app has only one old row.
            let visibleSnapshot = await self.snapshotVisibleOnlyOffMain(
                priority: .userInitiated, minimumStartUptime: self.openRequestedUptime
            )
            guard !Task.isCancelled, self.isSwitching, !self.isVisible else { return }
            let openingFallbacks = await self.openingFallbacks(for: visibleSnapshot)
            let snapshotMs = Date().timeIntervalSince(snapshotStart) * 1000

            guard !Task.isCancelled, self.isSwitching, !self.isVisible else { return }

            if self.deferredFocusedWindowPID == nil, let focused = self.lastReturnedSnapshotFocus,
               self.lastReturnedSnapshotStartedUptime >= self.openRequestedUptime,
               focused.pid == self.currentAppPID, !focused.isApplicationFallback,
               visibleSnapshot.contains(where: { $0.id == focused.id && $0.pid == focused.pid }) {
                self.sourceFocusBeforePanel = OpenSourceFocus(
                    openID: self.openDiagnosticID, settingsGeneration: self.settingsGeneration, item: focused
                )
                self.recordFocusRankDecision(item: focused,
                    diagnosticID: self.lastReturnedSnapshotDiagnosticID ?? UUID().uuidString,
                    context: "pre-panel-source-focus", outcome: "captured")
            }
            let orderStart = Date()
            self.rememberFrontmostWindowFocusIfNeeded(in: visibleSnapshot)
            let snapshotOrderedItems = self.orderItems(
                self.mruTracker.orderedForDisplay(from: visibleSnapshot, context: "request-snapshot", snapshotDiagnosticID: self.lastReturnedSnapshotDiagnosticID)
            )
            let orderedItems = snapshotOrderedItems
            let orderMs = Date().timeIntervalSince(orderStart) * 1000
            self.openFromOrderedItems(
                orderedItems,
                openStart: openStart,
                queueMs: queueMs,
                permissionMs: permissionMs,
                snapshotMs: snapshotMs,
                orderMs: orderMs,
                source: "snapshot",
                openingFallbacks: openingFallbacks
            )
        }
    }

    private func scheduleStaleCacheHealingIfNeeded() {
        guard staleCacheHealTask == nil else {
            return
        }

        let openID = openDiagnosticID
        let generation = settingsGeneration
        let minimumStart = openRequestedUptime
        staleCacheHealTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.openDiagnosticID == openID { self.staleCacheHealTask = nil }
            }

            let snapshotStart = Date()
            let scannedItems = await self.snapshotVisibleOnlyOffMain(
                priority: .userInitiated, minimumStartUptime: minimumStart
            )
            // The scan can predate a quit that has completed since.
            let visibleSnapshot = scannedItems.filter { self.departedApps[$0.pid] != .quit }
            let snapshotMs = Date().timeIntervalSince(snapshotStart) * 1000

            guard !Task.isCancelled, self.openDiagnosticID == openID,
                  self.settingsGeneration == generation else { return }
            // A selection after this snapshot started owns the cache: the scan
            // still carries pre-selection frontmost state and would also clear
            // the resnapshot marker of an app-only or failed action.
            guard self.isSwitching, self.windowActionID == nil else {
                self.recordStaleHealDiscard("selection-after-snapshot", openID: openID)
                return
            }
            // CGWindowList failure also yields an empty list. Keep the
            // painted rows instead of replacing them with an empty panel.
            guard !visibleSnapshot.isEmpty else {
                self.recordStaleHealDiscard("empty-snapshot", openID: openID)
                return
            }

            let orderStart = Date()
            self.rememberFrontmostWindowFocusIfNeeded(in: visibleSnapshot)
            let orderedItems = self.orderItems(self.mruTracker.orderedForDisplay(from: self.flaggingSourceApp(visibleSnapshot), context: "stale-heal", snapshotDiagnosticID: self.lastReturnedSnapshotDiagnosticID))
            let orderMs = Date().timeIntervalSince(orderStart) * 1000
            let cacheItems = self.updateCachedOpenItems(orderedItems)

            if self.currentShowingStale {
                let hydrateMs = self.applyStaleCacheRefresh(
                    cacheItems,
                    showAfterRefresh: self.isVisible
                )
                if PerformanceLoggingState.mode != .off {
                    Logger.switcher.info(
                        "Open-items refresh after stale cache: \(cacheItems.count, privacy: .public) windows; snapshot=\(snapshotMs, format: .fixed(precision: 1), privacy: .public), order=\(orderMs, format: .fixed(precision: 1), privacy: .public), hydrate=\(hydrateMs, format: .fixed(precision: 1), privacy: .public)"
                    )
                }
            } else if PerformanceLoggingState.mode != .off {
                Logger.switcher.info(
                    "Open-items cache healed after stale cache: \(cacheItems.count, privacy: .public) windows; snapshot=\(snapshotMs, format: .fixed(precision: 1), privacy: .public), order=\(orderMs, format: .fixed(precision: 1), privacy: .public)"
                )
            }
        }
    }

    /// `didActivateApplication` does not fire when focus moves between windows
    /// of the already-frontmost app. A user-initiated fresh open has already
    /// resolved that app's focused AX window to the first same-app snapshot row,
    /// so preserve the concrete rank before another app can push an unranked
    /// sibling to snapshot fallback. Background warmups must stay non-mutating.
    private func rememberFrontmostWindowFocusIfNeeded(in snapshot: [WindowItem]) {
        // An activation during this open invalidated the original source,
        // including A -> B -> A with another sibling focused. An older scan
        // may still name A; its PID alone cannot make that focus current.
        guard isSwitching, deferredFocusedWindowPID == nil,
              let frontmost = snapshot.first(where: \.isFrontmostApp),
              !frontmost.isApplicationFallback else { return }
        let sameAppWindowCount = snapshot.reduce(0) { count, item in
            count + (item.pid == frontmost.pid ? 1 : 0)
        }
        guard sameAppWindowCount > 1 else { return }
        PerformanceDiagnostics.$correlationID.withValue(lastReturnedSnapshotDiagnosticID) {
            PerformanceDiagnostics.record("focus_rank_decision", fields: [
                "open_id": .string(openDiagnosticID),
                "context": .string("switcher-open-focus"),
                "outcome": .string("accepted-first-frontmost-row"),
                "window_id": .int(Int(frontmost.id)),
                "pid": .int(Int(frontmost.pid))
            ])
            mruTracker.trackFocusedWindowActivation(frontmost, context: "switcher-open-focus")
        }
    }

    private func recordStaleHealDiscard(_ reason: String, openID: String) {
        PerformanceDiagnostics.record("stale_heal_discarded", fields: [
            "open_id": .string(openID),
            "reason": .string(reason)
        ])
    }

    private func applyStaleCacheRefresh(
        _ orderedItems: [WindowItem],
        showAfterRefresh: Bool
    ) -> Double {
        setShowingStale(false)
        // Unchanged rows: the painted rows and their in-flight preview batch
        // are already current. Restarting capture would only duplicate
        // ScreenCaptureKit work and occupy more permits. Same IDs alone are not
        // enough: a changed title or privacy state must go through hydration,
        // which drops pixels of windows that became protected.
        if showAfterRefresh, orderedItems.count == items.count,
           zip(orderedItems, items).allSatisfy({ $0.hasSameScannedState(as: $1) }) {
            recordDisplayOrder(context: "stale-cache-refresh-unchanged")
            return 0
        }
        let previousSelectedID = selectedID
        let previousSources = previewSources(for: items)
        let previousIDs = Set(items.map(\.id))
        let hydrateStart = Date()
        let hydratedItems = hydratedForDisplay(orderedItems)
        let hydrateMs = Date().timeIntervalSince(hydrateStart) * 1000

        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            items = hydratedItems
            if !selectionMovedSinceOpen, !hydratedItems.isEmpty {
                selectedID = hydratedItems[openingIndex(for: openingCycleDelta ?? 1, in: hydratedItems)].id
            } else if let previousSelectedID, hydratedItems.contains(where: { $0.id == previousSelectedID }) {
                selectedID = previousSelectedID
            } else {
                selectedID = defaultSelectedID(in: hydratedItems)
            }
        }

        recordDisplayOrder(context: "stale-cache-refresh")

        if showAfterRefresh {
            let freshSources = previewSources(for: hydratedItems)
            let changedIDs = freshSources.keys.filter { previousSources[$0] != freshSources[$0] }
            queuePreviewRefresh(changedIDs)
            if previousIDs != Set(hydratedItems.map(\.id)) || !changedIDs.isEmpty {
                scheduleMinimizedMerge()
            }
        }
        return hydrateMs
    }

    private func schedulePreparedPanelShow() {
        cancelPanelShow()
        let delayNanoseconds = initialPanelShowDelayNanoseconds
        let scheduledAt = Date()
        let requestedAt = activeOpenRequestedAt
        let scheduleID = panelShowScheduleID
        let remainingDelayNanoseconds: UInt64
        if let requestedAt {
            let elapsedNanoseconds = UInt64(max(0, scheduledAt.timeIntervalSince(requestedAt) * 1_000_000_000))
            remainingDelayNanoseconds = elapsedNanoseconds >= delayNanoseconds
                ? 0
                : delayNanoseconds - elapsedNanoseconds
        } else {
            remainingDelayNanoseconds = delayNanoseconds
        }

        guard remainingDelayNanoseconds > 0 else {
            showPreparedPanelIfNeeded(
                scheduleID: scheduleID,
                scheduledAt: scheduledAt,
                requestedAt: requestedAt,
                expectedDelayNanoseconds: 0
            )
            return
        }

        // The quick-release grace window is anchored to the original hotkey
        // press, not to "snapshot finished". After a long idle pause, a
        // backgrounded agent's MainActor timer can wake hundreds of ms late;
        // a GCD main-queue timer avoids sharing the Swift concurrency executor
        // with SCKit capture tasks that can keep running after soft timeout.
        let delay = DispatchTimeInterval.nanoseconds(Int(remainingDelayNanoseconds))
        let workItem = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.showPreparedPanelIfNeeded(
                    scheduleID: scheduleID,
                    scheduledAt: scheduledAt,
                    requestedAt: requestedAt,
                    expectedDelayNanoseconds: remainingDelayNanoseconds
                )
            }
        }
        panelShowTimer = PanelShowTimer(workItem: workItem)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    private func showPreparedPanelIfNeeded(
        scheduleID: Int? = nil,
        scheduledAt: Date? = nil,
        requestedAt: Date? = nil,
        expectedDelayNanoseconds: UInt64? = nil
    ) {
        if let scheduleID, scheduleID != panelShowScheduleID { return }
        guard case .previewHidden = phase else { return }
        panelShowTimer?.cancel()
        panelShowTimer = nil
        if let scheduledAt {
            var fields: [String: PerformanceMetricValue] = [
                "actual_wait_ms": .double(Date().timeIntervalSince(scheduledAt) * 1000)
            ]
            if let expectedDelayNanoseconds {
                fields["expected_wait_ms"] = .double(Double(expectedDelayNanoseconds) / 1_000_000)
            }
            if let requestedAt {
                fields["keydown_elapsed_ms"] = .double(Date().timeIntervalSince(requestedAt) * 1000)
            }
            PerformanceDiagnostics.record("panel_show_timer", fields: fields)
        }
        showWithPreviews()
    }

    private func cancelPanelShow() {
        panelShowTimer?.cancel()
        panelShowTimer = nil
        panelShowScheduleID += 1
    }

    func schedulePreviewCacheWarmup(context: String, limit: Int? = 4) {
        schedulePreviewCacheWarmup(context: context, delayNanoseconds: 0, limit: limit)
    }

    private func schedulePreviewCacheWarmup(context: String, delayNanoseconds: UInt64, limit: Int? = 4) {
        if limit == nil { launchPreviewsPending = true }
        previewWarmupTask?.cancel()
        previewWarmupTask = Task { @MainActor [weak self] in
            if delayNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: delayNanoseconds)
            }
            guard let self, !Task.isCancelled, !self.isVisible, !self.isSwitching else { return }
            await self.warmPreviewCache(context: context, limit: limit)
        }
    }

    func scheduleOpenItemsCacheWarmup(context: String) {
        scheduleOpenItemsCacheWarmup(context: context, delayNanoseconds: 0)
    }

    private func scheduleContentCacheWarmup(delayNanoseconds: UInt64) {
        contentCacheWarmupTask?.cancel()
        let catalog = self.catalog
        contentCacheWarmupTask = Task { @MainActor [weak self] in
            if delayNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: delayNanoseconds)
            }
            guard let self, !Task.isCancelled, !self.isVisible, !self.isSwitching else { return }
            await catalog.refreshContentCacheIfStale()
        }
    }

    private func scheduleOpenItemsCacheWarmup(context: String, delayNanoseconds: UInt64) {
        openItemsWarmupTask?.cancel()
        let generation = settingsGeneration
        openItemsWarmupTask = Task { @MainActor [weak self] in
            if delayNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: delayNanoseconds)
            }
            guard let self,
                  !Task.isCancelled,
                  self.settingsGeneration == generation,
                  !self.isVisible,
                  !self.isSwitching else { return }

            let start = Date()
            let visibleSnapshot = await self.snapshotVisibleOnlyOffMain()
            guard !Task.isCancelled,
                  self.settingsGeneration == generation,
                  !self.isVisible,
                  !self.isSwitching else { return }
            let orderedItems = self.orderItems(
                self.mruTracker.orderedForDisplay(
                    from: visibleSnapshot,
                    context: "open-items-warmup:\(context)",
                    snapshotDiagnosticID: self.lastReturnedSnapshotDiagnosticID
                )
            )
            guard !Task.isCancelled, !orderedItems.isEmpty else { return }
            let stabilizedItems = self.includingRetainedCurrentAppWindows(
                orderedItems,
                context: context
            )
            let cacheItems = self.updateCachedOpenItems(stabilizedItems)
            let ms = Date().timeIntervalSince(start) * 1000
            if PerformanceLoggingState.mode != .off {
                Logger.switcher.info(
                    "Open-items cache warmup (\(context, privacy: .public)): \(cacheItems.count, privacy: .public) windows in \(ms, format: .fixed(precision: 1), privacy: .public) ms"
                )
            }
        }
    }

    private func includingRetainedCurrentAppWindows(
        _ orderedItems: [WindowItem], context: String
    ) -> [WindowItem] {
        guard let frontmost = orderedItems.first else { return orderedItems }
        guard cachedOpenItems.filter({ $0.pid == frontmost.pid }).count > 1 else { return orderedItems }
        let liveIDs = Set(orderedItems.map(\.id))
        let retained = cachedOpenItems.filter { $0.pid == frontmost.pid && !liveIDs.contains($0.id) }
        guard !retained.isEmpty else { return orderedItems }
        // Retention affects membership only. Cached positions must never override MRU.
        let result = orderItems(mruTracker.orderedForDisplay(
            from: orderedItems + retained, context: "retained-current-app:\(context)"
        ))
        logWarmupStabilization(context: context, original: orderedItems, stabilized: result)
        return result
    }

    private func logWarmupStabilization(context: String, original: [WindowItem], stabilized: [WindowItem]) {
        if PerformanceDiagnostics.isEnabled, original.map(\.id) != stabilized.map(\.id) {
            let changeID = UUID().uuidString
            PerformanceDiagnostics.$correlationID.withValue(changeID) {
                PerformanceDiagnostics.recordWindowOrder("cache_stabilization", items: original, fields: [
                    "context": .string(context), "phase": .string("before")
                ])
                PerformanceDiagnostics.recordWindowOrder("cache_stabilization", items: stabilized, fields: [
                    "context": .string(context), "phase": .string("after")
                ])
            }
        }
        guard PerformanceLoggingState.mode == .debug, original != stabilized else { return }

        let originalSummary = original.prefix(16)
            .map { "id=\($0.id),pid=\($0.pid)" }
            .joined(separator: ";")
        let stabilizedSummary = stabilized.prefix(16)
            .map { "id=\($0.id),pid=\($0.pid)" }
            .joined(separator: ";")
        Logger.switcher.debug(
            "Warmup order stabilized context=\(context, privacy: .public) original=[\(originalSummary, privacy: .public)] stabilized=[\(stabilizedSummary, privacy: .public)]"
        )
    }

    @discardableResult
    private func updateCachedOpenItems(_ orderedItems: [WindowItem]) -> [WindowItem] {
        let cacheItems = orderedItemsWithRememberedMinimizedItems(
            orderedItems,
            context: "cached-open-update"
        )
        cachedOpenItems = cacheItems
        PerformanceDiagnostics.recordWindowOrder("cache_order", items: cacheItems, fields: [
            "open_id": .string(openDiagnosticID)
        ])
        cachedOpenItemsUpdatedAt = cacheItems.isEmpty ? nil : Date()
        cachedOpenItemsNeedResnapshot = false
        primeHiddenDisplayItems(cacheItems)
        return cacheItems
    }

    private func freshCachedMinimizedItems(now: Date = Date()) -> [WindowItem] {
        minimizedCache.freshItems(now: now, maxAge: cachedOpenItemsMaxAge)
    }

    private func orderedItemsWithRememberedMinimizedItems(
        _ orderedItems: [WindowItem],
        context: String
    ) -> [WindowItem] {
        // Selection and merge writeback may pass the current panel's fallback
        // rows here. A later opening must wait for its own AX evidence.
        let applicationFallbackIDs = minimizedCache.applicationFallbackIDs
        let cacheableItems = orderedItems.filter { !applicationFallbackIDs.contains($0.id) }
        let visibleIDs = Set(cacheableItems.filter { !$0.isMinimized }.map(\.id))
        let rememberedMinimizedItems = freshCachedMinimizedItems().filter { !visibleIDs.contains($0.id) }
        guard !rememberedMinimizedItems.isEmpty else { return cacheableItems }

        let rememberedMinimizedIDs = Set(rememberedMinimizedItems.map(\.id))
        let minimizedApplicationPIDs = Set(rememberedMinimizedItems.map(\.pid))
        let baseItems = cacheableItems.filter { item in
            guard !rememberedMinimizedIDs.contains(item.id) else { return false }
            return !item.isApplicationFallback || !minimizedApplicationPIDs.contains(item.pid)
        }
        let existingIDs = Set(baseItems.map(\.id))
        let additions = rememberedMinimizedItems
            .filter { !existingIDs.contains($0.id) }
            .map { item in
                SwitchBladeSettings.shared.previewMode == .iconsOnly
                    ? item.withPreview(nil)
                    : previewCache.hydrated(item, liveItems: baseItems + rememberedMinimizedItems)
            }
        guard !additions.isEmpty || baseItems != cacheableItems else { return cacheableItems }

        return orderItems(
            mruTracker.orderedForDisplay(
                from: baseItems + additions,
                context: context
            )
        )
    }

    private func primeHiddenDisplayItems(_ orderedItems: [WindowItem]) {
        guard case .idle = phase, !orderedItems.isEmpty else { return }

        let hydratedItems = hydratedForDisplay(orderedItems)
        applyDisplayItems(hydratedItems, selectedID: defaultSelectedID(in: hydratedItems))
        onPreparePanel?(hydratedItems.count)
    }

    private func applyDisplayItems(_ newItems: [WindowItem], selectedID newSelectedID: WindowItem.ID?) {
        guard items != newItems || selectedID != newSelectedID else { return }

        // Disable animations so hidden warmup and visible open both land at the
        // final tile positions; navigation animations are only for explicit input.
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            items = newItems
            selectedID = newSelectedID
        }
        recordDisplayOrder(context: "apply-items")
    }

    private func hiddenStaleCommitNeedsFreshSnapshot(for item: WindowItem) -> Bool {
        guard currentShowingStale else { return false }
        return items.filter { $0.pid == item.pid }.count > 1
    }

    private func deferHiddenStaleCommitUntilFreshSnapshot(_ item: WindowItem) {
        Logger.switcher.info(
            "Deferring hidden stale commit for same-app window id=\(item.id, privacy: .public) pid=\(item.pid, privacy: .public) until fresh snapshot"
        )
        cancelPanelShow()
        staleCacheHealTask?.cancel()
        staleCacheHealTask = nil
        openRefreshTask?.cancel()
        enterResolving(commitWhenReady: true)
        openFromFreshSnapshotOffMain()
    }

    private func logOpenOrdering(source: String, orderedItems: [WindowItem], selectedID: WindowItem.ID?) {
        PerformanceDiagnostics.recordWindowOrder("open_order", items: orderedItems, fields: [
            "open_id": .string(openDiagnosticID),
            "source": .string(source),
            "selected_id": .int(Int(selectedID ?? 0)),
            "stale": .bool(currentShowingStale)
        ])
        guard PerformanceLoggingState.mode == .debug else { return }
        let orderSummary = orderedItems.prefix(16)
            .enumerated()
            .map { index, item in
                let selected = item.id == selectedID ? "S" : "-"
                let frontmost = item.isFrontmostApp ? "F" : "-"
                return "\(index):id=\(item.id),pid=\(item.pid),front=\(frontmost),selected=\(selected)"
            }
            .joined(separator: ";")
        Logger.switcher.debug(
            "Open order source=\(source, privacy: .public) count=\(orderedItems.count, privacy: .public) selectedID=\(selectedID ?? 0, privacy: .public) staleVisible=\(self.currentShowingStale, privacy: .public) order=[\(orderSummary, privacy: .public)]"
        )
    }

    private func recordDisplayOrder(context: String) {
        PerformanceDiagnostics.recordWindowOrder(isVisible ? "display_order" : "prepared_order", items: items, fields: [
            "open_id": .string(openDiagnosticID),
            "context": .string(context),
            "source": .string(currentOpenSource ?? "unknown"),
            "selected_id": .int(Int(selectedID ?? 0)),
            "stale": .bool(currentShowingStale)
        ])
    }

    private func isCachedOpenItemsFresh(now: Date = Date()) -> Bool {
        guard let updatedAt = cachedOpenItemsUpdatedAt else { return false }
        return now.timeIntervalSince(updatedAt) <= cachedOpenItemsMaxAge
    }

    private func rebasedCachedOpenItemsForCurrentApp() -> [WindowItem]? {
        guard let currentAppPID,
              isCachedOpenItemsFresh() else {
            return nil
        }

        let matchingIndices = cachedOpenItems.indices.filter { cachedOpenItems[$0].pid == currentAppPID }
        guard matchingIndices.count == 1, let currentIndex = matchingIndices.first else { return nil }

        var items = cachedOpenItems.enumerated().map { _, item in
            item.withFrontmostState(item.pid == currentAppPID)
        }
        let currentItem = items.remove(at: currentIndex)
        items.insert(currentItem, at: 0)
        return items
    }

    /// Several rows: the focused sibling is unknown. No row: the frontmost
    /// app's window is missing from the cache (for example a relaunched app
    /// whose window was not yet eligible at the last scan), so the cached
    /// index 1 is not the previous window and a quick release would pick the
    /// wrong one.
    private func cachedOpenItemsRequireFreshSnapshotForCurrentApp() -> Bool {
        guard let currentAppPID, currentAppPID != switchBladePID else { return false }
        let count = cachedOpenItems.filter { $0.pid == currentAppPID }.count
        return count != 1
    }

    private func recordPreviousSwitchDispatch(
        context: String,
        switchStart: Date,
        targetPID: pid_t,
        windowID: WindowItem.ID?
    ) {
        var fields: [String: PerformanceMetricValue] = [
            "context": .string(context),
            "dispatch_ms": .double(Date().timeIntervalSince(switchStart) * 1000),
            "pid": .int(Int(targetPID))
        ]
        if let windowID {
            fields["window_id"] = .int(Int(windowID))
        }
        PerformanceDiagnostics.record("previous_switch_dispatch", fields: fields)
    }

    @discardableResult
    private func markActivationRequest(
        pid: pid_t,
        context: String,
        source: String,
        windowID: WindowItem.ID?
    ) -> UUID {
        // A self-initiated focus change makes any pending external-activation
        // focus upgrade stale — let it die rather than have a delayed AX
        // resolve overwrite the rank the commit is about to record.
        focusedRankUpgradeTask?.cancel()
        pruneStaleActivationMeasurements(now: Date())
        windowFocusObserver?.cancelPendingFocusReads()
        let id = UUID()
        let measurement = PendingActivationMeasurement(
            id: id,
            requestedAt: Date(),
            context: context,
            source: source,
            windowID: windowID
        )
        pendingActivationMeasurements[pid, default: []].append(measurement)
        var fields: [String: PerformanceMetricValue] = [
            "context": .string(context),
            "pid": .int(Int(pid)),
            "source": .string(source)
        ]
        if let windowID {
            fields["window_id"] = .int(Int(windowID))
        }
        PerformanceDiagnostics.record("activation_request", fields: fields)
        return id
    }

    private func cancelActivationRequest(pid: pid_t, id: UUID) {
        guard var measurements = pendingActivationMeasurements[pid] else { return }
        measurements.removeAll { $0.id == id }
        pendingActivationMeasurements[pid] = measurements.isEmpty ? nil : measurements
    }

    /// Consumes and returns the oldest pending self-initiated activation for
    /// `pid`, or nil when the activation came from outside SwitchBlade.
    @discardableResult
    private func recordObservedActivationIfNeeded(pid: pid_t) -> PendingActivationMeasurement? {
        pruneStaleActivationMeasurements(now: Date())
        guard var measurements = pendingActivationMeasurements[pid],
              !measurements.isEmpty else { return nil }
        let measurement = measurements.removeFirst()
        pendingActivationMeasurements[pid] = measurements.isEmpty ? nil : measurements
        var fields: [String: PerformanceMetricValue] = [
            "context": .string(measurement.context),
            "latency_ms": .double(Date().timeIntervalSince(measurement.requestedAt) * 1000),
            "pid": .int(Int(pid)),
            "source": .string(measurement.source)
        ]
        if let windowID = measurement.windowID {
            fields["window_id"] = .int(Int(windowID))
        }
        PerformanceDiagnostics.record("activation_frontmost_observed", fields: fields)
        return measurement
    }

    /// System activation only names the app. Resolve the focused window via
    /// AX off-main and upgrade the identity-only rank to a concrete one —
    /// without this, windows of multi-window apps activated by click/Dock
    /// never gain per-window rank. The delay lets focus settle after the
    /// activation notification and coalesces rapid app switches to the last.
    private func scheduleFocusedWindowRankUpgrade(pid: pid_t, parentDiagnosticID: String? = nil) {
        focusedRankUpgradeTask?.cancel()
        let catalog = self.catalog
        let delayNanoseconds = focusedRankUpgradeDelayNanoseconds
        let diagnosticID = UUID().uuidString
        PerformanceDiagnostics.$correlationID.withValue(diagnosticID) {
            PerformanceDiagnostics.record("focus_rank_scheduled", fields: [
                "pid": .int(Int(pid)), "context": .string("system-activation-focus"),
                "parent_correlation_id": .string(parentDiagnosticID ?? "none")
            ])
        }
        focusedRankUpgradeTask = Task { @MainActor [weak self] in
            if delayNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: delayNanoseconds)
            }
            guard let self, !Task.isCancelled else {
                PerformanceDiagnostics.$correlationID.withValue(diagnosticID) {
                    PerformanceDiagnostics.record("focus_rank_decision", fields: [
                        "pid": .int(Int(pid)), "context": .string("system-activation-focus"),
                        "outcome": .string("discarded-before-probe")
                    ])
                }
                return
            }
            guard self.currentAppPID == pid, !self.isVisible, !self.isSwitching else {
                self.recordFocusRankDecision(item: nil, diagnosticID: diagnosticID,
                    context: "system-activation-focus", outcome: "discarded-state-before-probe")
                return
            }
            let item = await Task.detached(priority: .utility) {
                Self.diagnosticFocusedWindow(catalog: catalog, pid: pid, diagnosticID: diagnosticID,
                                             context: "system-activation-focus")
            }.value
            guard !Task.isCancelled, let item, item.pid == pid else {
                self.recordFocusRankDecision(item: item, diagnosticID: diagnosticID,
                    context: "system-activation-focus", outcome: Task.isCancelled ? "discarded-cancelled" : "discarded-unresolved")
                return
            }
            guard self.currentAppPID == pid, !self.isVisible, !self.isSwitching else {
                self.recordFocusRankDecision(item: item, diagnosticID: diagnosticID,
                    context: "system-activation-focus", outcome: "discarded-state-changed")
                return
            }
            self.recordFocusRankDecision(item: item, diagnosticID: diagnosticID,
                context: "system-activation-focus", outcome: "accepted")
            self.mruTracker.trackFocusedWindowActivation(item)
            if self.deferredFocusedWindowPID == pid { self.deferredFocusedWindowPID = nil }
            self.foregroundFocus = ForegroundFocus(pid: item.pid, task: Task { item })
        }
    }

    /// Resolve the exact window the previous app left focused. A newly-created
    /// sibling can be absent from the young open-items cache, so waiting for a
    /// background warmup would discover it only as an unranked snapshot
    /// fallback. Prefer the AX element captured while foreground: the focused
    /// attribute may change on deactivation. Legacy probes are only a fallback
    /// when there was no usable observation. A newer transition invalidates both.
    private func scheduleBackgroundedWindowRankUpgrade(
        pid: pid_t, expectedCurrentPID: pid_t, capturedFocus: ForegroundFocus? = nil
    ) {
        backgroundedFocusRankTask?.cancel()
        let catalog = self.catalog
        let diagnosticID = UUID().uuidString
        let historyGeneration = focusHistoryGeneration
        backgroundedFocusRankTask = Task { @MainActor [weak self] in
            let confirmed = await capturedFocus?.task.value
            let item = if let confirmed, confirmed.pid == pid { confirmed } else { await Task.detached(priority: .utility) {
                Self.diagnosticFocusedWindow(catalog: catalog, pid: pid, diagnosticID: diagnosticID,
                                             context: "backgrounded-app-focus")
            }.value }
            guard let self else { return }
            guard !Task.isCancelled, self.focusHistoryGeneration == historyGeneration, self.currentAppPID == expectedCurrentPID, !self.isVisible, !self.isSwitching else {
                self.recordFocusRankDecision(item: item, diagnosticID: diagnosticID,
                    context: "backgrounded-app-focus", outcome: Task.isCancelled ? "discarded-cancelled" : "discarded-state-changed")
                return
            }
            guard let item, item.pid == pid, !item.isApplicationFallback else {
                self.recordFocusRankDecision(item: item, diagnosticID: diagnosticID,
                    context: "backgrounded-app-focus", outcome: "discarded-unresolved")
                return
            }
            self.recordFocusRankDecision(item: item, diagnosticID: diagnosticID,
                context: "backgrounded-app-focus", outcome: "accepted")
            self.mruTracker.trackBackgroundedWindowFocus(item)
            PerformanceDiagnostics.record("backgrounded_focus_source", fields: [
                "pid": .int(Int(item.pid)), "window_id": .int(Int(item.id)),
                "source": .string(confirmed != nil ? "foreground-capture" : "post-transition-probe")
            ])
        }
    }

    /// Same-app window changes have no NSWorkspace activation notification.
    /// Keep the captured AX element as departure evidence, including while its
    /// concrete CG match is still resolving. A late probe cannot replace it.
    private func handleWindowFocus(_ capture: WindowFocusCapture) {
        let rejection: String?
        if capture.pid != currentAppPID { rejection = "discarded-pid-mismatch" }
        else if capture.pid == switchBladePID { rejection = "discarded-own-app" }
        else if isSwitching { rejection = "discarded-switching" }
        else if isVisible { rejection = "discarded-visible" }
        else if windowActionTask != nil { rejection = "discarded-window-action" }
        else { rejection = nil }
        recordFocusDiagnostic("foreground_focus_decision", fields: [
            "correlation_id": .string(capture.diagnosticID), "pid": .int(Int(capture.pid)),
            "stage": .string("received"), "outcome": .string(rejection ?? "resolve"),
            "invalidates_membership": .bool(capture.invalidatesMembership)
        ])
        guard rejection == nil else { return }
        focusedRankUpgradeTask?.cancel()
        if capture.invalidatesMembership {
            cachedOpenItemsNeedResnapshot = true
            focusMembershipInvalidatedAt = ProcessInfo.processInfo.systemUptime
        }
        foregroundFocus?.task.cancel()
        let lane = focusResolutionLane
        let evidence = ForegroundFocus(pid: capture.pid, task: Task.detached(priority: .utility) {
            await PerformanceDiagnostics.$correlationID.withValue(capture.diagnosticID) {
                await lane.resolve(capture)
            }
        })
        foregroundFocus = evidence
        let generation = focusHistoryGeneration
        Task { @MainActor [weak self] in
            let item = await evidence.task.value
            guard let self else { return }
            let rejection: String?
            if self.foregroundFocus?.id != evidence.id { rejection = "discarded-superseded" }
            else if self.focusHistoryGeneration != generation { rejection = "discarded-generation-changed" }
            else if self.currentAppPID != capture.pid { rejection = "discarded-pid-mismatch" }
            else if self.isSwitching { rejection = "discarded-switching" }
            else if self.isVisible { rejection = "discarded-visible" }
            else if self.windowActionTask != nil { rejection = "discarded-window-action" }
            else { rejection = nil }
            self.recordFocusDiagnostic("foreground_focus_decision", fields: [
                "correlation_id": .string(capture.diagnosticID), "pid": .int(Int(capture.pid)),
                "window_id": .int(Int(item?.id ?? 0)), "stage": .string("resolved"),
                "captured_generation": .int(generation),
                "outcome": .string(rejection ?? (item == nil ? "unresolved-retry" :
                    (item?.pid != capture.pid || item?.isApplicationFallback == true ? "invalid-result-retry" : "accepted")))
            ])
            guard rejection == nil else { return }
            guard let item, item.pid == capture.pid, !item.isApplicationFallback else {
                // A captured element can disappear before CG enumeration.
                // Keep the existing incoming-app upgrade available on failure.
                self.scheduleFocusedWindowRankUpgrade(pid: capture.pid, parentDiagnosticID: capture.diagnosticID)
                return
            }
            PerformanceDiagnostics.$correlationID.withValue(capture.diagnosticID) {
                PerformanceDiagnostics.record("foreground_window_focus", fields: [
                    "pid": .int(Int(item.pid)), "window_id": .int(Int(item.id))
                ])
                self.mruTracker.trackFocusedWindowActivation(item, context: "foreground-window-focus")
            }
            if self.deferredFocusedWindowPID == item.pid { self.deferredFocusedWindowPID = nil }
            if !self.cachedOpenItems.contains(where: { $0.id == item.id && $0.pid == item.pid }) {
                self.cachedOpenItemsNeedResnapshot = true
                self.focusMembershipInvalidatedAt = ProcessInfo.processInfo.systemUptime
            }
        }
    }

    private nonisolated static func diagnosticFocusedWindow(
        catalog: WindowSnapshotProviding, pid: pid_t, diagnosticID: String, context: String
    ) -> WindowItem? {
        PerformanceDiagnostics.$correlationID.withValue(diagnosticID) {
            PerformanceDiagnostics.$context.withValue(context) {
                let item = catalog.focusedWindowItem(pid: pid)
                PerformanceDiagnostics.record("focus_probe_result", fields: [
                    "pid": .int(Int(pid)), "window_id": .int(Int(item?.id ?? 0)),
                    "resolved": .bool(item != nil)
                ])
                return item
            }
        }
    }

    private func recordFocusRankDecision(item: WindowItem?, diagnosticID: String, context: String, outcome: String) {
        PerformanceDiagnostics.$correlationID.withValue(diagnosticID) {
            recordFocusDiagnostic("focus_rank_decision", fields: [
                "open_id": .string(openDiagnosticID), "context": .string(context),
                "outcome": .string(outcome), "window_id": .int(Int(item?.id ?? 0)),
                "pid": .int(Int(item?.pid ?? -1)), "current_pid": .int(Int(currentAppPID ?? -1))
            ])
        }
    }

    private func focusPhaseName(_ phase: OpenPhase) -> String {
        switch phase {
        case .idle: return "idle"
        case .resolving: return "resolving"
        case .previewHidden: return "preview-hidden"
        case .visible: return "visible"
        }
    }

    private func recordFocusDiagnostic(_ event: String, fields: [String: PerformanceMetricValue]) {
        guard PerformanceDiagnostics.isEnabled else { return }
        let frontmost = fields["frontmost_pid"] ?? .int(Int(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1))
        PerformanceDiagnostics.record(event, fields: fields.merging([
            "open_id": .string(openDiagnosticID),
            "phase": .string(focusPhaseName(phase)),
            "current_pid": .int(Int(currentAppPID ?? -1)),
            "previous_pid": .int(Int(previousAppPID ?? -1)),
            "frontmost_pid": frontmost,
            "activation_sequence": .int(appActivationSequence),
            "focus_generation": .int(focusHistoryGeneration),
            "window_action_pending": .bool(windowActionTask != nil),
            "window_action_lane_busy": .bool(isWindowActionLaneBusy)
        ]) { original, _ in original })
    }

    private func recordPreviousSwitchFocus(targetPID: pid_t, sourcePID: pid_t?,
        activationSequenceAtStart: Int, context: String) {
        recordFocusDiagnostic("previous_switch_focus_ownership", fields: [
            "pid": .int(Int(targetPID)), "source_pid": .int(Int(sourcePID ?? -1)),
            "context": .string(context), "activation_sequence_at_start": .int(activationSequenceAtStart),
            "newer_activation_elsewhere": .bool(hasAppActivation(since: activationSequenceAtStart, otherThan: targetPID))
        ])
    }

    private func startFocusDiagnosticSamplingIfNeeded() {
        guard PerformanceDiagnostics.isEnabled, focusDiagnosticTask == nil else { return }
        // No AX/CG scans, no history repair, and no timer while logging is off.
        focusDiagnosticTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { return }
                guard PerformanceDiagnostics.isEnabled else {
                    self?.focusDiagnosticTask = nil
                    return
                }
                self?.sampleFocusTrackingIfEnabled()
            }
        }
    }

    private func sampleFocusTrackingIfEnabled() {
        guard PerformanceDiagnostics.isEnabled else { return }
        sampleFocusTracking(frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier)
    }

    /// Change-only samples plus a 30-second heartbeat. Missing sub-second
    /// visits remain possible; these samples are observation, never MRU input.
    func sampleFocusTracking(frontmostPID: pid_t?, uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard PerformanceDiagnostics.isEnabled else { return }
        let state = "\(frontmostPID ?? -1):\(currentAppPID ?? -1):\(focusPhaseName(phase)):\(windowActionTask != nil)"
        let changed = state != lastFocusDiagnosticState
        guard changed || uptime - lastFocusDiagnosticUptime >= 30 else { return }
        lastFocusDiagnosticState = state
        lastFocusDiagnosticUptime = uptime
        recordFocusDiagnostic("focus_tracking_sample", fields: [
            "frontmost_pid": .int(Int(frontmostPID ?? -1)),
            "outcome": .string(frontmostPID == nil ? "frontmost-unavailable" :
                (frontmostPID == switchBladePID ? "own-app" : (frontmostPID == currentAppPID ? "aligned" : "mismatch"))),
            "sample_reason": .string(changed ? "state-changed" : "heartbeat"),
            "sample_interval_ms": .int(1_000)
        ])
    }

    private func pruneStaleActivationMeasurements(now: Date) {
        for (pid, measurements) in pendingActivationMeasurements {
            let freshMeasurements = measurements.filter { now.timeIntervalSince($0.requestedAt) <= 5 }
            pendingActivationMeasurements[pid] = freshMeasurements.isEmpty ? nil : freshMeasurements
        }
    }

    private func recordPanelVisibleMetric(itemCount: Int) {
        guard let activeOpenRequestedAt else { return }
        let ms = Date().timeIntervalSince(activeOpenRequestedAt) * 1000
        let source = currentOpenSource ?? "unknown"
        PerformanceDiagnostics.record(
            "keydown_to_panel_visible",
            fields: [
                "item_count": .int(itemCount),
                "milliseconds": .double(ms),
                "source": .string(source),
                "stale": .bool(currentShowingStale)
            ]
        )
        if PerformanceLoggingState.mode != .off {
            Logger.switcher.info(
                "Keydown-to-panel-visible: \(ms, format: .fixed(precision: 1), privacy: .public) ms; source=\(source, privacy: .public), items=\(itemCount, privacy: .public), stale=\(self.currentShowingStale, privacy: .public)"
            )
        }
    }

    private func snapshotVisibleOnlyOffMain(
        priority: TaskPriority = .utility,
        minimumStartUptime: TimeInterval = 0
    ) async -> [WindowItem] {
        if let inFlightVisibleSnapshot, inFlightVisibleSnapshot.startedUptime >= minimumStartUptime {
            let result = await inFlightVisibleSnapshot.task.value
            recordReturnedSnapshot(inFlightVisibleSnapshot, focus: result.focusedWindow, coalesced: true)
            return result.items
        }

        let catalog = self.catalog
        let diagnosticID = UUID().uuidString
        let inFlightVisibleSnapshot = InFlightVisibleSnapshot(
            diagnosticID: diagnosticID,
            task: Task.detached(priority: priority) {
                PerformanceDiagnostics.$correlationID.withValue(diagnosticID) {
                    catalog.snapshotVisibleOnlyWithFocus()
                }
            }
        )
        self.inFlightVisibleSnapshot = inFlightVisibleSnapshot
        let result = await inFlightVisibleSnapshot.task.value
        if self.inFlightVisibleSnapshot === inFlightVisibleSnapshot {
            self.inFlightVisibleSnapshot = nil
        }
        recordReturnedSnapshot(inFlightVisibleSnapshot, focus: result.focusedWindow, coalesced: false)
        return result.items
    }

    private func recordReturnedSnapshot(_ snapshot: InFlightVisibleSnapshot, focus: WindowItem?, coalesced: Bool) {
        // Main-actor callers inspect/rank the returned array synchronously
        // before their next suspension, including coalesced consumers.
        lastReturnedSnapshotDiagnosticID = snapshot.diagnosticID
        lastReturnedSnapshotFocus = focus
        lastReturnedSnapshotStartedUptime = snapshot.startedUptime
        if let invalidatedAt = focusMembershipInvalidatedAt, snapshot.startedUptime >= invalidatedAt {
            focusMembershipInvalidatedAt = nil
        }
        PerformanceDiagnostics.$correlationID.withValue(snapshot.diagnosticID) {
            PerformanceDiagnostics.record("snapshot_returned", fields: [
                "open_id": .string(openDiagnosticID),
                "coalesced": .bool(coalesced),
                "switching": .bool(isSwitching),
                "visible": .bool(isVisible)
            ])
        }
    }

    private func showWithPreviews() {
        cancelPanelShow()
        // Carry the incoming display staleness (from .previewHidden / .resolving)
        // into the visible phase below.
        let stale = currentShowingStale
        let shouldShowPanel = !isVisible
        guard SwitchBladeSettings.shared.previewMode != .iconsOnly else {
            previewGeneration += 1
            let generation = previewGeneration
            hoverEnabled = false
            enterVisible(stale: stale)
            schedulePanelShow(generation: generation, shouldShowPanel: shouldShowPanel)
            scheduleHoverEnable(generation: previewGeneration)
            scheduleMinimizedMerge()
            return
        }

        let windowIDs = items.filter { !$0.isMinimized && $0.canCapturePreview }.map(\.windowID)

        previewGeneration += 1
        let generation = previewGeneration

        guard !windowIDs.isEmpty else {
            hoverEnabled = false
            enterVisible(stale: stale)
            schedulePanelShow(generation: generation, shouldShowPanel: shouldShowPanel)
            scheduleHoverEnable(generation: generation)
            scheduleMinimizedMerge()
            return
        }

        let initialWindowIDs = Array(windowIDs.prefix(10))
        var priorityWindowIDs: [CGWindowID] = []
        if let selectedID, initialWindowIDs.contains(selectedID) {
            priorityWindowIDs.append(selectedID)
        }
        if let frontmostID = initialWindowIDs.first,
           !priorityWindowIDs.contains(frontmostID) {
            priorityWindowIDs.append(frontmostID)
        }
        let remainingInitialWindowIDs = initialWindowIDs.filter { !priorityWindowIDs.contains($0) }
        let initialSources = previewSources(for: items)
        let catalog = self.catalog

        hoverEnabled = false
        enterVisible(stale: stale)
        schedulePanelShow(generation: generation, shouldShowPanel: shouldShowPanel)
        scheduleHoverEnable(generation: generation)
        scheduleMinimizedMerge()

        previewLoadTask = Task {
            defer {
                if self.previewGeneration == generation { self.previewLoadTask = nil }
            }
            let batchStart = Date()
            let firstBatchWindowIDs = priorityWindowIDs
            // The focused and selected windows use at most two of the six
            // capture slots. They must not block other visible previews.
            async let remainingCount = self.loadPreviewBatch(
                remainingInitialWindowIDs, sources: initialSources, maxConcurrentCaptures: 4, generation: generation
            )
            let firstCount = await self.loadPreviewBatch(
                firstBatchWindowIDs, sources: initialSources, maxConcurrentCaptures: 2, generation: generation
            )

            guard !Task.isCancelled else { return }
            let firstBatchMs = Date().timeIntervalSince(batchStart) * 1000
            let successRate = firstBatchWindowIDs.isEmpty ? 0
                : Double(firstCount) / Double(firstBatchWindowIDs.count)
            let batchSummary = self.performanceMetrics.recordFirstPreviewBatch(milliseconds: firstBatchMs)
            PerformanceDiagnostics.record(
                "first_preview_batch",
                fields: [
                    "captured": .int(firstCount),
                    "initial_requested": .int(firstBatchWindowIDs.count),
                    "milliseconds": .double(firstBatchMs),
                    "success_rate": .double(successRate),
                    "total_capturable": .int(windowIDs.count)
                ]
            )
            if PerformanceLoggingState.mode != .off {
                Logger.switcher.info(
                    "First preview batch: \(firstCount, privacy: .public)/\(firstBatchWindowIDs.count, privacy: .public) in \(firstBatchMs, format: .fixed(precision: 1), privacy: .public) ms (rate \(successRate, format: .fixed(precision: 2), privacy: .public)); rolling n=\(batchSummary.count, privacy: .public), avg=\(batchSummary.average, format: .fixed(precision: 1), privacy: .public), p95=\(batchSummary.p95, format: .fixed(precision: 1), privacy: .public), p99=\(batchSummary.p99, format: .fixed(precision: 1), privacy: .public), max=\(batchSummary.max, format: .fixed(precision: 1), privacy: .public)"
                )
            }

            _ = await remainingCount
            guard !Task.isCancelled else { return }

            let initialWindowIDSet = Set(initialWindowIDs)
            let uncachedDeferredWindowIDs = self.items.compactMap { item -> CGWindowID? in
                guard !item.isMinimized,
                      item.canCapturePreview,
                      item.preview == nil,
                      !initialWindowIDSet.contains(item.windowID) else {
                    return nil
                }
                return item.windowID
            }
            let deferredCandidates = uncachedDeferredWindowIDs
            let deferredWindowIDs = Array(deferredCandidates.prefix(self.deferredPreviewCaptureBudget))
            if PerformanceLoggingState.mode == .debug, !deferredCandidates.isEmpty {
                PerformanceDiagnostics.record(
                    "deferred_preview_selection",
                    fields: [
                        "budget": .int(self.deferredPreviewCaptureBudget),
                        "candidates": .int(deferredCandidates.count),
                        "scheduled": .int(deferredWindowIDs.count),
                        "total_capturable": .int(windowIDs.count)
                    ]
                )
            }
            if !deferredWindowIDs.isEmpty {
                self.pendingPreviewRefreshIDs.subtract(deferredWindowIDs)
                _ = await self.loadPreviewBatch(deferredWindowIDs, sources: self.previewSources(for: self.items),
                                                maxConcurrentCaptures: 6, generation: generation)
            }
            await self.drainPreviewRefreshes(generation: generation)
            guard !Task.isCancelled else { return }

            // Refresh SC content cache after a full preview pass. Fast
            // Cmd+Tab+release is covered by the hide/app-activation warmup path.
            Task.detached(priority: .utility) { [catalog] in
                await catalog.refreshContentCache()
            }
        }
    }

    private func previewSources(for items: [WindowItem]) -> [CGWindowID: WindowItem.PreviewSource] {
        Dictionary(items.lazy.filter { !$0.isMinimized && $0.canCapturePreview }.map {
            ($0.id, $0.previewSource)
        }, uniquingKeysWith: { first, _ in first })
    }

    private func queuePreviewRefresh(_ windowIDs: [CGWindowID]) {
        guard SwitchBladeSettings.shared.previewMode != .iconsOnly, !windowIDs.isEmpty else { return }
        pendingPreviewRefreshIDs.formUnion(windowIDs)
        guard previewLoadTask == nil else { return }
        let generation = previewGeneration
        previewLoadTask = Task {
            await drainPreviewRefreshes(generation: generation)
            if previewGeneration == generation { previewLoadTask = nil }
        }
    }

    private func drainPreviewRefreshes(generation: Int) async {
        while !pendingPreviewRefreshIDs.isEmpty, !Task.isCancelled, previewGeneration == generation {
            let sources = previewSources(for: items)
            let ids = items.map(\.id).filter { pendingPreviewRefreshIDs.contains($0) && sources[$0] != nil }
            pendingPreviewRefreshIDs.removeAll()
            _ = await loadPreviewBatch(ids, sources: sources, maxConcurrentCaptures: 4, generation: generation)
        }
    }

    private func loadPreviewBatch(
        _ windowIDs: [CGWindowID], sources: [CGWindowID: WindowItem.PreviewSource],
        maxConcurrentCaptures: Int, generation: Int
    ) async -> Int {
        let currentSources = previewSources(for: items)
        let windowIDs = windowIDs.filter { sources[$0] != nil && sources[$0] == currentSources[$0] }
        guard !windowIDs.isEmpty, !Task.isCancelled, previewGeneration == generation else { return 0 }
        let previews = await catalog.capturePreviews(
            for: windowIDs,
            maxCount: nil,
            maxConcurrentCaptures: min(maxConcurrentCaptures, windowIDs.count),
            allowedOffscreenWindowIDs: []
        )
        guard !Task.isCancelled else { return 0 }
        await applyPreviews(previews, generation: generation, sources: sources)
        return previews.count
    }

    private func applyPreviews(_ previews: [CGWindowID: NSImage], generation: Int,
                               sources: [CGWindowID: WindowItem.PreviewSource]? = nil) async {
        guard isVisible, previewGeneration == generation, !Task.isCancelled else { return }
        // Classify blank frames off the main thread, then re-check the
        // generation: the panel may have hidden or reopened during the decode.
        let classifications = await PreviewCacheStore.classifyCapturedFrames(previews)
        guard isVisible, previewGeneration == generation, !Task.isCancelled else { return }
        let previews = sources.map { sources in
            let current = previewSources(for: items)
            let liveIDs = Set(items.map(\.id))
            return previews.filter { id, _ in
                (sources[id] != nil && sources[id] == current[id])
                    || (!liveIDs.contains(id) && classifications.fullyTransparentIDs.contains(id))
            }
        } ?? previews
        let acceptedIDs = Set(previews.keys)
        recordRejectedBlankFrames(classifications)
        let acceptedPreviews = previewCache.record(
            previews,
            liveItems: items,
            classifications: classifications
        )
        items = items.map { item in
            let sourceID = item.retainedPreviewKey?.windowID ?? item.windowID
            if acceptedIDs.contains(sourceID), classifications.fullyTransparentIDs.contains(sourceID) {
                return item.withPreview(nil)
            }
            return acceptedPreviews[item.windowID].map { item.withPreview($0) } ?? item
        }
    }

    private func recordRejectedBlankFrames(_ classifications: PreviewFrameClassifications) {
        let rejectedCount = classifications.uniformlyBlackIDs.count
        let transparentCount = classifications.fullyTransparentIDs.count
        guard rejectedCount > 0 || transparentCount > 0 else { return }
        if PerformanceLoggingState.mode == .debug {
            PerformanceDiagnostics.recordRows("preview_window_validation", fields: [:], rows:
                classifications.uniformlyBlackIDs.sorted().map { "id=\($0),outcome=uniformly-black" }
                    + classifications.fullyTransparentIDs.sorted().map { "id=\($0),outcome=fully-transparent" })
        }
        Logger.capture.notice(
            "Rejected blank previews: black=\(rejectedCount, privacy: .public), transparent=\(transparentCount, privacy: .public)"
        )
        PerformanceDiagnostics.record(
            "preview_frame_validation",
            fields: [
                "uniformly_black_rejected": .int(rejectedCount),
                "fully_transparent_rejected": .int(transparentCount)
            ]
        )
    }

    /// Lazily fetch minimized windows off the main thread and merge them in.
    /// The AX walk is ~150–500 ms with many apps — running it inline would
    /// block the panel from appearing. Called from `showWithPreviews` so the
    /// captured `previewGeneration` matches the just-incremented value the
    /// eventual merge-guard checks against.
    private func scheduleMinimizedMerge() {
        let mergeGeneration = previewGeneration
        let catalog = self.catalog
        let cancellation = CooperativeCancellationToken()
        minimizedMergeTask?.cancel()
        minimizedMergeTask = Task(priority: .userInitiated) { [weak self] in
            await withTaskCancellationHandler {
                let minimizedSnapshot = await catalog.snapshotMinimized(cancellation: cancellation)
                guard !Task.isCancelled, !cancellation.isCancelled else { return }
                let previewWindowIDs = self?.mergeMinimizedItems(
                    minimizedSnapshot,
                    generation: mergeGeneration
                ) ?? []
                guard !Task.isCancelled,
                      !cancellation.isCancelled,
                      !previewWindowIDs.isEmpty else { return }
                let previews = await catalog.capturePreviews(
                    for: previewWindowIDs,
                    maxCount: nil,
                    maxConcurrentCaptures: min(4, previewWindowIDs.count),
                    allowedOffscreenWindowIDs: Set(previewWindowIDs)
                )
                guard !Task.isCancelled, !cancellation.isCancelled else { return }
                await self?.applyPreviews(previews, generation: mergeGeneration)
            } onCancel: {
                cancellation.cancel()
            }
        }
    }

    private func mergeMinimizedItems(_ snapshot: MinimizedWindowSnapshot, generation: Int) -> [CGWindowID] {
        guard isVisible, previewGeneration == generation else { return [] }
        // The AX scan also supplies application fallbacks. They
        // have isMinimized == false but still belong to the AX snapshot.
        let previousFallbackIDs = minimizedCache.applicationFallbackIDs
        let baseItems = items.filter { !$0.isMinimized && !previousFallbackIDs.contains($0.id) }
        let minimized = minimizedCache.reconcile(
            snapshot, visibleItems: baseItems, now: Date(), maxAge: cachedOpenItemsMaxAge
        )
        let previousSelectedID = selectedID
        let minimizedIDs = Set(minimized.map(\.id))
        let minimizedApplicationPIDs = Set(minimized.map(\.pid))
        let visibleItems = baseItems.filter { item in
            guard !minimizedIDs.contains(item.id) else { return false }
            return !item.isApplicationFallback || !minimizedApplicationPIDs.contains(item.pid)
        }
        let minimizedItems = minimized.map { item in
            SwitchBladeSettings.shared.previewMode == .iconsOnly
                ? item
                : previewCache.hydrated(item, liveItems: visibleItems + minimized)
        }
        let mergedItems = visibleItems + minimizedItems
        guard !mergedItems.isEmpty else {
            updateCachedOpenItems([])
            applyDisplayItems([], selectedID: nil)
            cancel()
            return []
        }
        let rankedItems = orderItems(mruTracker.orderedForDisplay(
            from: mergedItems, context: "minimized-merge"
        ))
        let freshByID = Dictionary(rankedItems.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let survivors = items.compactMap { freshByID[$0.id] }
        let survivingIDs = Set(survivors.map(\.id))
        var survivorIndex = 0
        let orderedItems = rankedItems.map { item in
            guard survivingIDs.contains(item.id) else { return item }
            defer { survivorIndex += 1 }
            return survivors[survivorIndex]
        }
        updateCachedOpenItems(orderedItems)
        let minimizedPreviewCandidates = SwitchBladeSettings.shared.previewMode == .iconsOnly
            ? []
            : orderedItems.compactMap { item -> CGWindowID? in
                guard item.isMinimized,
                      item.canCapturePreview,
                      !item.isTitleRedacted,
                      !item.isApplicationFallback,
                      !SyntheticWindowID.isSynthetic(item.windowID),
                      item.preview == nil else {
                    return nil
                }
                return item.windowID
            }
        let minimizedPreviewWindowIDs = Array(
            minimizedPreviewCandidates.prefix(deferredPreviewCaptureBudget)
        )
        if PerformanceLoggingState.mode == .debug, !minimizedPreviewCandidates.isEmpty {
            PerformanceDiagnostics.record(
                "minimized_preview_selection",
                fields: [
                    "budget": .int(deferredPreviewCaptureBudget),
                    "candidates": .int(minimizedPreviewCandidates.count),
                    "scheduled": .int(minimizedPreviewWindowIDs.count)
                ]
            )
        }
        guard orderedItems != items else { return minimizedPreviewWindowIDs }
        items = orderedItems
        // A late off-Space row may fill the intended slot after a partial
        // first paint. Never redirect an explicit choice or a pending action.
        let index = openingIndex(for: openingCycleDelta ?? 1, in: orderedItems)
        if !selectionMovedSinceOpen, windowActionID == nil,
           orderedItems[index].isApplicationFallback,
           !previousFallbackIDs.contains(orderedItems[index].id) {
            selectedID = orderedItems[index].id
        } else if let previousSelectedID,
                  orderedItems.contains(where: { $0.id == previousSelectedID }) {
            selectedID = previousSelectedID
        } else {
            selectedID = defaultSelectedID(in: orderedItems)
        }
        recordDisplayOrder(context: "minimized-merge")
        return minimizedPreviewWindowIDs
    }

    private func scheduleHoverEnable(generation: Int) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard let self, self.previewGeneration == generation else { return }
            self.hoverEnabled = true
        }
    }

    private func schedulePanelShow(generation: Int, shouldShowPanel: Bool) {
        guard isVisible, previewGeneration == generation else { return }
        guard shouldShowPanel else { return }
        onShow?()
        recordDisplayOrder(context: "panel-show")
        recordPanelVisibleMetric(itemCount: items.count)
    }

    private func removeItem(withID id: WindowItem.ID) {
        defer { recordDisplayOrder(context: "close") }
        let removedIndex = items.firstIndex(where: { $0.id == id })
        items.removeAll { $0.id == id }
        mruTracker.dropRank(forID: id)

        guard !items.isEmpty else {
            cancel()
            return
        }

        if selectedID == id {
            let nextIndex = min(removedIndex ?? 0, items.count - 1)
            selectedID = items[nextIndex].id
        }
    }

    private func moveSelection(_ delta: Int) {
        guard !items.isEmpty else {
            return
        }

        let currentIndex = items.firstIndex(where: { $0.id == selectedID }) ?? 0
        // Several deferred presses arrive as one step longer than the list.
        selectedID = items[cycleIndex(currentIndex + delta, count: items.count)].id
        selectionMovedSinceOpen = true
    }
}
