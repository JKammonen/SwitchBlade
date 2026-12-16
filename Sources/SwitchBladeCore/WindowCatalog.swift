import AppKit
import ApplicationServices
import CoreGraphics
import os.log
@preconcurrency import ScreenCaptureKit

// Cache for SCShareableContent. Three refresh paths:
//   1. Launch warmup once Screen Recording has been granted.
//   2. End-of-cycle refresh via `refreshContentCache()` so the next Cmd+Tab
//      starts fresh.
//   3. Hot-path refresh via `refreshContentCacheIfStale()` inside
//      `capturePreviews` when the cache is older than `staleThreshold`.
// Never polled — ScreenCaptureKit can surface a macOS permission dialog when
// touched repeatedly in an unsettled TCC state.
actor SCContentCache {
    private(set) var content: SCShareableContent?
    private(set) var lastRefreshFailedAt: Date?
    private(set) var lastSuccessfulRefresh: Date?

    /// Stale cache leads to slow first captures after idle: the cached SCWindow
    /// refs lose their warm capture-pipeline link, and SCScreenshotManager has
    /// to re-resolve each one (300 ms timeout + retry per window). Above this
    /// age `capturePreviews` refreshes inline so the first batch hits a warm
    /// pipeline. SwitcherStore also kicks opportunistic refreshes on every
    /// NSWorkspace app activation; the hot-path refresh is the safety net when
    /// the user idles without switching apps.
    static let staleThreshold: TimeInterval = 5
    private var refreshEpoch: UInt64 = 0
    private var refreshFlight: (id: UUID, task: Task<Void, Never>, deadline: Task<Void, Never>)?
    private static let refreshDeadlineMs = 300
    private let refreshProvider: @Sendable () async throws -> SCShareableContent?
    private let recordingPermission: @Sendable () -> Bool

    init(refreshProvider: @escaping @Sendable () async throws -> SCShareableContent? = { try await SCShareableContent.current },
         recordingPermission: @escaping @Sendable () -> Bool = { CGPreflightScreenCaptureAccess() }) {
        self.refreshProvider = refreshProvider
        self.recordingPermission = recordingPermission
    }

    func refreshIfAllowed(successContext: String? = nil) async {
        // Guard: SCKit can trigger an OS permission dialog without Screen Recording access.
        guard recordingPermission() else {
            Logger.capture.notice("SCShareableContent refresh skipped — no Screen Recording permission")
            return
        }
        if let flight = refreshFlight {
            await flight.deadline.value
            return
        }
        let id = UUID()
        let epoch = refreshEpoch
        let task = Task { await self.performRefresh(id: id, epoch: epoch, successContext: successContext) }
        // One shared waiter per physical lookup. A timed-out Apple call retains
        // its flight until it actually returns, even after invalidation.
        let deadline = Task {
            _ = await Self.awaitTaskWithSoftTimeout(task, timeoutMs: Self.refreshDeadlineMs)
        }
        refreshFlight = (id, task, deadline)
        await deadline.value
    }

    private func performRefresh(id: UUID, epoch: UInt64, successContext: String?) async {
        defer { if refreshFlight?.id == id { refreshFlight = nil } }
        let start = Date()
        do {
            let refreshed = try await refreshProvider()
            guard refreshEpoch == epoch else { return }
            content = refreshed
            lastRefreshFailedAt = nil
            lastSuccessfulRefresh = Date()
            let ms = Date().timeIntervalSince(start) * 1000
            if let successContext {
                Logger.capture.info("SCShareableContent refresh ok (\(successContext, privacy: .public)) in \(ms, format: .fixed(precision: 1), privacy: .public) ms")
            }
        } catch {
            guard refreshEpoch == epoch else { return }
            lastRefreshFailedAt = Date()
            let failure = error as NSError
            PerformanceDiagnostics.record("capture_content_refresh", fields: [
                "succeeded": .bool(false), "error_domain": .string(failure.domain),
                "error_code": .int(failure.code), "retained_content": .bool(content != nil)
            ])
        }
    }

    func shouldRetryAfterFailure() -> Bool {
        guard let lastRefreshFailedAt else { return true }
        return Date().timeIntervalSince(lastRefreshFailedAt) > 60
    }

    /// True when the cache exists but is older than `staleThreshold`. Used on
    /// the Cmd+Tab hot path to decide whether to await a fresh fetch before
    /// kicking off captures.
    func isStale() -> Bool {
        guard let lastSuccessfulRefresh else { return true }
        return Date().timeIntervalSince(lastSuccessfulRefresh) > Self.staleThreshold
    }

    func refreshIfStale() async {
        if content == nil || isStale() {
            guard shouldRetryAfterFailure() else { return }
            await refreshIfAllowed()
        }
    }

    func invalidate(reason: String) {
        refreshEpoch &+= 1
        content = nil
        lastRefreshFailedAt = nil
        lastSuccessfulRefresh = nil
        Logger.capture.notice("SCShareableContent cache invalidated: \(reason, privacy: .public)")
    }

    static func capture(window: SCWindow, maxDim: Int) async throws -> NSImage {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let scale = CGFloat(filter.pointPixelScale)
        let fullW = max(1, Int(window.frame.width * scale))
        let fullH = max(1, Int(window.frame.height * scale))
        let ratio = min(1.0, CGFloat(maxDim) / CGFloat(max(fullW, fullH)))
        let cfg = SCStreamConfiguration()
        cfg.showsCursor = false
        cfg.width  = max(1, Int(CGFloat(fullW) * ratio))
        cfg.height = max(1, Int(CGFloat(fullH) * ratio))
        let cgImg = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
        return NSImage(cgImage: cgImg, size: .zero)
    }

    enum CaptureAttemptResult: @unchecked Sendable {
        case success(NSImage)
        case failed
        case timedOut
        case resourceLimited
    }

    enum SoftTimeoutResult<Value: Sendable>: Sendable {
        case completed(Value)
        case timedOut
    }

    enum PermitBoundOperationResult<Value: Sendable>: Sendable {
        case completed(Value)
        case timedOut
        case resourceLimited
    }

    static func awaitTaskWithSoftTimeout<Value: Sendable>(
        _ task: Task<Value, Never>,
        timeoutMs: Int
    ) async -> SoftTimeoutResult<Value> {
        await withCheckedContinuation { continuation in
            let box = OneShotContinuation(continuation)
            let observedTask = task

            Task.detached(priority: .userInitiated) {
                box.resume(returning: .completed(await observedTask.value))
            }

            Task.detached(priority: .userInitiated) {
                try? await Task.sleep(nanoseconds: UInt64(timeoutMs) * 1_000_000)
                observedTask.cancel()
                box.resume(returning: .timedOut)
            }
        }
    }

    /// Starts work only when a global capture permit is available. The caller
    /// may stop waiting at the UX timeout, but the permit is released by the
    /// underlying operation itself, never by the timeout path. A blocked Apple
    /// API therefore consumes one bounded slot instead of allowing new orphaned
    /// work to accumulate across retries and switcher opens.
    static func runPermitBoundOperation<Value: Sendable>(
        permitPool: CapturePermitPool,
        timeoutMs: Int,
        operation: @escaping @Sendable () async -> Value
    ) async -> PermitBoundOperationResult<Value> {
        guard permitPool.tryAcquire() else {
            return .resourceLimited
        }

        let operationTask = Task.detached(priority: .userInitiated) {
            defer { permitPool.release() }
            return await operation()
        }
        switch await awaitTaskWithSoftTimeout(operationTask, timeoutMs: timeoutMs) {
        case .completed(let value):
            return .completed(value)
        case .timedOut:
            return .timedOut
        }
    }

    /// Captures the window or stops waiting after `timeoutMs`.
    ///
    /// Important: this is a UX timeout, not a hard resource kill. We cancel our
    /// Swift Task and return `.timedOut` to the caller promptly, but if
    /// ScreenCaptureKit is blocked inside `captureImage`, that framework work
    /// may continue until Apple's API returns or notices cancellation.
    static func captureWithSoftTimeout(
        window: SCWindow,
        maxDim: Int,
        timeoutMs: Int,
        permitPool: CapturePermitPool
    ) async -> CaptureAttemptResult {
        nonisolated(unsafe) let capturedWindow = window
        switch await runPermitBoundOperation(
            permitPool: permitPool,
            timeoutMs: timeoutMs,
            operation: { () async -> CaptureAttemptResult in
                do {
                    return .success(try await SCContentCache.capture(window: capturedWindow, maxDim: maxDim))
                } catch {
                    return .failed
                }
            }
        ) {
        case .completed(let result):
            return result
        case .timedOut:
            return .timedOut
        case .resourceLimited:
            return .resourceLimited
        }
    }
}

final class CapturePermitPool: @unchecked Sendable {
    private struct State {
        var availablePermits: Int
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    private let state: LockedValue<State>

    init(limit: Int) {
        self.state = LockedValue(State(availablePermits: max(1, limit)))
    }

    func acquire() async {
        let acquiredImmediately = state.withValue { state in
            if state.availablePermits > 0 {
                state.availablePermits -= 1
                return true
            }
            return false
        }
        if acquiredImmediately { return }
        await withCheckedContinuation { continuation in
            let shouldResumeImmediately = state.withValue { state in
                if state.availablePermits > 0 {
                    state.availablePermits -= 1
                    return true
                }
                state.waiters.append(continuation)
                return false
            }
            if shouldResumeImmediately {
                continuation.resume()
            }
        }
    }

    func tryAcquire() -> Bool {
        state.withValue { state in
            guard state.availablePermits > 0 else { return false }
            state.availablePermits -= 1
            return true
        }
    }

    func release() {
        let waiter: CheckedContinuation<Void, Never>? = state.withValue { state in
            if let waiter = state.waiters.first {
                state.waiters.removeFirst()
                return waiter
            }
            state.availablePermits += 1
            return nil
        }
        if let waiter {
            waiter.resume()
        }
    }
}

private final class OneShotContinuation<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Never>?

    init(_ continuation: CheckedContinuation<Value, Never>) {
        self.continuation = continuation
    }

    func resume(returning value: Value) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(returning: value)
    }
}

actor InFlightTaskCoalescer<Key: Hashable & Sendable, Value: Sendable> {
    private struct Entry {
        let id: UUID
        let key: Key
        let task: Task<Value, Never>
    }

    private var inFlight: Entry?

    func value(
        for key: Key,
        priority: TaskPriority = .utility,
        operation: @escaping @Sendable () async -> Value
    ) async -> Value? {
        while let active = inFlight {
            let value = await active.task.value
            if inFlight?.id == active.id {
                inFlight = nil
            }
            guard !Task.isCancelled else { return nil }
            if active.key == key {
                return value
            }
        }

        guard !Task.isCancelled else { return nil }
        let entry = Entry(
            id: UUID(),
            key: key,
            task: Task.detached(priority: priority, operation: operation)
        )
        inFlight = entry
        let value = await entry.task.value
        if inFlight?.id == entry.id {
            inFlight = nil
        }
        return Task.isCancelled ? nil : value
    }
}

struct AXScanBudget: Sendable {
    let maximumApplications: Int
    let maximumWindows: Int
    let maximumElapsedSeconds: TimeInterval
    let startedAt: TimeInterval
    private(set) var scannedApplications = 0
    private(set) var scannedWindows = 0
    private(set) var isExhausted = false

    mutating func beginApplication(now: TimeInterval) -> Bool {
        guard !isExhausted,
              scannedApplications < maximumApplications,
              now - startedAt < maximumElapsedSeconds else {
            isExhausted = true
            return false
        }
        scannedApplications += 1
        return true
    }

    mutating func beginWindow(now: TimeInterval) -> Bool {
        guard !isExhausted,
              scannedWindows < maximumWindows,
              now - startedAt < maximumElapsedSeconds else {
            isExhausted = true
            return false
        }
        scannedWindows += 1
        return true
    }
}

private struct MinimizedSnapshotContext: Hashable, Sendable {
    let requestEpoch: UInt64
    let frontmostPID: pid_t?
    let scope: SBWindowScope
    let hiddenAppTokens: Set<HiddenAppToken>
}

struct WindowCaptureOutcome {
    let windowID: CGWindowID
    let image: NSImage?
    let firstAttempt: SCContentCache.CaptureAttemptResult
    let secondAttempt: SCContentCache.CaptureAttemptResult?
    let fallbackAttempt: WindowCatalog.FallbackAttemptResult?
    var rejectedBlackPrimary = false
}

struct PreviewCaptureWindowState: Equatable {
    let ownerPID: pid_t
    let bounds: CGRect
    let isOnScreen: Bool
    let sharingState: Int
    let alpha: Double
}

enum PreviewCaptureStabilityPolicy {
    private static let boundsTolerance: CGFloat = 1

    static func onScreenState(
        rawValue: Any?,
        allowMissingAsOffscreen: Bool
    ) -> Bool? {
        if let value = rawValue as? Bool {
            return value
        }
        return allowMissingAsOffscreen ? false : nil
    }

    static func acceptedWindowIDs(
        capturedWindowIDs: Set<CGWindowID>,
        before: [CGWindowID: PreviewCaptureWindowState],
        after: [CGWindowID: PreviewCaptureWindowState],
        scope: SBWindowScope,
        allowedOffscreenWindowIDs: Set<CGWindowID> = []
    ) -> Set<CGWindowID> {
        Set(capturedWindowIDs.filter { windowID in
            guard let beforeState = before[windowID],
                  let afterState = after[windowID],
                  beforeState.ownerPID == afterState.ownerPID,
                  beforeState.sharingState != 0,
                  afterState.sharingState != 0,
                  beforeState.alpha > 0,
                  afterState.alpha > 0,
                  beforeState.isOnScreen == afterState.isOnScreen,
                  stableBounds(beforeState.bounds, afterState.bounds) else {
                return false
            }

            // A current-Space snapshot can only legitimately capture windows
            // that stay on-screen. A false value here means the window started
            // minimizing before capture began or completed the transition while
            // SCScreenshotManager was producing the frame.
            if scope == .currentSpace,
               !beforeState.isOnScreen,
               !allowedOffscreenWindowIDs.contains(windowID) {
                return false
            }
            return true
        })
    }

    private static func stableBounds(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        abs(lhs.minX - rhs.minX) <= boundsTolerance
            && abs(lhs.minY - rhs.minY) <= boundsTolerance
            && abs(lhs.width - rhs.width) <= boundsTolerance
            && abs(lhs.height - rhs.height) <= boundsTolerance
    }
}

enum WindowSharingPolicy {
    enum MinimizedTitleDecision: Equatable {
        case showTitle
        case redactTitle
        case exclude
    }

    static func isProtectedOutlook(bundleIdentifier: String?, sharingState: Int) -> Bool {
        sharingState == 0 && bundleIdentifier == "com.microsoft.Outlook"
    }

    static func canListWindow(appName: String, bundleIdentifier: String?, title: String, sharingState: Int, layer: Int = 0) -> Bool {
        if isMicrosoftTeams(appName: appName, bundleIdentifier: bundleIdentifier),
           title.trimmingCharacters(in: .whitespacesAndNewlines)
            .localizedCaseInsensitiveContains("sharing indicator") {
            return false
        }

        guard sharingState == 0 else { return true }
        return isMicrosoftTeams(appName: appName, bundleIdentifier: bundleIdentifier)
            || (isProtectedOutlook(bundleIdentifier: bundleIdentifier, sharingState: sharingState)
                && layer == Int(CGWindowLevelForKey(.normalWindow)))
    }

    static func minimizedTitleDecision(
        appName: String,
        bundleIdentifier: String?,
        title: String,
        matchingSharingStates: [Int]?,
        confirmedUntitledStandardWindow: Bool = false
    ) -> MinimizedTitleDecision {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            return confirmedUntitledStandardWindow ? .redactTitle : .exclude
        }
        guard let matchingSharingStates,
              !matchingSharingStates.isEmpty else {
            return .redactTitle
        }
        if bundleIdentifier == "com.microsoft.Outlook", matchingSharingStates.contains(0) {
            return .redactTitle
        }
        return matchingSharingStates.contains {
            canListWindow(
                appName: appName,
                bundleIdentifier: bundleIdentifier,
                title: trimmedTitle,
                sharingState: $0
            )
        } ? .showTitle : .exclude
    }

    static func canCaptureMinimizedPreview(
        matchedSharingState: Int?,
        titleDecision: MinimizedTitleDecision
    ) -> Bool {
        titleDecision == .showTitle && matchedSharingState.map { $0 != 0 } == true
    }

    static func isMicrosoftTeams(appName: String, bundleIdentifier: String?) -> Bool {
        let normalizedName = appName.lowercased()
        let normalizedBundle = (bundleIdentifier ?? "").lowercased()
        return normalizedName.contains("teams")
            && normalizedBundle.hasPrefix("com.microsoft.teams")
    }
}

