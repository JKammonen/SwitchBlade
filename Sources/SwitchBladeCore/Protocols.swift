import AppKit
import CoreGraphics

final class CooperativeCancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}

struct MinimizedWindowSnapshot {
    let items: [WindowItem]
    /// Traversal completed; individual processes may still have unavailable AX data.
    let isComplete: Bool
    let unresolvedWindowProcessIDs: Set<pid_t>
    let retentionDeniedProcessIDs: Set<pid_t>
    /// Budget-unvisited or partially scanned owners; not AX read failures.
    let incompleteWindowProcessIDs: Set<pid_t>

    init(items: [WindowItem], isComplete: Bool,
         unresolvedWindowProcessIDs: Set<pid_t> = [], retentionDeniedProcessIDs: Set<pid_t> = [],
         incompleteWindowProcessIDs: Set<pid_t> = []) {
        self.items = items
        self.isComplete = isComplete
        self.unresolvedWindowProcessIDs = unresolvedWindowProcessIDs
        self.retentionDeniedProcessIDs = retentionDeniedProcessIDs
        self.incompleteWindowProcessIDs = incompleteWindowProcessIDs
    }
}

/// Carries focus provenance with the exact membership scan that observed it.
/// A cached first row is not evidence of the window focused before panel show.
struct VisibleWindowSnapshot {
    let items: [WindowItem]
    let focusedWindow: WindowItem?
}

/// Window-listing dependency for SwitcherStore. Concrete WindowCatalog conforms;
/// tests inject a mock to drive snapshot contents without touching real CGWindow
/// or ScreenCaptureKit APIs.
protocol WindowSnapshotProviding: Sendable {
    func hasOffSpaceCandidates(excluding hosts: Set<pid_t>) -> Bool
    func verifiedOpeningFallbacks(excluding hosts: Set<pid_t>) async -> [WindowItem]
    func snapshotVisibleOnly() -> [WindowItem]
    func snapshotVisibleOnlyWithFocus() -> VisibleWindowSnapshot
    func snapshotMinimized(cancellation: CooperativeCancellationToken) async -> MinimizedWindowSnapshot
    /// Resolves the AX-focused window of `pid` against a fresh visible
    /// snapshot. nil when AX fails or the match is ambiguous.
    func focusedWindowItem(pid: pid_t) -> WindowItem?
    func captureRetainedPreviews(owners: [CGWindowID: pid_t]) async -> [CGWindowID: NSImage]
    func capturePreviews(
        for windowIDs: [CGWindowID],
        maxCount: Int?,
        maxConcurrentCaptures: Int,
        /// Exact WindowServer IDs that may remain off-screen before and after
        /// capture. Used only for already-verified minimized windows.
        allowedOffscreenWindowIDs: Set<CGWindowID>
    ) async -> [CGWindowID: NSImage]
    func refreshContentCache() async
    /// Cheaper variant — no-op when the cache is still fresh. Use for
    /// opportunistic warmups (e.g. on NSWorkspace activation) where we don't
    /// want to hammer SCKit on every fast app switch.
    func refreshContentCacheIfStale() async
    /// Drops cached ScreenCaptureKit content after lifecycle events that can
    /// make SCWindow references stale (sleep/wake, display reconfiguration).
    func invalidateContentCache(reason: String) async
}

extension WindowSnapshotProviding {
    func captureRetainedPreviews(owners: [CGWindowID: pid_t]) async -> [CGWindowID: NSImage] { [:] }
    func hasOffSpaceCandidates(excluding hosts: Set<pid_t>) -> Bool { false }
    func verifiedOpeningFallbacks(excluding hosts: Set<pid_t>) async -> [WindowItem] { [] }

    func snapshotVisibleOnlyWithFocus() -> VisibleWindowSnapshot {
        VisibleWindowSnapshot(items: snapshotVisibleOnly(), focusedWindow: nil)
    }
}

/// Keeps confirmed app focus separate from verified selected-window focus.
enum WindowActivationResult: String, Sendable {
    case selectedTarget = "selected-target"
    /// The app is confirmed active, but the selected window is unverified.
    case applicationOnly = "application-only"
    case failed
}

/// Window activation / closing dependency. Concrete WindowActivator conforms;
/// tests verify that selection and close paths call the right method.
protocol WindowActivating: Sendable {
    func activate(_ item: WindowActionTarget) -> Bool
    func activateWithResult(_ item: WindowActionTarget) -> WindowActivationResult
    func activateApplication(pid: pid_t) -> Bool
    /// Reopens an app-only row through its Dock item, then confirms the app is
    /// active. This stays separate from previous-app activation, which must not
    /// create or restore windows as a side effect.
    func reopenApplication(pid: pid_t) -> Bool
    func snap(_ item: WindowActionTarget, to edge: WindowSnapEdge) -> Bool
    func close(_ item: WindowActionTarget) -> Bool
    /// Sends NSRunningApplication.terminate(). The whole app quits, not just
    /// the selected window.
    func quit(_ item: WindowActionTarget) -> Bool
    /// Sends NSRunningApplication.hide(). All of the app's windows go away
    /// without quitting; the app stays running and can be reactivated later.
    func hide(_ item: WindowActionTarget) -> Bool
}

extension WindowActivating {
    func activateWithResult(_ item: WindowActionTarget) -> WindowActivationResult {
        activate(item) ? .selectedTarget : .failed
    }
}

/// Permission-state dependency. Concrete PermissionService conforms; tests
/// inject arbitrary states to exercise permission-aware branches.
protocol PermissionProviding: Sendable {
    func currentState() -> PermissionState
}
