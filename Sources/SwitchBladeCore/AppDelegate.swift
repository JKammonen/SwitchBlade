import AppKit
import os.log

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    public override init() { super.init() }

    private let permissionService = PermissionService()
    private let windowCatalog = WindowCatalog()
    private let windowActivator = WindowActivator()
    private lazy var store = SwitcherStore(
        catalog: windowCatalog,
        activator: windowActivator,
        permissionService: permissionService,
        windowFocusObserver: WindowFocusObserver(catalog: windowCatalog)
    )
    private var panelController: SwitcherPanelController?
    private var hotkeyMonitor: HotkeyMonitor?
    private var menuBarController: MenuBarController?
    private var lifecycleObservers: [(NotificationCenter, NSObjectProtocol)] = []
    private var appTerminationRefreshTask: Task<Void, Never>?
    private var captureLifecycleTask: Task<Void, Never>?
    private var spaceLifecycleTask: Task<Void, Never>?
    private var responsivenessActivity: NSObjectProtocol?
    /// Last observed Screen Recording grant. Used to detect the
    /// not-granted → granted transition mid-session so we can warm the SCKit
    /// cache on the same activation instead of waiting for the next Cmd+Tab
    /// (which would otherwise cold-start, possibly inheriting a 60 s
    /// failure cooldown if the launch-time refresh failed).
    private var lastKnownHadScreenRecording = false
    /// Held for the life of the process; see `InstanceLifecycle`.
    private var instanceLocks: [FileLock] = []
    private var lifecycle: InstanceLifecycle?

    public func applicationDidFinishLaunching(_ notification: Notification) {
        Logger.app.info("SwitchBlade launching (pid: \(getpid(), privacy: .public))")
        // Exactly one instance, decided atomically before any monitor, event
        // tap or hotkey exists. `open -n` or a direct exec cannot add another.
        // Load settings first so the diagnostic rows below honor the logging mode.
        _ = SwitchBladeSettings.shared
        if InstanceLifecycle.isRunningFromAppBundle {
            switch InstanceLifecycle.acquireInstanceLock(paths: .standard) {
            case .acquired(let locks):
                instanceLocks = locks
            case .anotherInstanceRuns:
                Logger.app.notice("Another SwitchBlade instance holds the instance lock; exiting")
                PerformanceDiagnostics.record("singleton_rejected", fields: [:])
                PerformanceDiagnostics.waitForPendingWrites()
                NSApp.terminate(nil)
                return
            case .unavailable(let error):
                // Running unlocked beats not running; make it visible.
                Logger.app.error("Instance lock unavailable (errno \(error, privacy: .public)); running unlocked")
                PerformanceDiagnostics.record("singleton_lock_unavailable", fields: ["errno": .int(Int(error))])
            }
            if let executableURL = Bundle.main.executableURL {
                let lifecycle = InstanceLifecycle(
                    paths: .standard, bundleURL: Bundle.main.bundleURL, executableURL: executableURL
                )
                // Before any other setup: a publication's SIGTERM during launch
                // must still quit gracefully.
                lifecycle.installTerminationHandler()
                self.lifecycle = lifecycle
            }
        }
        // Run as a menu-bar-only agent — no Dock icon, and ensures our own
        // windows are excluded from the switcher (activationPolicy != .regular).
        NSApp.setActivationPolicy(.accessory)

        let state = permissionService.currentState()
        Logger.permissions.info(
            "Permissions on launch: ax=\(state.hasAccessibility, privacy: .public), sr=\(state.hasScreenRecording, privacy: .public)"
        )
        responsivenessActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep],
            reason: "Keep SwitchBlade global hotkey responsive while the system is awake"
        )

        if state.hasScreenRecording, SwitchBladeSettings.shared.previewMode != .iconsOnly {
            Logger.capture.info("Starting SCKit cache warmup")
            Task { @MainActor [weak self] in
                await self?.warmCaptureCaches(context: "launch", allPreviews: true)
            }
            lastKnownHadScreenRecording = true
        } else {
            // Re-check after a short delay so TCC has settled from launch
            // prompts, without holding back already-authorized users.
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                guard let self else { return }
                guard self.permissionService.currentState().hasScreenRecording,
                      SwitchBladeSettings.shared.previewMode != .iconsOnly else {
                    Logger.capture.notice("Skipping SCKit warmup — Screen Recording not granted")
                    return
                }
                Logger.capture.info("Starting delayed SCKit cache warmup")
                await self.warmCaptureCaches(context: "delayed launch", allPreviews: true)
                self.lastKnownHadScreenRecording = true
            }
        }

        let panelController = SwitcherPanelController(store: store)
        // Click anywhere outside the rounded card area dismisses the switcher.
        panelController.onClickOutside = { [weak store] origin in
            store?.cancel(returningFocus: origin == .ownWindow)
        }
        store.refreshPermissionState()
        store.onShow = { [weak panelController, weak store] in
            panelController?.show(itemCount: store?.items.count ?? 0)
        }
        store.onHide = { [weak panelController] in
            panelController?.hide()
        }
        store.onPanelNeedsFocus = { [weak panelController] in
            panelController?.takeFocus()
        }
        store.onReturnFocus = { [weak panelController] pid in
            panelController?.returnFocus(to: pid) ?? false
        }
        store.onPreparePanel = { [weak panelController] itemCount in
            panelController?.prepare(itemCount: itemCount)
        }
        store.onVisibleItemCountChanged = { [weak panelController] itemCount in
            panelController?.prepare(itemCount: itemCount)
        }
        store.onOpenPermissionSettings = { [weak self] permission in
            self?.handlePermissionRecovery(permission)
        }
        self.panelController = panelController

        let hotkeyMonitor = HotkeyMonitor()
        hotkeyMonitor.onUserInteraction = { [weak self] in
            MainActor.assumeIsolated { self?.store.handleUserInteraction() }
        }
        hotkeyMonitor.onHotkey = { [weak self] direction, timestamp in
            MainActor.assumeIsolated {
                self?.store.requestCycle(forward: direction == .forward, eventTimestamp: timestamp)
            }
        }
        hotkeyMonitor.shouldTrackModifierRelease = { [weak self] in
            MainActor.assumeIsolated {
                // Also true while previews are loading (isSwitching) so a
                // quick Cmd+Tab+release works even before isVisible is set.
                self?.store.shouldTrackModifierRelease == true
            }
        }
        store.deferredModifierFlags = { [weak hotkeyMonitor] in
            let flags = CGEventSource.flagsState(.combinedSessionState)
            hotkeyMonitor?.reconcileHotkeyModifierState(flags)
            return flags
        }
        hotkeyMonitor.onCommandReleased = { [weak self] in
            MainActor.assumeIsolated {
                self?.store.handleModifierRelease()
            }
        }
        hotkeyMonitor.onModifierDoubleTap = { [weak self] in
            MainActor.assumeIsolated {
                self?.store.switchToPreviousApplication()
            }
        }
        hotkeyMonitor.onModifierMouseSwitch = { [weak self] in
            MainActor.assumeIsolated {
                self?.store.handleModifierMouseSwitch()
            }
        }
        hotkeyMonitor.onLocalKeyDown = { [weak self] event in
            MainActor.assumeIsolated {
                self?.store.handleKeyDown(event) ?? false
            }
        }
        hotkeyMonitor.onPermissionStateMayHaveChanged = { [weak self] in
            MainActor.assumeIsolated {
                self?.refreshPermissionSurfaces()
            }
        }
        hotkeyMonitor.start()
        self.hotkeyMonitor = hotkeyMonitor

        let menuBar = MenuBarController()
        menuBar.onOpenPermissionSettings = { [weak self] permission in
            self?.handlePermissionRecovery(permission)
        }
        menuBar.setup()
        menuBar.updatePermissionState(state, previewMode: SwitchBladeSettings.shared.previewMode)
        store.onOpenSettings = { [weak menuBar] in
            menuBar?.openSettings()
        }
        self.menuBarController = menuBar

        installLifecycleObservers()
        startLifecycle()
    }

    /// Restores ranks handed over by the previous instance, then reports
    /// readiness for `build-app.sh` now that the tap, hotkeys and observers run.
    private func startLifecycle() {
        guard let lifecycle else { return }
        lifecycle.isIdle = { [weak self] in self?.store.isIdleForRelaunch ?? false }
        lifecycle.windowsForHandoff = { [weak self] in self?.windowCatalog.rememberedWindows ?? [] }
        lifecycle.ranksForHandoff = { [weak self] in self?.store.relaunchRanks() ?? [] }
        lifecycle.onReplacementDetected = { [weak self] in
            self?.menuBarController?.showRestartRequired { [weak lifecycle] in lifecycle?.restartFromMenu() }
        }
        let taken = InstanceLifecycle.takeHandoff(paths: .standard)
        windowCatalog.mergeRememberedWindows(taken.windows)
        let restored = store.applyRelaunchRanks(taken.entries)
        PerformanceDiagnostics.record("lifecycle_launch_ready", fields: [
            "handoff_rejection": .string(taken.rejection?.rawValue ?? "none"),
            "restored_windows": .int(taken.windows.count),
            "restored_ranks": .int(restored),
            "ready_marker": .bool(lifecycle.writeReadyMarker(handoffReceipt: taken.receipt))
        ])
        lifecycle.startMonitoring()
    }

    public func applicationWillTerminate(_ notification: Notification) {
        lifecycle?.writeHandoff()
        appTerminationRefreshTask?.cancel()
        captureLifecycleTask?.cancel()
        spaceLifecycleTask?.cancel()
        hotkeyMonitor?.stop()
        if let responsivenessActivity {
            ProcessInfo.processInfo.endActivity(responsivenessActivity)
            self.responsivenessActivity = nil
        }
        for (center, observer) in lifecycleObservers {
            center.removeObserver(observer)
        }
        lifecycleObservers.removeAll()
    }

    public func applicationDidBecomeActive(_ notification: Notification) {
        // Only refresh state display — do NOT re-request permissions here,
        // that causes repeated OS prompts whenever the app comes to front.
        let state = permissionService.currentState()
        if state.hasScreenRecording,
           !lastKnownHadScreenRecording,
           SwitchBladeSettings.shared.previewMode != .iconsOnly {
            // Screen Recording was just granted mid-session. Warm SCKit now so
            // the next Cmd+Tab is hot. The explicit refresh bypasses the 60 s
            // failure cooldown, so any earlier-failed refresh (e.g. denied at
            // launch) is healed too.
            Logger.capture.info("Screen Recording newly granted — warming SCKit cache")
            Task { @MainActor [weak self] in
                await self?.warmCaptureCaches(context: "screen recording granted", allPreviews: true)
            }
        }
        lastKnownHadScreenRecording = state.hasScreenRecording
        refreshPermissionSurfaces(using: state)
        hotkeyMonitor?.start()
    }

    public func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        // Repeated Launch Services opens leave the agent quiet. Settings are
        // opened only by the explicit menu action.
        return false
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Closing preferences leaves the status item and hotkey service running.
        return false
    }

    private func handlePermissionRecovery(_ permission: PermissionKind) {
        permissionService.request(permission)
        // The OS prompt may be suppressed after an earlier denial. This action
        // is explicitly labelled as opening System Settings, so always do so for
        // both permissions instead of relying on a prompt that may not appear.
        NSWorkspace.shared.open(permission.settingsURL)
    }

    private func refreshPermissionSurfaces(using state: PermissionState? = nil) {
        let current = state ?? permissionService.currentState()
        let storeStateChanged = store.refreshPermissionState(current)
        menuBarController?.updatePermissionState(
            current,
            previewMode: SwitchBladeSettings.shared.previewMode
        )
        if storeStateChanged {
            panelController?.permissionStateDidChange()
        }
    }

    private func installLifecycleObservers() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        lifecycleObservers.append((
            workspaceCenter,
            workspaceCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.spaceLifecycleTask?.cancel()
                    self.spaceLifecycleTask = Task { @MainActor [weak self] in
                        guard let self else { return }
                        await self.store.handleActiveSpaceChange()
                        guard !Task.isCancelled else { return }
                        await self.warmCaptureCaches(context: "active space changed")
                    }
                }
            }
        ))
        lifecycleObservers.append((
            workspaceCenter,
            workspaceCenter.addObserver(
                forName: NSWorkspace.didTerminateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                let pid = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?
                    .processIdentifier
                MainActor.assumeIsolated {
                    self?.handleApplicationTerminated(pid: pid)
                }
            }
        ))
        lifecycleObservers.append((
            workspaceCenter,
            workspaceCenter.addObserver(
                forName: NSWorkspace.willSleepNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleCaptureContentInvalidation(reason: "system will sleep", warmAfter: false)
                }
            }
        ))
        lifecycleObservers.append((
            workspaceCenter,
            workspaceCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.panelController?.invalidateLayoutCache(reason: "system did wake")
                    self?.handleCaptureContentInvalidation(reason: "system did wake", warmAfter: true)
                }
            }
        ))

        let defaultCenter = NotificationCenter.default
        lifecycleObservers.append((
            defaultCenter,
            defaultCenter.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.panelController?.invalidateLayoutCache(reason: "screen parameters changed")
                    self?.handleCaptureContentInvalidation(reason: "screen parameters changed", warmAfter: true)
                }
            }
        ))
    }

    // Sleep drops the cache; wake and screen changes also re-warm because the
    // user's next action is typically Cmd+Tab and an empty cache there means a
    // visible cold-open delay. Sleep alone skips the warm — the system is on
    // its way down and warming would just be wasted work.
    private func handleCaptureContentInvalidation(reason: String, warmAfter: Bool) {
        Logger.capture.notice("Handling capture lifecycle event: \(reason, privacy: .public)")
        captureLifecycleTask?.cancel()
        captureLifecycleTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.store.invalidateCaptureCache(reason: reason)
            guard !Task.isCancelled, warmAfter else { return }
            await self.warmCaptureCaches(context: reason)
        }
    }

    private func handleApplicationTerminated(pid: pid_t?) {
        guard pid != getpid() else { return }

        appTerminationRefreshTask?.cancel()
        appTerminationRefreshTask = Task { @MainActor [weak self] in
            // Coalesce rapid helper-process exits into one SCKit refresh.
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard let self, !Task.isCancelled else { return }

            let reason = pid.map { "application terminated pid=\($0)" } ?? "application terminated"
            Logger.capture.notice("Handling capture lifecycle event: \(reason, privacy: .public)")
            await self.windowCatalog.invalidateAndRefreshContentCache(
                reason: reason,
                context: "application terminated"
            )
            self.store.scheduleOpenItemsCacheWarmup(context: "application terminated")
            self.store.schedulePreviewCacheWarmup(context: "application terminated")
        }
    }

    /// `allPreviews` after launch: the in-memory preview cache starts empty
    /// (also after every relaunch by `build-app.sh`), so warm every window in
    /// scope instead of the routine four.
    private func warmCaptureCaches(context: String, allPreviews: Bool = false) async {
        store.scheduleOpenItemsCacheWarmup(context: context)
        await windowCatalog.refreshContentCache(context: context)
        store.schedulePreviewCacheWarmup(context: context, limit: allPreviews ? nil : 4)
    }
}