enum WindowEligibilityPolicy {
    /// Strict app-level eligibility used for app-only fallback rows and host
    /// process selection. Accessory applications must not become app-only
    /// tiles; they are eligible only through a concrete WindowServer/AX row.
    static func canIncludeApplication(
        processIdentifier: pid_t,
        currentProcessIdentifier: pid_t,
        activationPolicy: NSApplication.ActivationPolicy,
        isFinishedLaunching: Bool
    ) -> Bool {
        isFinishedLaunching
            && processIdentifier != currentProcessIdentifier
            && activationPolicy == .regular
    }

    static func canIncludeWindowApplication(
        processIdentifier: pid_t,
        currentProcessIdentifier: pid_t,
        activationPolicy: NSApplication.ActivationPolicy,
        isFinishedLaunching: Bool
    ) -> Bool {
        isFinishedLaunching
            && processIdentifier != currentProcessIdentifier
            && (activationPolicy == .regular || activationPolicy == .accessory)
    }
}

enum ApplicationFallbackPolicy {
    static func processIdentifiers(
        from applications: [RunningApplicationDescriptor],
        representedApplicationPIDs: Set<pid_t>,
        currentProcessIdentifier: pid_t,
        frontmostPID: pid_t?,
        scope: SBWindowScope
    ) -> [pid_t] {
        // Window-scoped switchers must contain concrete window rows. App-only
        // placeholders create full-size tiles that can never have a preview and
        // also pull applications from outside the selected Space into the grid.
        // Keep the fallback only for current-app mode, where it prevents an
        // otherwise empty selector when the frontmost app has no eligible row.
        guard scope == .currentApp, let frontmostPID else { return [] }

        var seen = Set<pid_t>()
        return applications.compactMap { application in
            let pid = application.processIdentifier
            guard !representedApplicationPIDs.contains(pid),
                  WindowEligibilityPolicy.canIncludeApplication(
                      processIdentifier: pid,
                      currentProcessIdentifier: currentProcessIdentifier,
                      activationPolicy: application.activationPolicy,
                      isFinishedLaunching: application.isFinishedLaunching
                  ),
                  pid == frontmostPID,
                  seen.insert(pid).inserted else {
                return nil
            }
            return pid
        }
    }
}

enum RememberedWindowFallbackPolicy {
    /// Some apps remove their minimized window from AXWindows even though the
    /// same concrete, shareable WindowServer row still exists off-screen. Only
    /// restore an app row when every independent signal agrees; a
    /// generic running-app fallback would pull unrelated background apps into
    /// the window-scoped selector.
    static func shouldInclude(
        scope: SBWindowScope,
        activationPolicy: NSApplication.ActivationPolicy,
        isFinishedLaunching: Bool,
        isHidden: Bool,
        isAlreadyRepresented: Bool,
        axWindowListIsEmpty: Bool,
        hasRetainedOffscreenWindow: Bool
    ) -> Bool {
        scope == .currentSpace
            && activationPolicy == .regular
            && isFinishedLaunching
            && !isHidden
            && !isAlreadyRepresented
            && axWindowListIsEmpty
            && hasRetainedOffscreenWindow
    }
}

struct RememberedConcreteWindow: Codable, Equatable, Sendable {
    let windowID: CGWindowID
    let hostProcessIdentifier: pid_t
    let windowProcessIdentifier: pid_t
    let appName: String
    let bundleIdentifier: String?
}

struct RunningApplicationDescriptor: Equatable {
    let processIdentifier: pid_t
    let activationPolicy: NSApplication.ActivationPolicy
    let isFinishedLaunching: Bool
    let bundleIdentifier: String?
    let bundleURL: URL?
}

struct RunningApplicationSnapshot {
    let applications: [NSRunningApplication]
    let applicationsByProcessIdentifier: [pid_t: NSRunningApplication]
    let discardedInvalidProcessIdentifiers: Int
    let coalescedDuplicateProcessIdentifiers: Int

    static func coalescing(_ applications: [NSRunningApplication]) -> RunningApplicationSnapshot {
        var orderedApplications: [NSRunningApplication] = []
        var orderedIndexByProcessIdentifier: [pid_t: Int] = [:]
        var applicationsByProcessIdentifier: [pid_t: NSRunningApplication] = [:]
        var discardedInvalidProcessIdentifiers = 0
        var coalescedDuplicateProcessIdentifiers = 0

        for application in applications {
            let processIdentifier = application.processIdentifier
            guard processIdentifier > 0 else {
                discardedInvalidProcessIdentifiers += 1
                continue
            }

            if let existingIndex = orderedIndexByProcessIdentifier[processIdentifier] {
                coalescedDuplicateProcessIdentifiers += 1
                let existingApplication = orderedApplications[existingIndex]
                if existingApplication.isTerminated && !application.isTerminated {
                    orderedApplications[existingIndex] = application
                    applicationsByProcessIdentifier[processIdentifier] = application
                }
                continue
            }

            orderedIndexByProcessIdentifier[processIdentifier] = orderedApplications.count
            orderedApplications.append(application)
            applicationsByProcessIdentifier[processIdentifier] = application
        }

        return RunningApplicationSnapshot(
            applications: orderedApplications,
            applicationsByProcessIdentifier: applicationsByProcessIdentifier,
            discardedInvalidProcessIdentifiers: discardedInvalidProcessIdentifiers,
            coalescedDuplicateProcessIdentifiers: coalescedDuplicateProcessIdentifiers
        )
    }
}

enum HostedWindowApplicationPolicy {
    /// Returns the process that should own app-level actions for a concrete
    /// WindowServer/AX surface. A nested accessory process resolves to its
    /// running regular host. A standalone accessory app keeps its own PID so
    /// real menu-bar-app windows remain switchable without creating app-only
    /// fallback tiles. This is deliberately bundle-name agnostic: process
    /// topology, not an app allowlist, establishes ownership.
    static func hostProcessIdentifier(
        for windowOwner: RunningApplicationDescriptor,
        among runningApplications: [RunningApplicationDescriptor],
        currentProcessIdentifier: pid_t
    ) -> pid_t? {
        if WindowEligibilityPolicy.canIncludeApplication(
            processIdentifier: windowOwner.processIdentifier,
            currentProcessIdentifier: currentProcessIdentifier,
            activationPolicy: windowOwner.activationPolicy,
            isFinishedLaunching: windowOwner.isFinishedLaunching
        ) {
            return windowOwner.processIdentifier
        }

        guard WindowEligibilityPolicy.canIncludeWindowApplication(
                  processIdentifier: windowOwner.processIdentifier,
                  currentProcessIdentifier: currentProcessIdentifier,
                  activationPolicy: windowOwner.activationPolicy,
                  isFinishedLaunching: windowOwner.isFinishedLaunching
              ),
              windowOwner.activationPolicy == .accessory,
              let childBundleURL = windowOwner.bundleURL else {
            return nil
        }

        let nestedRegularHost = runningApplications
            .filter { candidate in
                WindowEligibilityPolicy.canIncludeApplication(
                    processIdentifier: candidate.processIdentifier,
                    currentProcessIdentifier: currentProcessIdentifier,
                    activationPolicy: candidate.activationPolicy,
                    isFinishedLaunching: candidate.isFinishedLaunching
                ) && isNestedBundle(childBundleURL, inside: candidate.bundleURL)
            }
            .max { lhs, rhs in
                (lhs.bundleURL?.standardizedFileURL.pathComponents.count ?? 0)
                    < (rhs.bundleURL?.standardizedFileURL.pathComponents.count ?? 0)
            }?
            .processIdentifier
        return nestedRegularHost ?? windowOwner.processIdentifier
    }

    static func isNestedBundle(_ childBundleURL: URL, inside hostBundleURL: URL?) -> Bool {
        guard let hostBundleURL else { return false }
        let childPath = childBundleURL.standardizedFileURL.path
        let hostContentsPath = hostBundleURL.standardizedFileURL
            .appendingPathComponent("Contents", isDirectory: true)
            .path
        return childPath.hasPrefix(hostContentsPath + "/")
    }
}

enum HostedWindowSurfacePolicy {
    /// Some applications publish the same logical window through both their
    /// regular process and a nested renderer/helper process. Prefer the regular
    /// process for an exact geometric mirror; keep helper-owned surfaces whose
    /// geometry is unique, because those are the windows the host does not own.
    static func filteringMirroredHostedSurfaces(_ items: [WindowItem]) -> [WindowItem] {
        let directSurfaceKeys = Set(items.compactMap { item -> SurfaceKey? in
            guard item.windowOwnerPID == nil else { return nil }
            return SurfaceKey(hostPID: item.pid, bounds: item.bounds)
        })
        return items.filter { item in
            guard item.windowOwnerPID != nil else { return true }
            return !directSurfaceKeys.contains(SurfaceKey(hostPID: item.pid, bounds: item.bounds))
        }
    }

    private struct SurfaceKey: Hashable {
        let hostPID: pid_t
        let x: Int
        let y: Int
        let width: Int
        let height: Int

        init(hostPID: pid_t, bounds: CGRect) {
            self.hostPID = hostPID
            x = Int(bounds.origin.x.rounded())
            y = Int(bounds.origin.y.rounded())
            width = Int(bounds.width.rounded())
            height = Int(bounds.height.rounded())
        }
    }
}

struct AXTopLevelWindowCandidate: Equatable, Sendable {
    let title: String?
    let frame: CGRect
    let isSwitcherWindow: Bool
    let isFloatingWindow: Bool
    let isStandardWindow: Bool

    init(
        title: String?,
        frame: CGRect,
        isSwitcherWindow: Bool = true,
        isFloatingWindow: Bool = false,
        isStandardWindow: Bool = false
    ) {
        self.title = title
        self.frame = frame
        self.isSwitcherWindow = isSwitcherWindow
        self.isFloatingWindow = isFloatingWindow
        self.isStandardWindow = isStandardWindow
    }
}

private struct ValidatedFloatingWindowSignature: Hashable, Sendable {
    let windowProcessIdentifier: pid_t
    let bundleIdentifier: String?
    let title: String
    let x: Int
    let y: Int
    let width: Int
    let height: Int

    init(_ item: WindowItem) {
        windowProcessIdentifier = item.windowProcessIdentifier
        bundleIdentifier = item.bundleIdentifier
        title = item.title
        x = Int(item.bounds.origin.x.rounded())
        y = Int(item.bounds.origin.y.rounded())
        width = Int(item.bounds.width.rounded())
        height = Int(item.bounds.height.rounded())
    }
}

enum WindowLayerEligibilityPolicy {
    private static let normalLayer = Int(CGWindowLevelForKey(.normalWindow))
    private static let floatingLayer = Int(CGWindowLevelForKey(.floatingWindow))

    static func canConsider(layer: Int, title: String) -> Bool {
        if layer == normalLayer || requiresStandardAXMatch(layer: layer) { return true }
        guard layer == floatingLayer else { return false }
        return !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func requiresFloatingAXMatch(layer: Int) -> Bool {
        layer == floatingLayer
    }

    // Electron can place a real AXStandardWindow just below the normal layer.
    // Admit only this specific layer, with fresh AX validation at enumeration.
    static func requiresStandardAXMatch(layer: Int) -> Bool {
        layer == normalLayer - 1
    }

    static func canCaptureState(layer: Int) -> Bool {
        layer == normalLayer || layer == floatingLayer || requiresStandardAXMatch(layer: layer)
    }

    static func canIncludeInCurrentSpace(
        layer: Int,
        isOnScreen: Bool,
        hostHasOnScreenWindow: Bool
    ) -> Bool {
        if isOnScreen { return true }
        return layer == floatingLayer && hostHasOnScreenWindow
    }
}

enum AXWindowEligibilityPolicy {
    /// Single-surface apps stay on the fast CGWindowList path. Apps exposing
    /// several WindowServer surfaces get a semantic top-level-window check so
    /// named and unnamed Chromium-style child surfaces are treated alike.
    static func requiresValidation(
        _ items: [WindowItem],
        requiredFloatingWindowIDs: Set<CGWindowID> = [],
        requiredStandardWindowIDs: Set<CGWindowID> = []
    ) -> Bool {
        let requiredIDs = requiredFloatingWindowIDs.union(requiredStandardWindowIDs).intersection(items.map(\.id))
        let ordinaryItemCount = items.reduce(into: 0) { count, item in
            if !requiredIDs.contains(item.id) { count += 1 }
        }
        return ordinaryItemCount > 1 || !requiredIDs.isEmpty
    }

    /// Keep only CGWindow rows that map one-to-one to the app's AXWindows list.
    /// Ordinary layer-0 rows fail open on unavailable or ambiguous AX evidence.
    /// Floating-layer rows fail closed because that layer also contains app UI
    /// surfaces which are not independent switcher windows.
    static func filteredItems(
        _ items: [WindowItem],
        candidates: [AXTopLevelWindowCandidate]?,
        requiredFloatingWindowIDs: Set<CGWindowID> = [],
        trustedFloatingWindowIDs: Set<CGWindowID> = [],
        requiredStandardWindowIDs: Set<CGWindowID> = []
    ) -> [WindowItem] {
        let standardItems = items.filter { requiredStandardWindowIDs.contains($0.id) }
        let standardCandidates = (candidates ?? []).filter { $0.isSwitcherWindow && $0.isStandardWindow }
        // Require an unambiguous frame match in both directions. Unlike floating
        // plugin windows, these rows never use remembered validation on AX loss.
        let matches = standardItems.map { matchIndex(for: $0, candidates: standardCandidates) }
        let counts = Dictionary(matches.compactMap { $0 }.map { ($0, 1) }, uniquingKeysWith: +)
        var allowedIDs = Set<CGWindowID>(zip(standardItems, matches).compactMap { item, match in
            guard let match, counts[match] == 1 else { return nil }
            return item.id
        })
        let ordinaryAndFloating = filteredOrdinaryAndFloatingItems(
            items.filter { !requiredStandardWindowIDs.contains($0.id) },
            candidates: candidates,
            requiredFloatingWindowIDs: requiredFloatingWindowIDs,
            trustedFloatingWindowIDs: trustedFloatingWindowIDs
        )
        allowedIDs.formUnion(ordinaryAndFloating.map(\.id))
        return items.filter { allowedIDs.contains($0.id) }
    }

    private static func filteredOrdinaryAndFloatingItems(
        _ items: [WindowItem],
        candidates: [AXTopLevelWindowCandidate]?,
        requiredFloatingWindowIDs: Set<CGWindowID>,
        trustedFloatingWindowIDs: Set<CGWindowID>
    ) -> [WindowItem] {
        let requiredIDs = requiredFloatingWindowIDs.intersection(items.map(\.id))
        let trustedRequiredIDs = trustedFloatingWindowIDs.intersection(requiredIDs)
        let ordinaryItems = items.filter { !requiredIDs.contains($0.id) }
        let shouldValidateOrdinaryItems = ordinaryItems.count > 1
        guard shouldValidateOrdinaryItems || !requiredIDs.isEmpty else {
            return items
        }
        guard let candidates else {
            return items.filter {
                !requiredIDs.contains($0.id) || trustedRequiredIDs.contains($0.id)
            }
        }
        let switcherCandidates = candidates.filter(\.isSwitcherWindow)
        guard !switcherCandidates.isEmpty else {
            return items.filter {
                !requiredIDs.contains($0.id) || trustedRequiredIDs.contains($0.id)
            }
        }

        let floatingCandidates = switcherCandidates.filter(\.isFloatingWindow)
        let requiredItems = items.filter { requiredIDs.contains($0.id) }
        let requiredMatches = requiredItems.map {
            exactMatchIndex(for: $0, candidates: floatingCandidates)
        }
        let requiredMatchCounts = Dictionary(
            requiredMatches.compactMap { $0 }.map { ($0, 1) },
            uniquingKeysWith: +
        )
        let axMatchedRequiredIDs = Set<CGWindowID>(zip(requiredItems, requiredMatches).compactMap { item, matchIndex in
            guard let matchIndex, requiredMatchCounts[matchIndex] == 1 else { return nil }
            return item.id
        })
        let safeRequiredIDs = axMatchedRequiredIDs.union(trustedRequiredIDs)
        let strictlyFilteredItems = items.filter {
            !requiredIDs.contains($0.id) || safeRequiredIDs.contains($0.id)
        }
        guard shouldValidateOrdinaryItems else { return strictlyFilteredItems }

        let matches = ordinaryItems.map { matchIndex(for: $0, candidates: switcherCandidates) }
        let matchedIndices = matches.compactMap { $0 }
        guard !matchedIndices.isEmpty,
              Set(matchedIndices).count == matchedIndices.count else {
            return strictlyFilteredItems
        }

        let allowedOrdinaryIDs = Set(zip(ordinaryItems, matches).compactMap { item, matchIndex in
            matchIndex == nil ? nil : item.id
        })
        return strictlyFilteredItems.filter { item in
            requiredIDs.contains(item.id) || allowedOrdinaryIDs.contains(item.id)
        }
    }

    private static func exactMatchIndex(
        for item: WindowItem,
        candidates: [AXTopLevelWindowCandidate]
    ) -> Int? {
        let trimmedTitle = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return nil }
        let matches = candidates.indices.filter {
            candidates[$0].title == item.title
                && WindowActivator.framesAreClose(candidates[$0].frame, item.bounds)
        }
        return matches.count == 1 ? matches[0] : nil
    }

    private static func matchIndex(
        for item: WindowItem,
        candidates: [AXTopLevelWindowCandidate]
    ) -> Int? {
        let frameMatches = candidates.indices.filter {
            WindowActivator.framesAreClose(candidates[$0].frame, item.bounds)
        }
        guard !frameMatches.isEmpty else { return nil }
        guard frameMatches.count > 1 else { return frameMatches[0] }

        let trimmedTitle = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return nil }
        let titleAndFrameMatches = frameMatches.filter {
            candidates[$0].title == item.title
        }
        return titleAndFrameMatches.count == 1 ? titleAndFrameMatches[0] : nil
    }
}

struct WindowSharingStateIndex {
    private struct Key: Hashable {
        let pid: pid_t
        let title: String
    }

    struct Match: Equatable {
        let windowID: CGWindowID
        let sharingState: Int
    }

    private struct FramedMatch {
        let match: Match
        let bounds: CGRect
    }

    private struct RetainedWindowEvidence {
        let title: String
        let ownerPID: pid_t
        let sharingState: Int
        let bounds: CGRect
        let isOnScreen: Bool?
        let alpha: Double
    }

    private let matchesByKey: [Key: [Match]]
    private let framedMatchesByPID: [pid_t: [FramedMatch]]
    private let retainedWindowsByID: [CGWindowID: RetainedWindowEvidence]
    let windowProcessIdentifiers: Set<pid_t>

    private init(
        matchesByKey: [Key: [Match]],
        framedMatchesByPID: [pid_t: [FramedMatch]],
        retainedWindowsByID: [CGWindowID: RetainedWindowEvidence],
        windowProcessIdentifiers: Set<pid_t>
    ) {
        self.matchesByKey = matchesByKey
        self.framedMatchesByPID = framedMatchesByPID
        self.retainedWindowsByID = retainedWindowsByID
        self.windowProcessIdentifiers = windowProcessIdentifiers
    }

    static func fromCurrentWindowList() -> Self {
        guard let rawList = CGWindowListCopyWindowInfo(
            [.optionAll, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return WindowSharingStateIndex(
                matchesByKey: [:],
                framedMatchesByPID: [:],
                retainedWindowsByID: [:],
                windowProcessIdentifiers: []
            )
        }
        return WindowSharingStateIndex(rawList: rawList)
    }

    init(rawList: [[String: Any]]) {
        var matchesByKey: [Key: [Match]] = [:]
        var framedMatchesByPID: [pid_t: [FramedMatch]] = [:]
        var retainedWindowsByID: [CGWindowID: RetainedWindowEvidence] = [:]
        var windowProcessIdentifiers = Set<pid_t>()
        for entry in rawList {
            guard let windowID = entry[kCGWindowNumber as String] as? UInt32,
                  let ownerPID = entry[kCGWindowOwnerPID as String] as? Int32,
                  let layer = entry[kCGWindowLayer as String] as? Int,
                  layer == 0 else {
                continue
            }
            windowProcessIdentifiers.insert(ownerPID)
            let sharingState = entry[kCGWindowSharingState as String] as? Int ?? 0
            let match = Match(windowID: windowID, sharingState: sharingState)
            if let boundsDictionary = entry[kCGWindowBounds as String] as? NSDictionary,
               let bounds = CGRect(dictionaryRepresentation: boundsDictionary) {
                framedMatchesByPID[ownerPID, default: []].append(
                    FramedMatch(match: match, bounds: bounds)
                )
                if let alpha = entry[kCGWindowAlpha as String] as? Double {
                    retainedWindowsByID[windowID] = RetainedWindowEvidence(
                        title: sharingState == 0 ? "" : entry[kCGWindowName as String] as? String ?? "",
                        ownerPID: ownerPID,
                        sharingState: sharingState,
                        bounds: bounds,
                        isOnScreen: entry[kCGWindowIsOnscreen as String] as? Bool,
                        alpha: alpha
                    )
                }
            }
            let title = (entry[kCGWindowName as String] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }
            matchesByKey[Key(pid: ownerPID, title: title), default: []].append(
                match
            )
        }
        self.matchesByKey = matchesByKey
        self.framedMatchesByPID = framedMatchesByPID
        self.retainedWindowsByID = retainedWindowsByID
        self.windowProcessIdentifiers = windowProcessIdentifiers
    }

    func sharingStates(pid: pid_t, title: String) -> [Int]? {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return nil }
        return matchesByKey[Key(pid: pid, title: trimmedTitle)]?.map(\.sharingState)
    }

    /// A minimized window remains in CGWindowList with its original WindowServer
    /// ID even though current-Space snapshots stop returning it. Reuse that ID
    /// only when pid + exact raw title identify one layer-0 row. Ambiguous rows
    /// keep the synthetic ID so a preview can never be borrowed from a sibling.
    func uniqueWindow(pid: pid_t, title: String) -> Match? {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty,
              let matches = matchesByKey[Key(pid: pid, title: trimmedTitle)],
              matches.count == 1 else {
            return nil
        }
        return matches[0]
    }

    /// AX and WindowServer titles can differ for the same document window.
    /// A full-frame match within the same process is a safe fallback only when
    /// exactly one layer-0 row matches; ambiguity keeps the synthetic identity.
    func uniqueWindow(pid: pid_t, bounds: CGRect) -> Match? {
        let matches = framedMatchesByPID[pid, default: []].filter {
            Self.framesAreClose($0.bounds, bounds)
        }
        return matches.count == 1 ? matches[0].match : nil
    }

    /// Exact WindowServer identity is required because an off-screen row alone
    /// cannot distinguish a minimized window from unrelated app surfaces. The
    /// caller must also have observed an empty AXWindows list for this owner.
    func hasSafeRetainedOffscreenWindow(windowID: CGWindowID, ownerPID: pid_t) -> Bool {
        guard let evidence = retainedWindowsByID[windowID],
              evidence.ownerPID == ownerPID,
              evidence.sharingState != 0,
              evidence.alpha > 0,
              evidence.isOnScreen != true,
              evidence.bounds.width >= 120,
              evidence.bounds.height >= 80 else {
            return false
        }
        return true
    }

    /// A visible sibling already represents the app, but cannot activate a
    /// different document. Keep distinct concrete IDs, never helper surfaces
    /// inferred from geometry or an empty AX list.
    func offSpaceSiblings(visible: [WindowItem], remembered: [RememberedConcreteWindow],
                          isOnOtherDesktop: (CGWindowID) -> Bool) -> [WindowItem] {
        let hosts = Dictionary(grouping: visible, by: \.pid)
        var seen = Set(visible.map(\.id))
        return remembered.compactMap { window in
            let id = window.windowID, owner = window.windowProcessIdentifier
            guard !seen.contains(id),
                  let sibling = hosts[window.hostProcessIdentifier]?.first(where: {
                      $0.windowProcessIdentifier == owner && !$0.isApplicationFallback && !$0.isMinimized &&
                      $0.bundleIdentifier == window.bundleIdentifier &&
                      (window.bundleIdentifier != nil || $0.appName == window.appName)
                  }),
                  hasSafeRetainedOffscreenWindow(windowID: id, ownerPID: owner),
                  let source = retainedWindowsByID[id], isOnOtherDesktop(id) else { return nil }
            seen.insert(id)
            return WindowItem(windowID: id, pid: sibling.pid, appName: sibling.appName,
                title: source.title, bounds: source.bounds, isFrontmostApp: false,
                isMinimized: false, canCapturePreview: false, isTitleRedacted: false,
                preview: nil, icon: sibling.icon, bundleIdentifier: sibling.bundleIdentifier,
                windowOwnerPID: sibling.windowOwnerPID,
                retainedPreviewKey: .init(windowID: id, ownerPID: owner, sourceSize: source.bounds.size))
        }
    }

    /// One application action may represent several real windows. Resolve
    /// pixels independently of the action and never guess from title or size.
    func retainedPreviewKey(
        for windows: [RememberedConcreteWindow],
        focusedID: (pid_t) -> CGWindowID?
    ) -> WindowItem.RetainedPreviewKey? {
        let live = windows.filter { window in
            retainedWindowsByID[window.windowID]?.ownerPID == window.windowProcessIdentifier
        }
        guard let first = live.first else { return nil }
        let owner = first.windowProcessIdentifier
        let id: CGWindowID
        if live.count == 1 {
            id = first.windowID
        } else {
            // Check focus before filtering protected surfaces. Otherwise a
            // protected focused window could show another document's pixels.
            guard live.allSatisfy({ $0.windowProcessIdentifier == owner }),
                  let focused = focusedID(owner),
                  live.contains(where: { $0.windowID == focused }) else { return nil }
            id = focused
        }
        guard hasSafeRetainedOffscreenWindow(windowID: id, ownerPID: owner),
              let source = retainedWindowsByID[id] else { return nil }
        return .init(windowID: id, ownerPID: owner, sourceSize: source.bounds.size)
    }

    private static func framesAreClose(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        let tolerance: CGFloat = 2
        return abs(lhs.minX - rhs.minX) <= tolerance
            && abs(lhs.minY - rhs.minY) <= tolerance
            && abs(lhs.width - rhs.width) <= tolerance
            && abs(lhs.height - rhs.height) <= tolerance
    }
}

/// SwiftUI's `Image(nsImage:)` caches its rendered bitmap keyed by the
/// NSImage's `name`. `NSRunningApplication.icon` hands back name-less images,
/// so inside a recycling container (the switcher's `LazyVGrid`) SwiftUI can
/// serve a previously-cached bitmap for a different app when a tile view is
/// reused — e.g. Finder's tile showing Codex's icon after the minimized merge
/// mutates the displayed list. Returning a uniquely-named copy (keyed by bundle
/// id, falling back to app name) gives each app its own cache entry so reuse
/// resolves the right icon. Copy first so the shared app icon is never mutated.
///
/// AppKit's name registry retains every named image for the process lifetime,
/// so the named copy is created once per app identity and reused. A fresh copy
/// per snapshot retained ~55k icons after 22 h (254 MB footprint). An app whose
/// icon changes while SwitchBlade runs keeps its first icon until relaunch.
enum IconNaming {
    private static let namedIcons = LockedValue<[String: NSImage]>([:])

    static func named(_ icon: NSImage?, bundleIdentifier: String?, appName: String) -> NSImage? {
        guard let icon else { return nil }
        let baseName = bundleIdentifier ?? appName
        return namedIcons.withValue { cache in
            if let cached = cache[baseName] { return cached }
            guard let copy = icon.copy() as? NSImage else { return icon }
            if !copy.setName(baseName) {
                copy.setName("\(baseName)-\(UUID().uuidString)")
            }
            cache[baseName] = copy
            return copy
        }
    }
}

final class WindowCatalog: WindowSnapshotProviding, Sendable {
    private struct WindowApplicationResolution {
        let windowApplication: NSRunningApplication
        let hostApplication: NSRunningApplication

        var windowProcessIdentifier: pid_t { windowApplication.processIdentifier }
        var hostProcessIdentifier: pid_t { hostApplication.processIdentifier }
        var windowOwnerPID: pid_t? {
            windowProcessIdentifier == hostProcessIdentifier ? nil : windowProcessIdentifier
        }
        var appName: String {
            hostApplication.localizedName
                ?? hostApplication.bundleIdentifier
                ?? windowApplication.localizedName
                ?? "Application"
        }
    }

    enum FallbackAttemptResult: @unchecked Sendable {
        case success(NSImage)
        case failed
        case timedOut
        case resourceLimited
    }

    private let excludedBundleIdentifiers: Set<String> = [
        "com.apple.loginwindow", // Session-management surfaces are not user windows.
        "com.apple.PasswordsUIAgent",
        "com.apple.PasskeysUIService",
        "com.apple.Safari.PasswordBreachAgent",
        "com.openai.sky.CUAService" // Software cursor overlays, not user windows.
    ]

    // Independent bounded lanes: stalled SCKit calls cannot starve CG recovery.
    // At most twelve platform calls can outlive their soft timeouts process-wide.
    static let processCapturePermitPool = CapturePermitPool(limit: 6)
    static let processFallbackPermitPool = CapturePermitPool(limit: 6)
    private static let auxiliaryWindowAXTimeoutSeconds: Float = 0.05
    private static let maximumAuxiliaryValidationApplications = 8
    private static let maximumAuxiliaryValidationWindows = 64
    private static let maximumAuxiliaryWindowsPerApplication = 32
    private static let maximumAuxiliaryValidationSeconds: TimeInterval = 0.15

    private let contentCache = SCContentCache()
    private let capturePermitPool: CapturePermitPool
    private let minimizedSnapshotCoalescer = InFlightTaskCoalescer<MinimizedSnapshotContext, MinimizedWindowSnapshot>()
    private let minimizedSnapshotEpoch = LockedValue<UInt64>(0)
    private struct MinimizedScanProgress {
        var appOffset = 0
        var windowOffsets: [pid_t: Int] = [:]
    }
    private let minimizedScanProgress = LockedValue(MinimizedScanProgress())
    // A hint for bypassing a partial cached list. Never authorizes display.
    private let offscreenHosts = LockedValue<Set<pid_t>>([])
    private let rememberedConcreteWindows = LockedValue<[pid_t: [RememberedConcreteWindow]]>([:])
    private let validatedFloatingWindowSignatures = LockedValue<
        [pid_t: Set<ValidatedFloatingWindowSignature>]
    >([:])

    #if DEBUG
    // Exercise the real capture/fallback pipeline without test-runner TCC access.
    struct CaptureTestHooks: Sendable {
        var permission: @Sendable () -> Bool
        var windows: @Sendable () async -> [SCWindow]?
        var states: @Sendable (Set<CGWindowID>) -> [CGWindowID: PreviewCaptureWindowState]
        var fallback: @Sendable (CGWindowID) async -> FallbackAttemptResult
    }
    private let captureTestHooks: CaptureTestHooks?

    init(captureTestHooks: CaptureTestHooks? = nil) {
        self.captureTestHooks = captureTestHooks
        capturePermitPool = Self.processCapturePermitPool
    }
    #else
    init() {
        capturePermitPool = Self.processCapturePermitPool
    }
    #endif

    private func previewCapturePermission() -> Bool {
        #if DEBUG
        if let captureTestHooks { return captureTestHooks.permission() }
        #endif
        return CGPreflightScreenCaptureAccess()
    }

    private func previewContentWindows() async -> [SCWindow]? {
        #if DEBUG
        if let captureTestHooks { return await captureTestHooks.windows() }
        #endif
        await refreshContentCacheIfStale()
        return await contentCache.content?.windows
    }

    private func previewWindowStates(
        for ids: Set<CGWindowID>, allowedMissingOnScreenWindowIDs: Set<CGWindowID>
    ) -> [CGWindowID: PreviewCaptureWindowState] {
        #if DEBUG
        if let captureTestHooks { return captureTestHooks.states(ids) }
        #endif
        return Self.captureWindowStates(for: ids, allowedMissingOnScreenWindowIDs: allowedMissingOnScreenWindowIDs)
    }

    private func previewFallback(
        windowID: CGWindowID, maxDim: Int, timeoutMs: Int, permitPool: CapturePermitPool
    ) async -> FallbackAttemptResult {
        #if DEBUG
        if let captureTestHooks { return await captureTestHooks.fallback(windowID) }
        #endif
        return await Self.captureFallbackWithSoftTimeout(
            windowID: windowID, maxDim: maxDim, timeoutMs: timeoutMs, permitPool: permitPool
        )
    }

    private static func captureWindowStates(
        for windowIDs: Set<CGWindowID>,
        allowedMissingOnScreenWindowIDs: Set<CGWindowID> = []
    ) -> [CGWindowID: PreviewCaptureWindowState] {
        guard !windowIDs.isEmpty else { return [:] }
        // CGWindowListCreateDescriptionFromArray returns an empty list on
        // current macOS even for valid visible IDs. Use the same public window
        // list surface as enumeration and filter it down to this small batch.
        guard let rawList = CGWindowListCopyWindowInfo(
            [.optionAll, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return [:]
        }

        var states: [CGWindowID: PreviewCaptureWindowState] = [:]
        states.reserveCapacity(windowIDs.count)
        for entry in rawList {
            guard let windowID = entry[kCGWindowNumber as String] as? UInt32,
                  windowIDs.contains(windowID),
                  let ownerPID = entry[kCGWindowOwnerPID as String] as? Int32,
                  let layer = entry[kCGWindowLayer as String] as? Int,
                  WindowLayerEligibilityPolicy.canCaptureState(layer: layer),
                  let boundsDictionary = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDictionary),
                  let isOnScreen = PreviewCaptureStabilityPolicy.onScreenState(
                      rawValue: entry[kCGWindowIsOnscreen as String],
                      allowMissingAsOffscreen: allowedMissingOnScreenWindowIDs.contains(windowID)
                  ),
                  let sharingState = entry[kCGWindowSharingState as String] as? Int,
                  let alpha = entry[kCGWindowAlpha as String] as? Double else {
                continue
            }
            states[windowID] = PreviewCaptureWindowState(
                ownerPID: ownerPID,
                bounds: bounds,
                isOnScreen: isOnScreen,
                sharingState: sharingState,
                alpha: alpha
            )
        }
        return states
    }

    /// Re-warms the cache after a capture session so the next Cmd+Tab is fast.
    func refreshContentCache() async {
        await contentCache.refreshIfAllowed()
    }

    func refreshContentCache(context: String) async {
        await contentCache.refreshIfAllowed(successContext: context)
    }

    /// Like `refreshContentCache` but no-op when the cache is still fresh.
    /// Called from SwitcherStore on every NSWorkspace app activation so the
    /// cache stays warm while the user is doing anything at all. The staleness
    /// gate prevents this from hammering SCKit during rapid app switches.
    func refreshContentCacheIfStale() async {
        await contentCache.refreshIfStale()
    }

    func invalidateContentCache(reason: String) async {
        await contentCache.invalidate(reason: reason)
    }

    /// Drops stale SCWindow refs after process topology changes, then warms
    /// replacement content before the next Cmd+Tab preview batch needs it.
    func invalidateAndRefreshContentCache(reason: String, context: String) async {
        await contentCache.invalidate(reason: reason)
        await contentCache.refreshIfAllowed(successContext: context)
    }

    /// Fast path used on the Cmd+Tab critical path. The current-app scope may
    /// include one icon-only empty-state fallback. Current-Space fallbacks that
    /// require minimized/AX evidence arrive lazily via `snapshotMinimized`.
    /// Skips the AX walk for minimized windows entirely; merge concrete
    /// minimized rows in lazily via `snapshotMinimized`.
    /// One AX cost remains: the frontmost app's focused-window probe in
    /// `normalizeFrontmostWindowOrder`, only when that app has several visible
    /// windows, bounded by the 0.25 s messaging timeout and reported as
    /// `ax_ms` in the `frontmost_focus_normalize` metric.
    func snapshotVisibleOnly() -> [WindowItem] {
        snapshotVisibleOnlyWithFocus().items
    }

    func snapshotVisibleOnlyWithFocus() -> VisibleWindowSnapshot {
        PerformanceDiagnostics.$correlationID.withValue(PerformanceDiagnostics.correlationID ?? UUID().uuidString) {
            let result = snapshotInternal(includeMinimized: false)
            PerformanceDiagnostics.recordWindowOrder("catalog_visible_order", items: result.visible, fields: [:])
            return VisibleWindowSnapshot(items: result.visible, focusedWindow: result.focusedWindow)
        }
    }

    /// Returns minimized windows from an AX walk. ~150–500ms with many running
    /// apps — call from a background task and merge into items after the panel
    /// is already on screen. Safe to call AX read APIs off the main thread.
    func snapshotMinimized(cancellation: CooperativeCancellationToken) async -> MinimizedWindowSnapshot {
        guard !cancellation.isCancelled else {
            return MinimizedWindowSnapshot(items: [], isComplete: false)
        }
        let requestEpoch = minimizedSnapshotEpoch.withValue { epoch in
            epoch &+= 1
            return epoch
        }
        let context = MinimizedSnapshotContext(
            requestEpoch: requestEpoch,
            frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
            scope: WindowFilterState.scope,
            hiddenAppTokens: HiddenAppFilterState.normalizedTokens
        )
        return await minimizedSnapshotCoalescer.value(for: context) { [self] in
            guard !cancellation.isCancelled else {
                return MinimizedWindowSnapshot(items: [], isComplete: false)
            }
            return minimizedItems(
                excluding: Set(),
                frontmostPID: context.frontmostPID,
                sharingStateIndex: WindowSharingStateIndex.fromCurrentWindowList(),
                scope: context.scope,
                hiddenAppTokens: context.hiddenAppTokens,
                cancellation: cancellation
            )
        } ?? MinimizedWindowSnapshot(items: [], isComplete: false)
    }

    func snapshot() -> [WindowItem] {
        let result = snapshotInternal(includeMinimized: true)
        return result.visible + result.minimized
    }

    private struct SnapshotResult {
        let visible: [WindowItem]
        let minimized: [WindowItem]
        var focusedWindow: WindowItem? = nil
    }

    private func snapshotInternal(includeMinimized: Bool, windowOwnerPID: pid_t? = nil) -> SnapshotResult {
        // .optionOnScreenOnly when restricting to current Space — macOS only
        // returns windows it considers on-screen, which excludes other Spaces.
        // .optionAll lets windows from other Spaces through.
        let windowScope = WindowFilterState.scope
        let listOptions: CGWindowListOption = windowScope == .currentSpace
            ? [.optionOnScreenOnly, .excludeDesktopElements]
            : [.optionAll, .excludeDesktopElements]
        guard let rawPrimaryList = CGWindowListCopyWindowInfo(
            listOptions,
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return SnapshotResult(visible: [], minimized: [])
        }
        let primaryRawList = rawPrimaryList.filter {
            windowOwnerPID == nil || ($0[kCGWindowOwnerPID as String] as? Int32) == windowOwnerPID
        }
        var siblingSources: (WindowSharingStateIndex, [RememberedConcreteWindow], Set<pid_t>)?
        var rawList = primaryRawList
        if windowScope == .currentSpace,
           let allWindows = CGWindowListCopyWindowInfo(
               [.optionAll, .excludeDesktopElements],
               kCGNullWindowID
           ) as? [[String: Any]] {
            if windowOwnerPID == nil {
                let known = rememberedWindows
                if !known.isEmpty {
                    let ids = Set(known.map(\.windowID))
                    let index = WindowSharingStateIndex(rawList: allWindows.filter {
                        guard let id = $0[kCGWindowNumber as String] as? UInt32 else { return false }
                        return ids.contains(id)
                    })
                    let hosts = Set(known.compactMap { window in
                        index.hasSafeRetainedOffscreenWindow(
                            windowID: window.windowID, ownerPID: window.windowProcessIdentifier
                        ) ? window.hostProcessIdentifier : nil
                    })
                    offscreenHosts.value = hosts
                    siblingSources = (index, known, hosts)
                } else {
                    offscreenHosts.value = []
                }
            }
            var includedWindowIDs = Set(primaryRawList.compactMap {
                $0[kCGWindowNumber as String] as? UInt32
            })
            for entry in allWindows {
                guard windowOwnerPID == nil || (entry[kCGWindowOwnerPID as String] as? Int32) == windowOwnerPID else { continue }
                guard let windowID = entry[kCGWindowNumber as String] as? UInt32,
                      !includedWindowIDs.contains(windowID),
                      let layer = entry[kCGWindowLayer as String] as? Int else {
                    continue
                }
                let title = entry[kCGWindowName as String] as? String ?? ""
                guard WindowLayerEligibilityPolicy.requiresFloatingAXMatch(layer: layer),
                      WindowLayerEligibilityPolicy.canConsider(layer: layer, title: title) else {
                    continue
                }
                rawList.append(entry)
                includedWindowIDs.insert(windowID)
            }
        }

        let frontmostPID = windowOwnerPID ?? NSWorkspace.shared.frontmostApplication?.processIdentifier
        let runningApplicationSnapshot = Self.runningApplicationSnapshot()
        let runningApplications = runningApplicationSnapshot.applications
        let runningApplicationsByPID = runningApplicationSnapshot.applicationsByProcessIdentifier
        let runningApplicationDescriptors = runningApplications.map(Self.applicationDescriptor)
        var applicationResolutionsByPID: [pid_t: WindowApplicationResolution] = [:]
        var rejectedApplicationPIDs = Set<pid_t>()
        var visibleWindowIDs = Set<CGWindowID>()
        var floatingWindowIDs = Set<CGWindowID>()
        var standardWindowIDs = Set<CGWindowID>()

        func applicationResolution(for ownerPID: pid_t) -> WindowApplicationResolution? {
            if let cached = applicationResolutionsByPID[ownerPID] { return cached }
            if rejectedApplicationPIDs.contains(ownerPID) { return nil }
            guard let windowApplication = runningApplicationsByPID[ownerPID]
                    ?? NSRunningApplication(processIdentifier: ownerPID),
                  let resolution = resolveWindowApplication(
                      windowApplication,
                      runningApplicationsByPID: runningApplicationsByPID,
                      runningApplicationDescriptors: runningApplicationDescriptors
                  ) else {
                rejectedApplicationPIDs.insert(ownerPID)
                return nil
            }
            applicationResolutionsByPID[ownerPID] = resolution
            return resolution
        }

        let currentSpaceVisibleHostPIDs: Set<pid_t> = windowScope == .currentSpace
            ? Set(primaryRawList.compactMap { entry -> pid_t? in
                guard let ownerPID = entry[kCGWindowOwnerPID as String] as? Int32,
                      let appName = entry[kCGWindowOwnerName as String] as? String,
                      appName != "Window Server",
                      let layer = entry[kCGWindowLayer as String] as? Int,
                      WindowLayerEligibilityPolicy.canConsider(layer: layer, title: ""),
                      entry[kCGWindowIsOnscreen as String] as? Bool == true else {
                    return nil
                }
                let alpha = entry[kCGWindowAlpha as String] as? Double ?? 1
                guard alpha > 0 else { return nil }
                let bounds = (entry[kCGWindowBounds as String] as? NSDictionary)
                    .flatMap(CGRect.init(dictionaryRepresentation:)) ?? .zero
                guard bounds.width >= 120, bounds.height >= 80,
                      let resolution = applicationResolution(for: ownerPID) else {
                    return nil
                }
                return resolution.hostProcessIdentifier
            })
            : []

        let visibleItems = rawList.compactMap { entry -> WindowItem? in
            guard let windowID = entry[kCGWindowNumber as String] as? UInt32,
                  let ownerPID = entry[kCGWindowOwnerPID as String] as? Int32,
                  let appName = entry[kCGWindowOwnerName as String] as? String,
                  let layer = entry[kCGWindowLayer as String] as? Int else {
                return nil
            }
            let title = entry[kCGWindowName as String] as? String ?? ""
            guard WindowLayerEligibilityPolicy.canConsider(layer: layer, title: title) else {
                return nil
            }

            if appName == "Window Server" {
                return nil
            }

            let alpha = entry[kCGWindowAlpha as String] as? Double ?? 1
            guard alpha > 0 else {
                return nil
            }

            let bounds = (entry[kCGWindowBounds as String] as? NSDictionary)
                .flatMap(CGRect.init(dictionaryRepresentation:)) ?? .zero
            guard bounds.width >= 120, bounds.height >= 80 else {
                return nil
            }

            guard let applicationResolution = applicationResolution(for: ownerPID) else {
                return nil
            }
            if windowScope == .currentSpace {
                let isOnScreen = entry[kCGWindowIsOnscreen as String] as? Bool ?? false
                guard WindowLayerEligibilityPolicy.canIncludeInCurrentSpace(
                    layer: layer,
                    isOnScreen: isOnScreen,
                    hostHasOnScreenWindow: currentSpaceVisibleHostPIDs.contains(
                        applicationResolution.hostProcessIdentifier
                    )
                ) else {
                    return nil
                }
            }
            if windowScope == .currentApp,
               applicationResolution.hostProcessIdentifier != frontmostPID,
               applicationResolution.windowProcessIdentifier != frontmostPID {
                return nil
            }
            let sharingState = entry[kCGWindowSharingState as String] as? Int ?? 0

            guard shouldIncludeWindow(
                appName: applicationResolution.appName,
                applicationResolution: applicationResolution,
                title: title,
                sharingState: sharingState,
                layer: layer
            ) else {
                return nil
            }
            let protectedOutlook = WindowSharingPolicy.isProtectedOutlook(
                bundleIdentifier: applicationResolution.hostApplication.bundleIdentifier,
                sharingState: sharingState
            )
            if WindowLayerEligibilityPolicy.requiresFloatingAXMatch(layer: layer) {
                floatingWindowIDs.insert(windowID)
            }
            if protectedOutlook || WindowLayerEligibilityPolicy.requiresStandardAXMatch(layer: layer) {
                // A capture-protected Outlook row is admitted only after a fresh,
                // unambiguous AXStandardWindow match in the existing bounded scan.
                standardWindowIDs.insert(windowID)
            }
            visibleWindowIDs.insert(windowID)

            return WindowItem(
                windowID: windowID,
                pid: applicationResolution.hostProcessIdentifier,
                appName: applicationResolution.appName,
                title: title,
                bounds: bounds,
                isFrontmostApp: applicationResolution.hostProcessIdentifier == frontmostPID
                    || applicationResolution.windowProcessIdentifier == frontmostPID,
                isMinimized: false,
                canCapturePreview: sharingState != 0,
                isTitleRedacted: protectedOutlook,
                preview: nil,
                icon: IconNaming.named(
                    applicationResolution.hostApplication.icon,
                    bundleIdentifier: applicationResolution.hostApplication.bundleIdentifier,
                    appName: applicationResolution.appName
                ),
                bundleIdentifier: applicationResolution.hostApplication.bundleIdentifier,
                windowOwnerPID: applicationResolution.windowOwnerPID
            )
        }

        let filteredVisibleItems = filterAuxiliaryWindowSurfaces(
            HostedWindowSurfacePolicy.filteringMirroredHostedSurfaces(visibleItems),
            requiredFloatingWindowIDs: floatingWindowIDs,
            requiredStandardWindowIDs: standardWindowIDs,
            updateValidationCache: windowOwnerPID == nil
        )
        if windowOwnerPID == nil {
            rememberConcreteWindows(
                filteredVisibleItems,
                runningApplicationsByPID: runningApplicationsByPID
            )
        }
        let applicationFallbacks = windowOwnerPID == nil ? applicationFallbackItems(
            representedApplicationPIDs: Set(filteredVisibleItems.map(\.pid)),
            runningApplications: runningApplications,
            frontmostPID: frontmostPID,
            scope: windowScope,
            hiddenAppTokens: HiddenAppFilterState.normalizedTokens
        ) : []
        let minimizedSnapshot = includeMinimized
            ? minimizedItems(
                excluding: visibleWindowIDs,
                frontmostPID: frontmostPID,
                sharingStateIndex: WindowSharingStateIndex(rawList: rawList),
                scope: windowScope,
                hiddenAppTokens: HiddenAppFilterState.normalizedTokens,
                cancellation: CooperativeCancellationToken()
            )
            : MinimizedWindowSnapshot(items: [], isComplete: true)
        let minimized = minimizedSnapshot.items
        let minimizedApplicationPIDs = Set(minimized.map(\.pid))
        let visibleAndApplicationFallbacks = (filteredVisibleItems + applicationFallbacks)
            .filter { item in
                !item.isApplicationFallback || !minimizedApplicationPIDs.contains(item.pid)
            }
        PerformanceDiagnostics.record(
            "window_snapshot",
            fields: [
                "application_fallbacks": .int(applicationFallbacks.count),
                "concrete_visible": .int(filteredVisibleItems.count),
                "protected_outlook": .int(filteredVisibleItems.filter {
                    $0.bundleIdentifier == "com.microsoft.Outlook" && !$0.canCapturePreview
                }.count),
                "minimized": .int(minimized.count),
                "scope": .string(windowScope.rawValue),
                "focus_only": .bool(windowOwnerPID != nil)
            ]
        )
        var focusedWindow: WindowItem?
        let normalized = normalizeFrontmostWindowOrder(
            visibleAndApplicationFallbacks, frontmostPID: windowOwnerPID == nil ? frontmostPID : nil,
            focusedWindow: &focusedWindow
        )
        // Add siblings only after resolving current-Space focus. They never
        // participate in auxiliary-window filtering or frontmost inference.
        var result = normalized
        if let (index, known, hosts) = siblingSources,
           filteredVisibleItems.contains(where: { hosts.contains($0.pid) }),
           AXIsProcessTrusted(), let spaces = WindowSpaces() {
            let siblings = index.offSpaceSiblings(visible: filteredVisibleItems, remembered: known,
                isOnOtherDesktop: spaces.containsOnlyInactiveDesktops)
            let excluded = Set(minimized.map(\.id))
            result += siblings.filter { !excluded.contains($0.id) }
        }
        return SnapshotResult(visible: result, minimized: minimized, focusedWindow: focusedWindow)
    }

    private func filterAuxiliaryWindowSurfaces(
        _ items: [WindowItem],
        requiredFloatingWindowIDs: Set<CGWindowID>,
        requiredStandardWindowIDs: Set<CGWindowID>,
        updateValidationCache: Bool = true
    ) -> [WindowItem] {
        let requiredIDs = requiredFloatingWindowIDs.union(requiredStandardWindowIDs).intersection(items.map(\.id))
        guard AXIsProcessTrusted() else {
            return items.filter { !requiredIDs.contains($0.id) }
        }
        guard items.count > 1 || !requiredIDs.isEmpty else { return items }

        let itemsByPID = Dictionary(grouping: items, by: \.windowProcessIdentifier)
        let liveWindowPIDs = Set(itemsByPID.keys)
        let frontmostWindowPIDs = Set(items.filter(\.isFrontmostApp).map(\.windowProcessIdentifier))
        if updateValidationCache {
            validatedFloatingWindowSignatures.withValue { signaturesByPID in
                signaturesByPID = signaturesByPID.filter { liveWindowPIDs.contains($0.key) }
                for pid in frontmostWindowPIDs {
                    signaturesByPID.removeValue(forKey: pid)
                }
            }
        }
        let rememberedSignaturesByPID = validatedFloatingWindowSignatures.value
        var orderedPIDs: [pid_t] = []
        var seenPIDs = Set<pid_t>()
        for item in items where seenPIDs.insert(item.windowProcessIdentifier).inserted {
            guard let siblings = itemsByPID[item.windowProcessIdentifier],
                  AXWindowEligibilityPolicy.requiresValidation(
                      siblings,
                      requiredFloatingWindowIDs: requiredFloatingWindowIDs,
                      requiredStandardWindowIDs: requiredStandardWindowIDs
                  ) else {
                continue
            }
            orderedPIDs.append(item.windowProcessIdentifier)
        }
        guard !orderedPIDs.isEmpty else { return items }

        let startedAt = ProcessInfo.processInfo.systemUptime
        var budget = AXScanBudget(
            maximumApplications: Self.maximumAuxiliaryValidationApplications,
            maximumWindows: Self.maximumAuxiliaryValidationWindows,
            maximumElapsedSeconds: Self.maximumAuxiliaryValidationSeconds,
            startedAt: startedAt
        )
        var allowedWindowIDsByPID: [pid_t: Set<CGWindowID>] = [:]
        var validatedApplications = 0
        var fallbackApplications = 0

        for pid in orderedPIDs {
            guard budget.beginApplication(now: ProcessInfo.processInfo.systemUptime) else { break }
            guard let siblings = itemsByPID[pid] else { continue }
            let isFrontmostApplication = siblings.contains { $0.isFrontmostApp }
            let rememberedSignatures = rememberedSignaturesByPID[pid] ?? []
            let trustedFloatingWindowIDs: Set<CGWindowID> = isFrontmostApplication
                ? []
                : Set(siblings.compactMap { item in
                    guard requiredFloatingWindowIDs.contains(item.id),
                          rememberedSignatures.contains(ValidatedFloatingWindowSignature(item)) else {
                        return nil
                    }
                    return item.id
                })
            let candidates = topLevelAXWindowCandidates(pid: pid, budget: &budget)
            if candidates == nil {
                fallbackApplications += 1
            }
            let filtered = AXWindowEligibilityPolicy.filteredItems(
                siblings,
                candidates: candidates,
                requiredFloatingWindowIDs: requiredFloatingWindowIDs,
                trustedFloatingWindowIDs: trustedFloatingWindowIDs,
                requiredStandardWindowIDs: requiredStandardWindowIDs
            )
            if updateValidationCache, isFrontmostApplication {
                let validatedSignatures = Set(filtered.compactMap { item in
                    requiredFloatingWindowIDs.contains(item.id)
                        ? ValidatedFloatingWindowSignature(item)
                        : nil
                })
                if !validatedSignatures.isEmpty {
                    validatedFloatingWindowSignatures.withValue {
                        $0[pid] = validatedSignatures
                    }
                }
            }
            allowedWindowIDsByPID[pid] = Set(filtered.map(\.id))
            if candidates != nil {
                validatedApplications += 1
            }
        }

        let filteredItems = items.filter { item in
            if requiredIDs.contains(item.id) {
                return allowedWindowIDsByPID[item.windowProcessIdentifier]?.contains(item.id) == true
            }
            return allowedWindowIDsByPID[item.windowProcessIdentifier]?.contains(item.id) ?? true
        }
        PerformanceDiagnostics.record(
            "window_ax_eligibility",
            fields: [
                "budget_exhausted": .bool(budget.isExhausted),
                "candidate_apps": .int(orderedPIDs.count),
                "fallback_apps": .int(fallbackApplications),
                "filtered_windows": .int(items.count - filteredItems.count),
                "milliseconds": .double(
                    (ProcessInfo.processInfo.systemUptime - startedAt) * 1000
                ),
                "validated_apps": .int(validatedApplications)
            ]
        )
        return filteredItems
    }

    private func topLevelAXWindowCandidates(
        pid: pid_t,
        budget: inout AXScanBudget
    ) -> [AXTopLevelWindowCandidate]? {
        let appElement = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(appElement, Self.auxiliaryWindowAXTimeoutSeconds)
        guard let windows = axWindows(for: appElement),
              windows.count <= Self.maximumAuxiliaryWindowsPerApplication else {
            return nil
        }

        var candidates: [AXTopLevelWindowCandidate] = []
        candidates.reserveCapacity(windows.count)
        for window in windows {
            guard budget.beginWindow(now: ProcessInfo.processInfo.systemUptime) else { return nil }
            _ = AXUIElementSetMessagingTimeout(window, Self.auxiliaryWindowAXTimeoutSeconds)
            guard let candidate = topLevelAXWindowCandidate(window) else { return nil }
            AXWindowIdentity.remember(window)
            candidates.append(candidate)
        }
        return candidates
    }

    private func topLevelAXWindowCandidate(_ window: AXUIElement) -> AXTopLevelWindowCandidate? {
        let attributes = [
            kAXTitleAttribute,
            kAXPositionAttribute,
            kAXSizeAttribute,
            kAXSubroleAttribute
        ] as CFArray
        var rawValues: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(
            window,
            attributes,
            [],
            &rawValues
        ) == .success,
              let rawValues,
              CFArrayGetCount(rawValues) == 4 else {
            return nil
        }

        let values = rawValues as NSArray
        let title = values[0] as? String
        let positionValue = values[1] as CFTypeRef
        let sizeValue = values[2] as CFTypeRef
        let subrole = values[3] as? String
        guard CFGetTypeID(positionValue) == AXValueGetTypeID(),
              CFGetTypeID(sizeValue) == AXValueGetTypeID() else {
            return nil
        }

        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &point),
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &size) else {
            return nil
        }
        return AXTopLevelWindowCandidate(
            title: title,
            frame: CGRect(origin: point, size: size),
            isSwitcherWindow: subrole != (kAXSystemDialogSubrole as String),
            isFloatingWindow: subrole == (kAXFloatingWindowSubrole as String),
            isStandardWindow: subrole == (kAXStandardWindowSubrole as String)
        )
    }

    /// CGWindowList z-order lags briefly after an activation: the frontmost
    /// app's previously-front sibling can still be listed first, and
    /// `orderedForDisplay` anchors slot 0 on the first same-pid row. When the
    /// frontmost app has several visible windows, resolve its AX-focused
    /// window and move it ahead of its logical app siblings so slot 0 is the
    /// window that actually has focus. Hosted helper windows keep their helper
    /// PID for AX while `WindowItem.pid` identifies the regular app.
    private func normalizeFrontmostWindowOrder(
        _ items: [WindowItem], frontmostPID: pid_t?, focusedWindow: inout WindowItem?
    ) -> [WindowItem] {
        focusedWindow = nil
        guard let frontmostPID, let frontmostItem = items.first(where: { $0.isFrontmostApp }) else {
            PerformanceDiagnostics.record("frontmost_focus_normalize", fields: [
                "outcome": .string("skipped-no-frontmost"), "snapshot_count": .int(items.count)
            ])
            return items
        }
        let windowPID = frontmostItem.windowProcessIdentifier
        let siblingCount = items.reduce(0) {
            $0 + ($1.windowProcessIdentifier == windowPID ? 1 : 0)
        }
        guard siblingCount > 1 else {
            PerformanceDiagnostics.record("frontmost_focus_normalize", fields: [
                "outcome": .string("skipped-single-window"),
                "pid": .int(Int(frontmostPID)),
                "chosen_window_id": .int(Int(frontmostItem.id)),
                "sibling_count": .int(siblingCount)
            ])
            return items
        }

        let axStart = Date()
        let focusInfo = focusedAXWindowInfo(pid: windowPID)
        let axMs = Date().timeIntervalSince(axStart) * 1000
        let focused = focusInfo.flatMap {
            Self.focusedWindowMatch(
                in: items,
                pid: windowPID,
                focusedTitle: $0.title,
                focusedFrame: $0.frame
            )
        }
        focusedWindow = focused
        let normalized = focused.map {
            Self.promotingWindow($0.id, in: items, beforeSiblingsOf: frontmostItem.pid)
        } ?? items
        PerformanceDiagnostics.record(
            "frontmost_focus_normalize",
            fields: [
                "ax_ms": .double(axMs),
                "ax_resolved": .bool(focusInfo != nil),
                "matched": .bool(focused != nil),
                "outcome": .string(focused != nil ? "matched" : (focusInfo == nil ? "ax-unresolved" : "no-unambiguous-match")),
                "previous_window_id": .int(Int(frontmostItem.id)),
                "matched_window_id": .int(Int(focused?.id ?? 0)),
                "chosen_window_id": .int(Int(normalized.first(where: { $0.isFrontmostApp })?.id ?? 0)),
                "moved": .bool(normalized.map(\.id) != items.map(\.id)),
                "pid": .int(Int(frontmostPID)),
                "sibling_count": .int(siblingCount)
            ]
        )
        return normalized
    }

    /// Matches the AX-focused window info against `items` (same window-owner
    /// pid, visible
    /// only). Exact title match first; frame proximity disambiguates
    /// same-titled siblings. Returns nil when ambiguous — a wrong guess here
    /// would bake the wrong "active window" into MRU state.
    static func focusedWindowMatch(
        in items: [WindowItem],
        pid: pid_t,
        focusedTitle: String?,
        focusedFrame: CGRect?
    ) -> WindowItem? {
        let siblings = items.filter {
            $0.windowProcessIdentifier == pid && !$0.isMinimized && !$0.isOffSpaceSibling
        }
        guard !siblings.isEmpty else { return nil }

        var candidates = siblings
        if let focusedTitle, !focusedTitle.isEmpty {
            let titleMatches = siblings.filter { $0.title == focusedTitle }
            if titleMatches.count == 1 { return titleMatches[0] }
            if !titleMatches.isEmpty { candidates = titleMatches }
        }
        guard let focusedFrame else { return nil }
        let frameMatches = candidates.filter {
            WindowActivator.framesAreClose($0.bounds, focusedFrame)
        }
        return frameMatches.count == 1 ? frameMatches[0] : nil
    }

    /// Moves `windowID` in front of the first window owned by `pid`, keeping
    /// every other position stable. No-op when it already leads its app group
    /// or is absent.
    static func promotingWindow(
        _ windowID: CGWindowID,
        in items: [WindowItem],
        beforeSiblingsOf pid: pid_t
    ) -> [WindowItem] {
        guard let currentIndex = items.firstIndex(where: { $0.id == windowID }),
              let firstSiblingIndex = items.firstIndex(where: { $0.pid == pid }),
              currentIndex != firstSiblingIndex else {
            return items
        }
        var reordered = items
        let item = reordered.remove(at: currentIndex)
        reordered.insert(item, at: firstSiblingIndex)
        return reordered
    }

    /// Resolves the app's AX-focused window and returns the matching item
    /// from a fresh visible snapshot. Used to upgrade an identity-only
    /// activation rank to a concrete per-window rank.
    func focusedWindowItem(pid: pid_t) -> WindowItem? {
        PerformanceDiagnostics.$correlationID.withValue(PerformanceDiagnostics.correlationID ?? UUID().uuidString) {
            resolveFocusedWindowItem(pid: pid)
        }
    }

    /// The observer retained this exact AX window before deactivation. Never
    /// re-read AXFocusedWindow here: Outlook may already report its main window.
    func observedWindowItem(pid: pid_t, window: AXUIElement) -> WindowItem? {
        let start = ProcessInfo.processInfo.systemUptime
        var outcome = "invalid-role-or-system-dialog"
        var windowPID: pid_t = 0
        var ownerError = AXError.success
        var candidateCount = 0
        var matchedID: CGWindowID = 0
        var titleAvailable = false
        var frameAvailable = false
        defer {
            PerformanceDiagnostics.record("observed_window_resolution", fields: [
                "pid": .int(Int(pid)), "window_pid": .int(Int(windowPID)),
                "outcome": .string(outcome), "owner_error": .int(Int(ownerError.rawValue)),
                "candidate_count": .int(candidateCount), "window_id": .int(Int(matchedID)),
                "title_available": .bool(titleAvailable), "frame_available": .bool(frameAvailable),
                "milliseconds": .double((ProcessInfo.processInfo.systemUptime - start) * 1_000)
            ])
        }
        AXUIElementSetMessagingTimeout(window, 0.05)
        guard axString(kAXRoleAttribute, on: window) == kAXWindowRole,
              axString(kAXSubroleAttribute, on: window) != kAXSystemDialogSubrole else { return nil }
        ownerError = AXUIElementGetPid(window, &windowPID)
        guard ownerError == .success else { outcome = "owner-unresolved"; return nil }
        AXWindowIdentity.remember(window)
        let title = axString(kAXTitleAttribute, on: window)
        let frame = axFrame(on: window)
        titleAvailable = title != nil
        frameAvailable = frame != nil
        return PerformanceDiagnostics.$context.withValue("foreground-window-focus") {
            let candidates = snapshotInternal(includeMinimized: false, windowOwnerPID: windowPID).visible
            candidateCount = candidates.count
            let match = Self.observedWindowMatch(
                in: candidates,
                logicalPID: pid, windowPID: windowPID, focusedTitle: title, focusedFrame: frame
            )
            outcome = match != nil ? "matched" : (candidates.isEmpty ? "no-visible-candidates" : "no-unambiguous-match")
            matchedID = match?.id ?? 0
            return match
        }
    }

    static func observedWindowMatch(
        in items: [WindowItem], logicalPID: pid_t, windowPID: pid_t,
        focusedTitle: String?, focusedFrame: CGRect?
    ) -> WindowItem? {
        guard let item = focusedWindowMatch(
            in: items, pid: windowPID, focusedTitle: focusedTitle, focusedFrame: focusedFrame
        ), item.pid == logicalPID else { return nil }
        return item
    }

    private func resolveFocusedWindowItem(pid: pid_t) -> WindowItem? {
        let items = snapshotVisibleOnly()
        var seenWindowPIDs = Set<pid_t>()
        for item in items where item.pid == pid {
            let windowPID = item.windowProcessIdentifier
            guard seenWindowPIDs.insert(windowPID).inserted else { continue }
            let info = focusedAXWindowInfo(pid: windowPID)
            let match = info.flatMap {
                Self.focusedWindowMatch(
                      in: items,
                      pid: windowPID,
                      focusedTitle: $0.title,
                      focusedFrame: $0.frame
                )
            }
            PerformanceDiagnostics.record("focused_window_probe", fields: [
                "pid": .int(Int(pid)), "window_pid": .int(Int(windowPID)),
                "ax_resolved": .bool(info != nil), "matched": .bool(match != nil),
                "matched_window_id": .int(Int(match?.id ?? 0)),
                "outcome": .string(match != nil ? "matched" : (info == nil ? "ax-unresolved" : "no-unambiguous-match"))
            ])
            guard let match else { continue }
            return match
        }
        if seenWindowPIDs.isEmpty {
            PerformanceDiagnostics.record("focused_window_probe", fields: [
                "pid": .int(Int(pid)), "outcome": .string("no-visible-candidates")
            ])
        }
        return nil
    }

    /// Reads the focused window's title and frame via AX. Bounded by the same
    /// 0.25 s messaging timeout as the minimized walk so a hung app cannot
    /// stall the snapshot path.
    private func focusedAXWindowInfo(pid: pid_t) -> (title: String?, frame: CGRect?)? {
        let axTimeoutSeconds: Float = 0.25
        let appElement = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(appElement, axTimeoutSeconds)
        var rawValue: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &rawValue)
        let outcome = error != .success ? "ax-error" : (rawValue == nil ? "missing-value" :
            (CFGetTypeID(rawValue!) != AXUIElementGetTypeID() ? "unexpected-value-type" : "resolved"))
        PerformanceDiagnostics.record("focused_ax_read", fields: [
            "pid": .int(Int(pid)), "ax_error": .int(Int(error.rawValue)), "outcome": .string(outcome)
        ])
        guard error == .success, let rawValue,
              CFGetTypeID(rawValue) == AXUIElementGetTypeID() else {
            return nil
        }
        let window = rawValue as! AXUIElement
        _ = AXUIElementSetMessagingTimeout(window, axTimeoutSeconds)
        AXWindowIdentity.remember(window)
        return (axString(kAXTitleAttribute, on: window), axFrame(on: window))
    }

    func captureRetainedPreviews(owners: [CGWindowID: pid_t]) async -> [CGWindowID: NSImage] {
        guard !owners.isEmpty else { return [:] }
        return await captureBatch(for: owners.keys.sorted(), maxCount: nil,
            maxConcurrentCaptures: min(4, owners.count), allowedOffscreenWindowIDs: Set(owners.keys),
            retainedOwners: owners)
    }

    func capturePreviews(
        for windowIDs: [CGWindowID], maxCount: Int?, maxConcurrentCaptures: Int,
        allowedOffscreenWindowIDs: Set<CGWindowID>
    ) async -> [CGWindowID: NSImage] {
        await captureBatch(for: windowIDs, maxCount: maxCount, maxConcurrentCaptures: maxConcurrentCaptures,
                           allowedOffscreenWindowIDs: allowedOffscreenWindowIDs, retainedOwners: [:])
    }

    private func captureBatch(
        for windowIDs: [CGWindowID],
        maxCount: Int?,
        maxConcurrentCaptures: Int,
        allowedOffscreenWindowIDs: Set<CGWindowID>,
        retainedOwners: [CGWindowID: pid_t]
    ) async -> [CGWindowID: NSImage] {
        guard !Task.isCancelled else { return [:] }
        // Single preflight syscall instead of currentState() which does three.
        guard previewCapturePermission() else {
            PerformanceDiagnostics.record(
                "capture_previews",
                fields: [
                    "captured": .int(0),
                    "allowed_offscreen": .int(allowedOffscreenWindowIDs.count),
                    "max_concurrent": .int(maxConcurrentCaptures),
                    "requested": .int(maxCount.map { min(windowIDs.count, $0) } ?? windowIDs.count),
                    "screen_recording": .bool(false)
                ]
            )
            return [:]
        }

        // Refresh inline when the cache is missing OR stale: stale SCWindow refs
        // lose their warm capture-pipeline link, and proceeding with them costs
        // ~300 ms timeout + retry per window. The inline refresh is ~30–80 ms.
        let contentWindows = await previewContentWindows()
        // A failed refresh after Space/sleep invalidation leaves no SC content.
        // Keep the existing CG fallback reachable for those real window IDs;
        // permission, capture permits and before/after stability still apply.
        guard !Task.isCancelled else { return [:] }
        let windowsByID = Dictionary((contentWindows ?? []).map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
        // Cached frames move between displays and Spaces. Size both capture
        // backends for the densest attached display, once per batch.
        let (tileWidth, displayScale) = await MainActor.run {
            (SwitchBladeSettings.shared.tileMinWidth, NSScreen.screens.map(\.backingScaleFactor).max() ?? 1)
        }
        let captureTimeoutMs = 300
        let fallbackTimeoutMs = 300
        let candidates = maxCount.map { Array(windowIDs.prefix($0)) } ?? windowIDs
        let requestedIDSet = Set(candidates)
        let requestedOffscreenWindowIDs = allowedOffscreenWindowIDs.intersection(requestedIDSet)
        let captureScope = WindowFilterState.scope
        let captureStatesBefore = self.previewWindowStates(
            for: requestedIDSet,
            allowedMissingOnScreenWindowIDs: requestedOffscreenWindowIDs
        )
        let captureSizes = captureStatesBefore.mapValues {
            PreviewScalingPolicy.captureLongEdge(windowBounds: $0.bounds, tileWidth: tileWidth, displayScale: displayScale)
        }
        // Recheck after the asynchronous content refresh, before either capture
        // backend runs. The normal stability check verifies the same owner after capture.
        let requestedIDs = candidates.filter { id in
            guard let owner = retainedOwners[id] else { return true }
            guard !SyntheticWindowID.isSynthetic(id), !SyntheticApplicationID.isSynthetic(id),
                  let state = captureStatesBefore[id], state.ownerPID == owner,
                  !state.isOnScreen, state.sharingState != 0, state.alpha > 0,
                  state.bounds.width >= 120, state.bounds.height >= 80 else { return false }
            if let window = windowsByID[id] { return window.owningApplication?.processID == owner }
            return true
        }
        let captureTargets = requestedIDs.compactMap { windowID -> (CGWindowID, SCWindow)? in
            guard let window = windowsByID[windowID] else { return nil }
            return (windowID, window)
        }
        let captureTargetIDs = Set(captureTargets.map { $0.0 })
        // Windows known to the switcher (from CGWindowList) but absent from
        // SCShareableContent. SCKit silently drops these — they get no capture
        // attempt at all. CGWindowList fallback runs for them after the SCKit pass.
        let scMissingIDs = requestedIDs.filter {
            !captureTargetIDs.contains($0) && !SyntheticWindowID.isSynthetic($0)
        }
        if !scMissingIDs.isEmpty {
            Logger.capture.notice(
                "capturePreviews: \(scMissingIDs.count, privacy: .public) windows absent from SCShareableContent — CGWindowList fallback queued"
            )
        }
        guard !captureTargets.isEmpty || !scMissingIDs.isEmpty else {
            Logger.capture.notice("capturePreviews: no matching SCWindows for \(windowIDs.count, privacy: .public) requested IDs")
            return [:]
        }
        let captureStart = Date()
        let permitPool = capturePermitPool

        return await withTaskGroup(of: WindowCaptureOutcome.self) { group in
            let logWindowOutcomes = PerformanceLoggingState.mode == .debug
            var windowOutcomes: [String] = []
            var nextIndex = 0
            var firstAttemptTimeouts = 0
            var firstAttemptFailures = 0
            var firstAttemptResourceLimits = 0
            var secondAttemptTimeouts = 0
            var secondAttemptFailures = 0
            var secondAttemptResourceLimits = 0
            var fallbackSuccesses = 0
            var fallbackTimeouts = 0
            var fallbackFailures = 0
            var fallbackResourceLimits = 0

            func enqueueNextCapture() -> Bool {
                guard !Task.isCancelled, nextIndex < captureTargets.count else { return false }
                let (windowID, window) = captureTargets[nextIndex]
                nextIndex += 1
                let maxDim = captureSizes[windowID] ?? 320
                nonisolated(unsafe) let capturedWindow = window
                group.addTask {
                    await Self.captureWithRecovery(
                        windowID: windowID,
                        primary: {
                            await SCContentCache.captureWithSoftTimeout(
                                window: capturedWindow, maxDim: maxDim,
                                timeoutMs: captureTimeoutMs, permitPool: permitPool)
                        },
                        fallback: {
                            await self.previewFallback(windowID: windowID, maxDim: maxDim,
                                timeoutMs: fallbackTimeoutMs, permitPool: Self.processFallbackPermitPool)
                        }
                    )
                }

                return true
            }

            let initialCaptureCount = min(max(1, maxConcurrentCaptures), captureTargets.count)
            for _ in 0 ..< initialCaptureCount {
                _ = enqueueNextCapture()
            }

            var result: [CGWindowID: NSImage] = [:]
            for await captureResult in group {
                if logWindowOutcomes, captureResult.rejectedBlackPrimary {
                    windowOutcomes.append("id=\(captureResult.windowID),outcome=primary-uniformly-black")
                }
                switch captureResult.firstAttempt {
                case .success:
                    break
                case .failed:
                    firstAttemptFailures += 1
                    if logWindowOutcomes { windowOutcomes.append("id=\(captureResult.windowID),outcome=primary-failed") }
                case .timedOut:
                    firstAttemptTimeouts += 1
                    if logWindowOutcomes { windowOutcomes.append("id=\(captureResult.windowID),outcome=primary-timeout") }
                case .resourceLimited:
                    firstAttemptResourceLimits += 1
                    if logWindowOutcomes { windowOutcomes.append("id=\(captureResult.windowID),outcome=primary-resource-limit") }
                }

                if let secondAttempt = captureResult.secondAttempt {
                    switch secondAttempt {
                    case .success:
                        break
                    case .failed:
                        secondAttemptFailures += 1
                    case .timedOut:
                        secondAttemptTimeouts += 1
                    case .resourceLimited:
                        secondAttemptResourceLimits += 1
                    }
                }

                if let fallbackAttempt = captureResult.fallbackAttempt {
                    switch fallbackAttempt {
                    case .success:
                        fallbackSuccesses += 1
                    case .failed:
                        fallbackFailures += 1
                    case .timedOut:
                        fallbackTimeouts += 1
                    case .resourceLimited:
                        fallbackResourceLimits += 1
                    }
                }

                if let image = captureResult.image {
                    result[captureResult.windowID] = image
                }
                _ = enqueueNextCapture()
            }

            if !Task.isCancelled, !scMissingIDs.isEmpty {
                await withTaskGroup(of: (CGWindowID, FallbackAttemptResult).self) { fallbackGroup in
                    for windowID in scMissingIDs {
                        let wid = windowID
                        fallbackGroup.addTask {
                            let fallback = await self.previewFallback(
                                windowID: wid,
                                maxDim: captureSizes[wid] ?? 320,
                                timeoutMs: fallbackTimeoutMs,
                                permitPool: Self.processFallbackPermitPool
                            )
                            return (wid, fallback)
                        }
                    }
                    for await (windowID, fallback) in fallbackGroup {
                        switch fallback {
                        case .success(let image):
                            fallbackSuccesses += 1
                            Logger.capture.notice(
                                "CGWindowList fallback used for windowID=\(windowID, privacy: .public) — not in SCShareableContent"
                            )
                            result[windowID] = image
                        case .failed:
                            fallbackFailures += 1
                        case .timedOut:
                            fallbackTimeouts += 1
                        case .resourceLimited:
                            fallbackResourceLimits += 1
                        }
                    }
                }
            }
            let captureStatesAfter = self.previewWindowStates(
                for: Set(result.keys),
                allowedMissingOnScreenWindowIDs: requestedOffscreenWindowIDs
            )
            let acceptedWindowIDs = PreviewCaptureStabilityPolicy.acceptedWindowIDs(
                capturedWindowIDs: Set(result.keys),
                before: captureStatesBefore,
                after: captureStatesAfter,
                scope: captureScope,
                allowedOffscreenWindowIDs: requestedOffscreenWindowIDs
            )
            let transitionRejected = result.count - acceptedWindowIDs.count
            if logWindowOutcomes {
                windowOutcomes += scMissingIDs.map { "id=\($0),outcome=missing-from-screen-capture" }
                windowOutcomes += requestedIDs.compactMap { id in
                    if acceptedWindowIDs.contains(id) { return nil }
                    return "id=\(id),outcome=\(result[id] == nil ? "no-frame" : "transition-rejected")"
                }
                if !windowOutcomes.isEmpty {
                    PerformanceDiagnostics.recordRows("preview_window_capture", fields: [:], rows: windowOutcomes)
                }
            }
            if transitionRejected > 0 {
                result = result.filter { acceptedWindowIDs.contains($0.key) }
                Logger.capture.notice(
                    "Rejected \(transitionRejected, privacy: .public) preview frame(s) captured during a window transition"
                )
            }

            let ms = Date().timeIntervalSince(captureStart) * 1000
            PerformanceDiagnostics.record(
                "capture_previews",
                fields: [
                    "captured": .int(result.count),
                    "allowed_offscreen": .int(requestedOffscreenWindowIDs.count),
                    "first_failures": .int(firstAttemptFailures),
                    "first_resource_limited": .int(firstAttemptResourceLimits),
                    "first_timeouts": .int(firstAttemptTimeouts),
                    "max_concurrent": .int(maxConcurrentCaptures),
                    "milliseconds": .double(ms),
                    "requested": .int(requestedIDs.count),
                    "sc_missing": .int(scMissingIDs.count),
                    "sc_content_available": .bool(contentWindows != nil),
                    "screen_recording": .bool(true),
                    "fallback_failures": .int(fallbackFailures),
                    "fallback_resource_limited": .int(fallbackResourceLimits),
                    "fallback_timeouts": .int(fallbackTimeouts),
                    "fallback_successes": .int(fallbackSuccesses),
                    "second_failures": .int(secondAttemptFailures),
                    "second_resource_limited": .int(secondAttemptResourceLimits),
                    "second_timeouts": .int(secondAttemptTimeouts),
                    "stability_after": .int(captureStatesAfter.count),
                    "stability_before": .int(captureStatesBefore.count),
                    "transition_rejected": .int(transitionRejected)
                ]
            )
            if PerformanceLoggingState.mode == .debug {
                Logger.capture.info(
                    "Captured \(result.count, privacy: .public)/\(requestedIDs.count, privacy: .public) previews in \(ms, format: .fixed(precision: 1), privacy: .public) ms; firstTimeouts=\(firstAttemptTimeouts, privacy: .public), firstFailures=\(firstAttemptFailures, privacy: .public), firstLimited=\(firstAttemptResourceLimits, privacy: .public), secondTimeouts=\(secondAttemptTimeouts, privacy: .public), secondFailures=\(secondAttemptFailures, privacy: .public), secondLimited=\(secondAttemptResourceLimits, privacy: .public), fallbackTimeouts=\(fallbackTimeouts, privacy: .public), fallbackFailures=\(fallbackFailures, privacy: .public), fallbackLimited=\(fallbackResourceLimits, privacy: .public)"
                )
            }
            return result
        }
    }

    private static func applicationDescriptor(
        _ application: NSRunningApplication
    ) -> RunningApplicationDescriptor {
        RunningApplicationDescriptor(
            processIdentifier: application.processIdentifier,
            activationPolicy: application.activationPolicy,
            isFinishedLaunching: application.isFinishedLaunching,
            bundleIdentifier: application.bundleIdentifier,
            bundleURL: application.bundleURL
        )
    }

    private static func runningApplicationSnapshot() -> RunningApplicationSnapshot {
        let snapshot = RunningApplicationSnapshot.coalescing(NSWorkspace.shared.runningApplications)
        let irregularCount = snapshot.discardedInvalidProcessIdentifiers
            + snapshot.coalescedDuplicateProcessIdentifiers
        if irregularCount > 0 {
            Logger.switcher.notice(
                "Coalesced running application snapshot: invalidPIDs=\(snapshot.discardedInvalidProcessIdentifiers, privacy: .public), duplicatePIDs=\(snapshot.coalescedDuplicateProcessIdentifiers, privacy: .public)"
            )
        }
        return snapshot
    }

    private func resolveWindowApplication(
        _ windowApplication: NSRunningApplication,
        runningApplicationsByPID: [pid_t: NSRunningApplication],
        runningApplicationDescriptors: [RunningApplicationDescriptor]
    ) -> WindowApplicationResolution? {
        guard let hostPID = HostedWindowApplicationPolicy.hostProcessIdentifier(
            for: Self.applicationDescriptor(windowApplication),
            among: runningApplicationDescriptors,
            currentProcessIdentifier: getpid()
        ),
              let hostApplication = hostPID == windowApplication.processIdentifier
                ? windowApplication
                : runningApplicationsByPID[hostPID] else {
            return nil
        }
        return WindowApplicationResolution(
            windowApplication: windowApplication,
            hostApplication: hostApplication
        )
    }

    private func shouldIncludeWindow(
        appName: String,
        applicationResolution: WindowApplicationResolution,
        title: String,
        sharingState: Int,
        layer: Int
    ) -> Bool {
        // sharingState == kCGWindowSharingNone (0) means macOS may refuse to
        // capture a preview for the window. Most such windows are privacy /
        // DRM / autofill surfaces and should stay hidden. Teams can remain
        // switchable, and exact-bundle Outlook layer-0 rows additionally require
        // fresh standard AX evidence. Neither exception permits preview capture.
        let windowApplication = applicationResolution.windowApplication
        let hostApplication = applicationResolution.hostApplication
        guard WindowEligibilityPolicy.canIncludeWindowApplication(
                  processIdentifier: hostApplication.processIdentifier,
                  currentProcessIdentifier: getpid(),
                  activationPolicy: hostApplication.activationPolicy,
                  isFinishedLaunching: hostApplication.isFinishedLaunching
              ) else {
            return false
        }
        guard WindowSharingPolicy.canListWindow(
            appName: appName,
            bundleIdentifier: hostApplication.bundleIdentifier,
            title: title,
            sharingState: sharingState,
            layer: layer
        ) else {
            return false
        }
        if [windowApplication.bundleIdentifier, hostApplication.bundleIdentifier]
            .compactMap({ $0 })
            .contains(where: excludedBundleIdentifiers.contains) {
            return false
        }

        if isHiddenByUser(appName: appName, bundleIdentifier: hostApplication.bundleIdentifier) {
            return false
        }

        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedTitle.isEmpty,
           appName.localizedCaseInsensitiveContains("autofill") {
            return false
        }

        return true
    }

    private func applicationFallbackItems(
        representedApplicationPIDs: Set<pid_t>,
        runningApplications: [NSRunningApplication],
        frontmostPID: pid_t?,
        scope: SBWindowScope,
        hiddenAppTokens: Set<HiddenAppToken>
    ) -> [WindowItem] {
        let descriptors = runningApplications.map(Self.applicationDescriptor)
        let fallbackPIDs = Set(ApplicationFallbackPolicy.processIdentifiers(
            from: descriptors,
            representedApplicationPIDs: representedApplicationPIDs,
            currentProcessIdentifier: getpid(),
            frontmostPID: frontmostPID,
            scope: scope
        ))
        guard !fallbackPIDs.isEmpty else { return [] }

        return runningApplications.compactMap { application in
            let pid = application.processIdentifier
            guard fallbackPIDs.contains(pid), !application.isTerminated else { return nil }

            let bundleIdentifier = application.bundleIdentifier
            guard bundleIdentifier.map({ !excludedBundleIdentifiers.contains($0) }) ?? true else {
                return nil
            }
            let appName = application.localizedName
                ?? bundleIdentifier
                ?? application.bundleURL?.deletingPathExtension().lastPathComponent
                ?? "Application"
            guard !isHiddenByUser(
                appName: appName,
                bundleIdentifier: bundleIdentifier,
                tokens: hiddenAppTokens
            ) else {
                return nil
            }

            return applicationFallbackItem(
                application: application,
                appName: appName,
                frontmostPID: frontmostPID
            )
        }
    }

    private func applicationFallbackItem(
        application: NSRunningApplication,
        appName: String,
        frontmostPID: pid_t?
    ) -> WindowItem {
        let pid = application.processIdentifier
        let bundleIdentifier = application.bundleIdentifier
        return WindowItem(
            windowID: SyntheticApplicationID.make(
                pid: pid,
                bundleIdentifier: bundleIdentifier,
                appName: appName
            ),
            pid: pid,
            appName: appName,
            title: "",
            bounds: CGRect(x: 0, y: 0, width: 640, height: 400),
            isFrontmostApp: pid == frontmostPID,
            isMinimized: false,
            canCapturePreview: false,
            isTitleRedacted: false,
            preview: nil,
            icon: IconNaming.named(
                application.icon,
                bundleIdentifier: bundleIdentifier,
                appName: appName
            ),
            bundleIdentifier: bundleIdentifier,
            windowOwnerPID: nil
        )
    }

    var rememberedWindows: [RememberedConcreteWindow] {
        rememberedConcreteWindows.value.values.flatMap { $0 }
    }

    /// Keep observations across partial Space snapshots. Membership alone never
    /// authorizes a tile: the AX scan checks the live WindowServer row again.
    func mergeRememberedWindows(_ observations: [RememberedConcreteWindow],
                                runningApplicationsByPID: [pid_t: NSRunningApplication]? = nil) {
        let grouped = Dictionary(grouping: observations, by: \.hostProcessIdentifier)
        rememberedConcreteWindows.withValue { remembered in
            if let running = runningApplicationsByPID {
                remembered = remembered.filter { pid, windows in
                    guard let app = running[pid], !app.isTerminated, let first = windows.first else { return false }
                    return first.bundleIdentifier.map { app.bundleIdentifier == $0 }
                        ?? (app.localizedName == first.appName)
                }
            }
            for (pid, windows) in grouped {
                var seen = Set<CGWindowID>()
                let candidates = windows + (remembered[pid] ?? [])
                remembered[pid] = Array(candidates.filter { seen.insert($0.windowID).inserted }.prefix(32))
            }
        }
    }

    private func rememberConcreteWindows(
        _ items: [WindowItem],
        runningApplicationsByPID: [pid_t: NSRunningApplication]
    ) {
        let observations = items.map { item in
            RememberedConcreteWindow(windowID: item.windowID, hostProcessIdentifier: item.pid,
                windowProcessIdentifier: item.windowProcessIdentifier, appName: item.appName,
                bundleIdentifier: item.bundleIdentifier)
        }
        mergeRememberedWindows(observations, runningApplicationsByPID: runningApplicationsByPID)
    }

    func hasOffSpaceCandidates(excluding hosts: Set<pid_t>) -> Bool {
        WindowFilterState.scope == .currentSpace && !offscreenHosts.value.isSubset(of: hosts)
    }

    /// Check only known offscreen owners before resolving the first Tab. The
    /// normal full AX scan still reconciles minimized windows after first paint.
    func verifiedOpeningFallbacks(excluding hosts: Set<pid_t>) async -> [WindowItem] {
        let candidates = offscreenHosts.value.subtracting(hosts)
        guard WindowFilterState.scope == .currentSpace, !candidates.isEmpty else { return [] }
        let running = Self.runningApplicationSnapshot()
        let descriptors = running.applications.map(Self.applicationDescriptor)
        let hidden = HiddenAppFilterState.normalizedTokens
        var resolutions: [pid_t: WindowApplicationResolution] = [:]
        var empty = Set<pid_t>()
        // Bound new AX work even if one application is slow to answer.
        let deadline = ProcessInfo.processInfo.systemUptime + Double(Self.auxiliaryWindowAXTimeoutSeconds)
        for window in rememberedWindows where candidates.contains(window.hostProcessIdentifier) {
            let owner = window.windowProcessIdentifier
            guard resolutions[owner] == nil,
                  let app = running.applicationsByProcessIdentifier[owner],
                  let resolution = resolveWindowApplication(app,
                      runningApplicationsByPID: running.applicationsByProcessIdentifier,
                      runningApplicationDescriptors: descriptors),
                  resolution.hostProcessIdentifier == window.hostProcessIdentifier,
                  shouldIncludeApplication(resolution, hiddenAppTokens: hidden) else { continue }
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard !Task.isCancelled, remaining > 0 else { break }
            resolutions[owner] = resolution
            let element = AXUIElementCreateApplication(owner)
            _ = AXUIElementSetMessagingTimeout(element, Float(remaining))
            if axWindows(for: element)?.isEmpty == true { empty.insert(owner) }
        }
        guard !Task.isCancelled, !empty.isEmpty else { return [] }
        return rememberedWindowFallbackItems(
            representedApplicationPIDs: hosts, axEmptyWindowProcessIdentifiers: empty,
            applicationResolutionsByPID: resolutions, sharingStateIndex: .fromCurrentWindowList(),
            scope: WindowFilterState.scope, frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
            hiddenAppTokens: hidden, focusDeadline: deadline
        )
    }

    /// AXWindows can be empty on another Space while AXFocusedWindow
    /// still identifies the app's selected standard window.
    private func focusedStandardWindowID(owner: pid_t, deadline: TimeInterval) -> CGWindowID? {
        func setTimeout(_ element: AXUIElement) -> Bool {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0, !Task.isCancelled else { return false }
            let timeout = min(Float(remaining), Self.auxiliaryWindowAXTimeoutSeconds)
            return AXUIElementSetMessagingTimeout(element, timeout) == .success
        }
        let app = AXUIElementCreateApplication(owner)
        var value: CFTypeRef?
        guard setTimeout(app),
              AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let window = value as! AXUIElement
        var pid: pid_t = 0
        guard AXUIElementGetPid(window, &pid) == .success, pid == owner,
              setTimeout(window),
              axString(kAXSubroleAttribute, on: window) == kAXStandardWindowSubrole,
              setTimeout(window) else { return nil }
        return AXWindowIdentity.windowID(of: window)
    }

    private func rememberedWindowFallbackItems(
        representedApplicationPIDs: Set<pid_t>,
        axEmptyWindowProcessIdentifiers: Set<pid_t>,
        applicationResolutionsByPID: [pid_t: WindowApplicationResolution],
        sharingStateIndex: WindowSharingStateIndex,
        scope: SBWindowScope,
        frontmostPID: pid_t?,
        hiddenAppTokens: Set<HiddenAppToken>,
        focusDeadline: TimeInterval
    ) -> [WindowItem] {
        let remembered = rememberedWindows
        var rows: [WindowItem] = []
        var candidates: [pid_t: [RememberedConcreteWindow]] = [:]
        var represented = representedApplicationPIDs
        for window in remembered {
            guard axEmptyWindowProcessIdentifiers.contains(window.windowProcessIdentifier),
                  let resolution = applicationResolutionsByPID[window.windowProcessIdentifier],
                  resolution.hostProcessIdentifier == window.hostProcessIdentifier,
                  shouldIncludeApplication(resolution, hiddenAppTokens: hiddenAppTokens) else {
                continue
            }

            let hostApplication = resolution.hostApplication
            if let rememberedBundleIdentifier = window.bundleIdentifier {
                guard hostApplication.bundleIdentifier == rememberedBundleIdentifier else { continue }
            } else {
                guard resolution.appName == window.appName else { continue }
            }

            candidates[window.hostProcessIdentifier, default: []].append(window)
            let hasRetainedOffscreenWindow = sharingStateIndex.hasSafeRetainedOffscreenWindow(
                windowID: window.windowID,
                ownerPID: window.windowProcessIdentifier
            )
            guard RememberedWindowFallbackPolicy.shouldInclude(
                scope: scope,
                activationPolicy: hostApplication.activationPolicy,
                isFinishedLaunching: hostApplication.isFinishedLaunching,
                isHidden: hostApplication.isHidden,
                isAlreadyRepresented: represented.contains(window.hostProcessIdentifier),
                axWindowListIsEmpty: true,
                hasRetainedOffscreenWindow: hasRetainedOffscreenWindow
            ) else {
                continue
            }

            represented.insert(window.hostProcessIdentifier)
            rows.append(applicationFallbackItem(
                application: hostApplication,
                appName: resolution.appName,
                frontmostPID: frontmostPID
            ))
        }
        for index in rows.indices {
            let windows = candidates[rows[index].pid] ?? []
            rows[index].retainedPreviewKey = sharingStateIndex.retainedPreviewKey(for: windows) {
                focusedStandardWindowID(owner: $0, deadline: focusDeadline)
            }
        }
        return rows
    }

    private func minimizedItems(
        excluding visibleWindowIDs: Set<CGWindowID>,
        frontmostPID: pid_t?,
        sharingStateIndex: WindowSharingStateIndex,
        scope: SBWindowScope,
        hiddenAppTokens: Set<HiddenAppToken>,
        cancellation: CooperativeCancellationToken
    ) -> MinimizedWindowSnapshot {
        // Soft bound on AX IPC. Per Apple's AXUIElement header, a timeout set
        // on a specific element only governs calls to *that* element — it does
        // not propagate to children — so we set it on the app element (for
        // axWindows) and again on each window element (for axBool/axString/
        // axFrame). Already-in-flight AX calls keep running until the
        // framework returns; this only bounds new IPC, same as the
        // capture soft-timeout pattern.
        let axTimeoutSeconds: Float = 0.25
        let startedAt = ProcessInfo.processInfo.systemUptime
        var exactTitleMatchCount = 0
        var frameMatchCount = 0
        let runningApplicationSnapshot = Self.runningApplicationSnapshot()
        let runningApplications = runningApplicationSnapshot.applications
        let runningApplicationsByPID = runningApplicationSnapshot.applicationsByProcessIdentifier
        let runningApplicationDescriptors = runningApplications.map(Self.applicationDescriptor)
        let unorderedApplicationResolutions: [WindowApplicationResolution] = runningApplications.compactMap { windowApplication in
            guard let applicationResolution = resolveWindowApplication(
                windowApplication,
                runningApplicationsByPID: runningApplicationsByPID,
                runningApplicationDescriptors: runningApplicationDescriptors
            ),
                  shouldIncludeApplication(
                      applicationResolution,
                      hiddenAppTokens: hiddenAppTokens
                  ) else {
                return nil
            }
            if scope == .currentApp,
               applicationResolution.hostProcessIdentifier != frontmostPID,
               applicationResolution.windowProcessIdentifier != frontmostPID {
                return nil
            }
            return applicationResolution
        }
        let unorderedScanCandidates = unorderedApplicationResolutions.map { resolution in
            MinimizedAXScanCandidate(
                windowProcessIdentifier: resolution.windowProcessIdentifier,
                hostProcessIdentifier: resolution.hostProcessIdentifier,
                activationPolicy: resolution.windowApplication.activationPolicy
            )
        }
        // The first scan after launch may exhaust its time budget. Prioritize
        // live offscreen candidates before applying the normal fairness cursor.
        let retainedOwners: Set<pid_t> = scope == .currentSpace
            ? Set(rememberedWindows.compactMap { window in
                sharingStateIndex.hasSafeRetainedOffscreenWindow(
                    windowID: window.windowID, ownerPID: window.windowProcessIdentifier
                ) ? window.windowProcessIdentifier : nil
            }) : []
        let priorityScanCandidates = MinimizedAXScanPlan.ordered(
            unorderedScanCandidates,
            windowServerProcessIdentifiers: sharingStateIndex.windowProcessIdentifiers,
            retainedOffscreenOwners: retainedOwners
        )
        let progress = minimizedScanProgress.value
        let offset = priorityScanCandidates.isEmpty ? 0 : progress.appOffset % priorityScanCandidates.count
        let orderedScanCandidates = Array(priorityScanCandidates.dropFirst(offset)) + Array(priorityScanCandidates.prefix(offset))
        let applicationResolutionsByPID: [pid_t: WindowApplicationResolution] = Dictionary(uniqueKeysWithValues:
            unorderedApplicationResolutions.map { ($0.windowProcessIdentifier, $0) }
        )
        var axEmptyWindowProcessIdentifiers = Set<pid_t>()
        var unresolvedWindowProcessIDs = Set<pid_t>()
        var retentionDeniedProcessIDs = Set<pid_t>()

        let execution: MinimizedAXScanExecutionResult<WindowItem> = MinimizedAXScanExecution.run(
            candidates: orderedScanCandidates,
            maximumWindows: 128,
            maximumElapsedSeconds: 2.0,
            startedAt: startedAt,
            now: { ProcessInfo.processInfo.systemUptime },
            isCancelled: { cancellation.isCancelled },
            startingWindowIndex: { progress.windowOffsets[$0.windowProcessIdentifier] ?? 0 },
            onCandidateProgress: { candidate, nextIndex in
                self.minimizedScanProgress.withValue { $0.windowOffsets[candidate.windowProcessIdentifier] = nextIndex }
            },
            windowsForCandidate: { scanCandidate -> [AXUIElement]? in
                guard let applicationResolution = applicationResolutionsByPID[
                    scanCandidate.windowProcessIdentifier
                ] else { return nil }
                let appElement = AXUIElementCreateApplication(applicationResolution.windowProcessIdentifier)
                _ = AXUIElementSetMessagingTimeout(appElement, axTimeoutSeconds)
                let windows = axWindows(for: appElement)
                if windows?.isEmpty == true {
                    axEmptyWindowProcessIdentifiers.insert(scanCandidate.windowProcessIdentifier)
                }
                return windows
            },
            onUnavailableCandidate: { unresolvedWindowProcessIDs.insert($0.windowProcessIdentifier) },
            itemForWindow: { scanCandidate, index, window -> WindowItem? in
                guard let applicationResolution = applicationResolutionsByPID[
                    scanCandidate.windowProcessIdentifier
                ] else { return nil }
                _ = AXUIElementSetMessagingTimeout(window, axTimeoutSeconds)
                guard let isMinimized = axBool(kAXMinimizedAttribute, on: window) else {
                    unresolvedWindowProcessIDs.insert(scanCandidate.windowProcessIdentifier)
                    return nil
                }
                guard isMinimized else {
                    if scope == .currentSpace { AXWindowIdentity.remember(window) }
                    return nil
                }

                let appName = applicationResolution.appName
                let axTitle = axString(kAXTitleAttribute, on: window)
                let title = axTitle ?? ""
                let ownerPID = applicationResolution.windowProcessIdentifier
                var untitledWindowID: CGWindowID?
                if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    // A missing title cannot identify a sibling or rule out a Teams indicator.
                    // Require the exact shareable off-screen row and standard AX subrole.
                    guard !WindowSharingPolicy.isMicrosoftTeams(
                        appName: appName, bundleIdentifier: applicationResolution.hostApplication.bundleIdentifier
                    ), axString(kAXSubroleAttribute, on: window) == kAXStandardWindowSubrole,
                       let id = AXWindowIdentity.windowID(of: window),
                       sharingStateIndex.hasSafeRetainedOffscreenWindow(windowID: id, ownerPID: ownerPID) else {
                        if axTitle == nil {
                            unresolvedWindowProcessIDs.insert(ownerPID)
                        } else {
                            retentionDeniedProcessIDs.insert(ownerPID)
                        }
                        return nil
                    }
                    untitledWindowID = id
                }
                let frame = axFrame(on: window)
                let exactTitleMatch = sharingStateIndex.uniqueWindow(
                    pid: applicationResolution.windowProcessIdentifier,
                    title: title
                )
                let frameMatch = untitledWindowID == nil && exactTitleMatch == nil
                    ? frame.flatMap {
                        sharingStateIndex.uniqueWindow(
                            pid: applicationResolution.windowProcessIdentifier,
                            bounds: $0
                        )
                    }
                    : nil
                let matchedWindow = exactTitleMatch ?? frameMatch
                if exactTitleMatch != nil {
                    exactTitleMatchCount += 1
                } else if frameMatch != nil {
                    frameMatchCount += 1
                }
                let titleDecision = WindowSharingPolicy.minimizedTitleDecision(
                    appName: appName,
                    bundleIdentifier: applicationResolution.hostApplication.bundleIdentifier,
                    title: title,
                    matchingSharingStates: matchedWindow.map { [$0.sharingState] }
                        ?? sharingStateIndex.sharingStates(
                            pid: applicationResolution.windowProcessIdentifier,
                            title: title
                        ),
                    confirmedUntitledStandardWindow: untitledWindowID != nil
                )
                if titleDecision == .redactTitle,
                   applicationResolution.hostApplication.bundleIdentifier == "com.microsoft.Outlook",
                   axString(kAXSubroleAttribute, on: window) != kAXStandardWindowSubrole {
                    return nil
                }
                if titleDecision == .exclude {
                    retentionDeniedProcessIDs.insert(scanCandidate.windowProcessIdentifier)
                    return nil
                }
                let canCapturePreview = WindowSharingPolicy.canCaptureMinimizedPreview(
                    matchedSharingState: matchedWindow?.sharingState,
                    titleDecision: titleDecision
                )

                let windowID = untitledWindowID ?? matchedWindow?.windowID ?? SyntheticWindowID.make(
                    pid: applicationResolution.windowProcessIdentifier,
                    index: index,
                    title: title
                )
                guard !visibleWindowIDs.contains(windowID) else { return nil }

                return WindowItem(
                    windowID: windowID,
                    pid: applicationResolution.hostProcessIdentifier,
                    appName: appName,
                    title: title,
                    bounds: frame ?? CGRect(x: 0, y: 0, width: 640, height: 400),
                    isFrontmostApp: applicationResolution.hostProcessIdentifier == frontmostPID
                        || applicationResolution.windowProcessIdentifier == frontmostPID,
                    isMinimized: true,
                    canCapturePreview: canCapturePreview,
                    isTitleRedacted: titleDecision == .redactTitle,
                    preview: nil,
                    icon: IconNaming.named(
                        applicationResolution.hostApplication.icon,
                        bundleIdentifier: applicationResolution.hostApplication.bundleIdentifier,
                        appName: appName
                    ),
                    bundleIdentifier: applicationResolution.hostApplication.bundleIdentifier,
                    windowOwnerPID: applicationResolution.windowOwnerPID
                )
            }
        )
        let result = execution.items
        let isComplete = execution.isComplete
        let incompleteWindowProcessIDs = Set(execution.incompleteCandidateIndices.map {
            orderedScanCandidates[$0].windowProcessIdentifier
        })
        minimizedScanProgress.withValue { state in
            // Advance past the last attempted owner, including a slow owner;
            // its per-window cursor handles partial traversal on its next turn.
            if !orderedScanCandidates.isEmpty {
                state.appOffset = (offset + max(1, execution.scannedApplications)) % orderedScanCandidates.count
            }
            let liveOwners = Set(priorityScanCandidates.map(\.windowProcessIdentifier))
            state.windowOffsets = state.windowOffsets.filter { liveOwners.contains($0.key) }
        }
        if !isComplete {
            Logger.capture.notice(
                "Minimized AX scan incomplete candidates=\(orderedScanCandidates.count, privacy: .public) apps=\(execution.scannedApplications, privacy: .public) windows=\(execution.scannedWindows, privacy: .public) budgetExhausted=\(execution.isBudgetExhausted, privacy: .public) cancelled=\(cancellation.isCancelled, privacy: .public)"
            )
        }
        let concreteMinimizedResult = HostedWindowSurfacePolicy.filteringMirroredHostedSurfaces(result)
        let applicationFallbacks = rememberedWindowFallbackItems(
            representedApplicationPIDs: Set(concreteMinimizedResult.map(\.pid)),
            axEmptyWindowProcessIdentifiers: axEmptyWindowProcessIdentifiers,
            applicationResolutionsByPID: applicationResolutionsByPID,
            sharingStateIndex: sharingStateIndex,
            scope: scope,
            frontmostPID: frontmostPID,
            hiddenAppTokens: hiddenAppTokens,
            focusDeadline: min(startedAt + 2.0, ProcessInfo.processInfo.systemUptime + Double(Self.auxiliaryWindowAXTimeoutSeconds))
        )
        let filteredResult = concreteMinimizedResult + applicationFallbacks
        PerformanceDiagnostics.record(
            "minimized_window_snapshot",
            fields: [
                "application_fallbacks": .int(applicationFallbacks.count),
                "ax_empty_apps": .int(axEmptyWindowProcessIdentifiers.count),
                "count": .int(filteredResult.count),
                "capturable": .int(filteredResult.filter(\.canCapturePreview).count),
                "candidate_apps": .int(orderedScanCandidates.count),
                "complete": .bool(isComplete),
                "frame_matches": .int(frameMatchCount),
                "milliseconds": .double(
                    (ProcessInfo.processInfo.systemUptime - startedAt) * 1000
                ),
                "redacted_titles": .int(filteredResult.filter(\.isTitleRedacted).count),
                "scanned_apps": .int(execution.scannedApplications),
                "scanned_windows": .int(execution.scannedWindows),
                "synthetic_ids": .int(filteredResult.filter { SyntheticWindowID.isSynthetic($0.id) }.count),
                "title_matches": .int(exactTitleMatchCount),
                "unavailable_ax_apps": .int(execution.applicationsWithUnavailableAX),
                "unresolved_ax_processes": .int(unresolvedWindowProcessIDs.count),
                "zero_window_apps": .int(execution.applicationsWithoutWindows)
            ]
        )
        return MinimizedWindowSnapshot(items: filteredResult, isComplete: isComplete,
                                       unresolvedWindowProcessIDs: unresolvedWindowProcessIDs,
                                       retentionDeniedProcessIDs: retentionDeniedProcessIDs,
                                       incompleteWindowProcessIDs: incompleteWindowProcessIDs)
    }

    private func shouldIncludeApplication(
        _ applicationResolution: WindowApplicationResolution,
        hiddenAppTokens: Set<HiddenAppToken>
    ) -> Bool {
        let windowApplication = applicationResolution.windowApplication
        let hostApplication = applicationResolution.hostApplication
        guard WindowEligibilityPolicy.canIncludeWindowApplication(
            processIdentifier: hostApplication.processIdentifier,
            currentProcessIdentifier: getpid(),
            activationPolicy: hostApplication.activationPolicy,
            isFinishedLaunching: hostApplication.isFinishedLaunching
        ) else { return false }

        if [windowApplication.bundleIdentifier, hostApplication.bundleIdentifier]
            .compactMap({ $0 })
            .contains(where: excludedBundleIdentifiers.contains) {
            return false
        }

        if isHiddenByUser(
            appName: applicationResolution.appName,
            bundleIdentifier: hostApplication.bundleIdentifier,
            tokens: hiddenAppTokens
        ) {
            return false
        }

        return true
    }

    private func isHiddenByUser(
        appName: String,
        bundleIdentifier: String?,
        tokens: Set<HiddenAppToken> = HiddenAppFilterState.normalizedTokens
    ) -> Bool {
        guard !tokens.isEmpty else { return false }
        return tokens.contains { token in
            token.matches(appName: appName, bundleIdentifier: bundleIdentifier)
        }
    }

    private func axWindows(for appElement: AXUIElement) -> [AXUIElement]? {
        var rawValue: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &rawValue)
        guard result == .success, let windows = rawValue as? [AXUIElement] else { return nil }
        return windows
    }

    private func axBool(_ attribute: String, on element: AXUIElement) -> Bool? {
        var rawValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &rawValue) == .success else {
            return nil
        }

        return rawValue as? Bool
    }

    private func axString(_ attribute: String, on element: AXUIElement) -> String? {
        var rawValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &rawValue) == .success else {
            return nil
        }

        return rawValue as? String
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

    /// Shared per-window pipeline; batch acceptance still validates identity,
    /// sharing state, geometry and visibility before publishing any image.
    static func captureWithRecovery(
        windowID: CGWindowID,
        primary: @Sendable () async -> SCContentCache.CaptureAttemptResult,
        fallback: @Sendable () async -> FallbackAttemptResult
    ) async -> WindowCaptureOutcome {
        let first = await primary()
        if case .success(let image) = first, !PreviewCacheStore.isUniformlyBlack(image) {
            return WindowCaptureOutcome(windowID: windowID, image: image,
                firstAttempt: first, secondAttempt: nil, fallbackAttempt: nil)
        }
        var second: SCContentCache.CaptureAttemptResult?
        if !Task.isCancelled, case .failed = first {
            second = await primary()
            if case .success(let image) = second, !PreviewCacheStore.isUniformlyBlack(image) {
                return WindowCaptureOutcome(windowID: windowID, image: image,
                    firstAttempt: first, secondAttempt: second, fallbackAttempt: nil)
            }
        }
        guard !Task.isCancelled else {
            return WindowCaptureOutcome(windowID: windowID, image: nil,
                firstAttempt: first, secondAttempt: second, fallbackAttempt: nil)
        }
        // Do not retry a timed-out SCKit call: it still owns its permit.
        // CG recovery uses a separate bounded lane even when SCKit is full.
        let recovered = await fallback()
        let image: NSImage?
        if case .success(let value) = recovered { image = value } else { image = nil }
        // A uniformly black frame took the same recovery path as a timeout.
        // Fully transparent frames return above so the cache can clear any
        // previous content without probing an alternative capture API.
        let rejectedBlackPrimary: Bool
        switch second ?? first {
        case .success: rejectedBlackPrimary = true
        default: rejectedBlackPrimary = false
        }
        return WindowCaptureOutcome(windowID: windowID, image: image,
            firstAttempt: first, secondAttempt: second, fallbackAttempt: recovered,
            rejectedBlackPrimary: rejectedBlackPrimary)
    }

    // CGWindowListCreateImage is deprecated in macOS 14 but still functional.
    // Used after SCKit timeout/resource exhaustion or two completed failures.
    // SCKit can be flaky on off-screen / multi-Space / recently-created
    // windows, while the legacy API often succeeds where SCKit stalls. The
    // fallback itself is UX-bounded. If the legacy API wedges, its underlying
    // work retains one fallback permit until it really returns. This lane is
    // independent of the equally bounded SCKit lane; neither is reset on a
    // display change, so repeated reconnects cannot accumulate orphaned work.
    private static func captureFallbackWithSoftTimeout(
        windowID: CGWindowID,
        maxDim: Int,
        timeoutMs: Int,
        permitPool: CapturePermitPool
    ) async -> FallbackAttemptResult {
        switch await SCContentCache.runPermitBoundOperation(
            permitPool: permitPool,
            timeoutMs: timeoutMs,
            operation: { () async -> FallbackAttemptResult in
                WindowCatalog.captureWithCGWindowList(windowID: windowID, maxDim: maxDim)
                    .map(FallbackAttemptResult.success) ?? .failed
            }
        ) {
        case .completed(let result):
            return result
        case .timedOut:
            return .timedOut
        case .resourceLimited:
            return .resourceLimited
        }
    }

    private static func captureWithCGWindowList(windowID: CGWindowID, maxDim: Int) -> NSImage? {
        guard let cgImage = CGWindowListCreateImage(
            .null,
            .optionIncludingWindow,
            windowID,
            [.bestResolution, .boundsIgnoreFraming]
        ) else { return nil }
        let width = cgImage.width
        let height = cgImage.height
        let scale = min(CGFloat(maxDim) / CGFloat(max(width, 1)),
                        CGFloat(maxDim) / CGFloat(max(height, 1)))
        if scale >= 1.0 {
            return NSImage(cgImage: cgImage, size: NSSize(width: width, height: height))
        }
        let newW = max(1, Int(CGFloat(width) * scale))
        let newH = max(1, Int(CGFloat(height) * scale))
        let colorSpace = cgImage.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: newW, height: newH,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: newW, height: newH))
        guard let scaled = ctx.makeImage() else { return nil }
        return NSImage(cgImage: scaled, size: NSSize(width: newW, height: newH))
    }

}

/// Generates CGWindowID-shaped identifiers for minimized windows that
/// CGWindowList doesn't expose. The previous implementation packed (pid, title
/// hash, index) into a hand-rolled 31-bit layout with 15 bits for pid and 16
/// bits of title hash — different titles within the same app collided at
/// ~0.7% by 30 windows. This version uses Swift's `Hasher` across the full
/// (pid, index, title) tuple and keeps only the top bit (0x8000_0000)
/// reserved so synthetic IDs never collide with real CGWindowIDs.
///
/// Stable within a single launch; `Hasher`'s per-process seed means the same
/// tuple produces different IDs across launches. That's fine — real
/// CGWindowIDs aren't stable across launches either, and MRU persistence keys
/// on bundle identifier rather than window ID.
enum SyntheticWindowID {
    static let markerBit: UInt32 = 0x8000_0000

    static func make(pid: pid_t, index: Int, title: String) -> CGWindowID {
        var hasher = Hasher()
        hasher.combine(pid)
        hasher.combine(index)
        hasher.combine(title)
        let raw = UInt32(truncatingIfNeeded: hasher.finalize())
        return markerBit | (raw & 0x7FFF_FFFF)
    }

    static func isSynthetic(_ id: CGWindowID) -> Bool {
        (id & markerBit) != 0
    }
}

/// Stable-for-launch identity for an app that is running but has no eligible
/// window row in the current scope. The `01` high-bit namespace keeps these
/// application rows distinct from both real and AX-minimized window identifiers.
enum SyntheticApplicationID {
    private static let namespaceMask: UInt32 = 0xC000_0000
    private static let namespace: UInt32 = 0x4000_0000

    static func make(pid: pid_t, bundleIdentifier: String?, appName: String) -> CGWindowID {
        var hasher = Hasher()
        hasher.combine(pid)
        hasher.combine(bundleIdentifier)
        hasher.combine(appName)
        let raw = UInt32(truncatingIfNeeded: hasher.finalize())
        return namespace | (raw & 0x3FFF_FFFF)
    }

    static func isSynthetic(_ id: CGWindowID) -> Bool {
        (id & namespaceMask) == namespace
    }
}
