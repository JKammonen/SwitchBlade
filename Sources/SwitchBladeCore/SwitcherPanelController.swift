import AppKit
import os.log
import QuartzCore
import SwiftUI

@MainActor
final class SwitcherPanelController {
    private let panel: SwitcherPanel
    private let hostingView: NSHostingView<SwitcherView>
    private weak var store: SwitcherStore?
    // CAShapeLayer mask is the only reliable way to get antialiased transparent
    // corners on macOS. clipShape/RoundedRectangle in SwiftUI uses a CGContext
    // software mask whose edges aren't composited cleanly against a clear window.
    private let cardMaskLayer = CAShapeLayer()

    // Card insets come from the shared layout calculator so the mask, the panel
    // size math, and SwitcherView padding all use the same numbers.
    private let cardMarginX = SwitcherLayoutCalculator.cardMarginX
    private let cardMarginY = SwitcherLayoutCalculator.cardMarginY
    private let cardCornerRadius: CGFloat = 20
    private struct CachedPanelLayout {
        let itemCount: Int
        let screenFrame: CGRect
        let visibleFrame: CGRect
        let tileMinWidth: CGFloat
        let selectorWidthFraction: CGFloat
        let tileAspectRatio: CGFloat
        let showsPermissionFooter: Bool
        let panelFrame: CGRect
        let columns: Int
        let tileWidth: CGFloat

        func matches(
            itemCount: Int,
            mouseLocation: CGPoint,
            tileMinWidth: CGFloat,
            selectorWidthFraction: CGFloat,
            tileAspectRatio: CGFloat,
            showsPermissionFooter: Bool
        ) -> Bool {
            self.itemCount == itemCount
                && screenFrame.contains(mouseLocation)
                && abs(self.tileMinWidth - tileMinWidth) < 0.5
                && abs(self.selectorWidthFraction - selectorWidthFraction) < 0.001
                && abs(self.tileAspectRatio - tileAspectRatio) < 0.001
                && self.showsPermissionFooter == showsPermissionFooter
        }
    }

    private struct PanelSizingMetrics {
        let totalMs: Double
        let screenMs: Double
        let calcMs: Double
        let setFrameMs: Double
        let maskMs: Double
        let cacheHit: Bool
    }

    /// The panel was opened while the user was in a SwitchBlade window.
    private var openedFromOwnWindow = false
    private var cachedLayout: CachedPanelLayout?

    /// Set by the owner (AppDelegate) so the store can cancel without this class
    /// needing a direct store reference.
    var onClickOutside: ((ClickOutsideMonitor.ClickOrigin) -> Void)? {
        didSet { clickMonitor.onClickOutside = onClickOutside }
    }
    private let clickMonitor: ClickOutsideMonitor
    private lazy var keyWindowVerifier = KeyWindowVerifier(
        needsKey: { [weak self] in self.map { $0.panel.isVisible && !$0.panel.isKeyWindow } ?? false },
        mayTakeFocus: { [weak self] in self?.store?.panelMayTakeFocus ?? false },
        makeKey: { [weak self] in self?.makePanelKey() }
    )

#if DEBUG
    /// Test-only view into the constructed panel so the AppKit wiring (masked
    /// hosting content view, transparency, window level) can be asserted without
    /// exposing internals. Excluded from the shipped app — `build-app.sh` builds
    /// `-c release`, where DEBUG is undefined.
    struct ConstructionProbe {
        let contentViewIsHostingView: Bool
        let hasCardMask: Bool
        let panelLevel: NSWindow.Level
        let panelIsOpaque: Bool
        let panelFrame: CGRect
        let accessibilityRole: NSAccessibility.Role?
        let accessibilitySubrole: NSAccessibility.Subrole?
    }

    var constructionProbe: ConstructionProbe {
        ConstructionProbe(
            contentViewIsHostingView: panel.contentView === hostingView,
            hasCardMask: hostingView.layer?.mask === cardMaskLayer,
            panelLevel: panel.level,
            panelIsOpaque: panel.isOpaque,
            panelFrame: panel.frame,
            accessibilityRole: panel.accessibilityRole(),
            accessibilitySubrole: panel.accessibilitySubrole()
        )
    }
#endif

    init(store: SwitcherStore) {
        self.store = store
        panel = SwitcherPanel(
            contentRect: NSRect(origin: .zero, size: CGSize(width: 1200, height: 800)),
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.level = .statusBar
        panel.animationBehavior = .none
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.setAccessibilityRole(.window)
        panel.setAccessibilitySubrole(.floatingWindow)
        panel.setAccessibilityLabel(L10n.tr(.accessibilitySwitcherPanelLabel))

        hostingView = NSHostingView(rootView: SwitcherView(store: store))
        hostingView.wantsLayer = true
        hostingView.layer?.isOpaque = false
        hostingView.layer?.backgroundColor = .clear
        // CAShapeLayer mask: GPU-composited, properly antialiased alpha at edges.
        // allowsEdgeAntialiasing = true ensures the mask edge is subpixel-smooth.
        // Updated in sizeAndCenter every time the panel is resized.
        cardMaskLayer.allowsEdgeAntialiasing = true
        hostingView.layer?.mask = cardMaskLayer
        panel.contentView = hostingView

        // Card frame provider closes over `panel` and the margin constants so
        // ClickOutsideMonitor can ask for an up-to-date rect after resize.
        let cardMarginX = self.cardMarginX
        let cardMarginY = self.cardMarginY
        let panelRef = panel
        clickMonitor = ClickOutsideMonitor(panel: panel) {
            CGRect(
                x: cardMarginX,
                y: cardMarginY,
                width: panelRef.frame.width - cardMarginX * 2,
                height: panelRef.frame.height - cardMarginY * 2
            )
        }

        // Force SwiftUI to build the initial view tree off-screen so the first
        // user-visible show isn't paying the ~30–100ms first-render cost.
        hostingView.layoutSubtreeIfNeeded()
    }

    func show(itemCount: Int) {
        let start = Date()
        if !panel.isVisible {
            openedFromOwnWindow = NSApp.isActive && NSApp.keyWindow?.styleMask.contains(.titled) == true
        }
        let sizing = sizeAndCenter(itemCount: itemCount)
        // Ensure SwiftUI has laid out the current store state before the
        // transparent panel becomes visible.
        let layoutStart = Date()
        hostingView.needsLayout = true
        hostingView.layoutSubtreeIfNeeded()
        let layoutEnd = Date()
        let orderStart = Date()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        panel.alphaValue = 1
        hostingView.layer?.opacity = 1
        cardMaskLayer.opacity = 1
        CATransaction.commit()
        makePanelKey()
        clickMonitor.start()
        let orderEnd = Date()

        keyWindowVerifier.schedule()

        let ms = Date().timeIntervalSince(start) * 1000
        let layoutMs = layoutEnd.timeIntervalSince(layoutStart) * 1000
        let orderMs = orderEnd.timeIntervalSince(orderStart) * 1000
        PerformanceDiagnostics.record(
            "panel_show",
            fields: [
                "item_count": .int(itemCount),
                "layout_ms": .double(layoutMs),
                "milliseconds": .double(ms),
                "order_ms": .double(orderMs),
                "size_cache_hit": .bool(sizing.cacheHit),
                "size_calc_ms": .double(sizing.calcMs),
                "size_mask_ms": .double(sizing.maskMs),
                "size_ms": .double(sizing.totalMs),
                "size_screen_ms": .double(sizing.screenMs),
                "size_set_frame_ms": .double(sizing.setFrameMs)
            ]
        )
        Logger.switcher.notice(
            "Panel show: \(ms, format: .fixed(precision: 1), privacy: .public) ms for \(itemCount, privacy: .public) items; size=\(sizing.totalMs, format: .fixed(precision: 1), privacy: .public), sizeCache=\(sizing.cacheHit, privacy: .public), layout=\(layoutMs, format: .fixed(precision: 1), privacy: .public), order=\(orderMs, format: .fixed(precision: 1), privacy: .public)"
        )
    }

    func invalidateLayoutCache(reason: String) {
        cachedLayout = nil
        Logger.switcher.info("Panel layout cache invalidated: \(reason, privacy: .public)")
    }

    /// Permission state can change while the panel is already visible. Re-size
    /// immediately so adding/removing the fixed footer never steals grid height
    /// or leaves stale blank space until the next invocation.
    func permissionStateDidChange() {
        cachedLayout = nil
        _ = sizeAndCenter(itemCount: store?.items.count ?? 0)
        hostingView.needsLayout = true
        hostingView.layoutSubtreeIfNeeded()
    }

    func prepare(itemCount: Int) {
        _ = sizeAndCenter(itemCount: itemCount)
        hostingView.needsLayout = true
        hostingView.layoutSubtreeIfNeeded()
    }

    /// Takes key status back after a window action left the panel open, for
    /// example a failed switch that had already activated the target app.
    func takeFocus() {
        guard panel.isVisible else { return }
        makePanelKey()
        keyWindowVerifier.schedule()
    }

    private func makePanelKey() {
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    /// Hands activation back when the panel closed without a switch. Does
    /// nothing if another app is already active, or if the user was in a
    /// SwitchBlade window such as settings; that window gets the keyboard back.
    func returnFocus(to pid: pid_t) -> Bool {
        guard NSApp.isActive, !openedFromOwnWindow,
              let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return false }
        let accepted = app.activate(options: [])
        PerformanceDiagnostics.record("focus_return", fields: [
            "pid": .int(Int(pid)), "accepted": .bool(accepted)
        ])
        return accepted
    }

    func hide() {
        let panelWasVisible = panel.isVisible
        keyWindowVerifier.cancel()
        let start = Date()
        let clickMonitorStart = Date()
        clickMonitor.stop()
        let clickMonitorMs = Date().timeIntervalSince(clickMonitorStart) * 1000
        let transactionStart = Date()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        panel.alphaValue = 0
        hostingView.layer?.opacity = 0
        cardMaskLayer.opacity = 0
        CATransaction.commit()
        let transactionMs = Date().timeIntervalSince(transactionStart) * 1000
        let orderOutStart = Date()
        panel.orderOut(nil)
        let orderOutMs = Date().timeIntervalSince(orderOutStart) * 1000
        let flushStart = Date()
        CATransaction.flush()
        let flushMs = Date().timeIntervalSince(flushStart) * 1000

        let ms = Date().timeIntervalSince(start) * 1000
        PerformanceDiagnostics.record(
            "panel_hide",
            fields: [
                "click_monitor_ms": .double(clickMonitorMs),
                "flush_ms": .double(flushMs),
                "milliseconds": .double(ms),
                "order_out_ms": .double(orderOutMs),
                "transaction_ms": .double(transactionMs),
                "was_visible": .bool(panelWasVisible)
            ]
        )
        if ms > 20 {
            Logger.switcher.notice(
                "Panel hide slow: \(ms, format: .fixed(precision: 1), privacy: .public) ms; clickMonitor=\(clickMonitorMs, format: .fixed(precision: 1), privacy: .public), transaction=\(transactionMs, format: .fixed(precision: 1), privacy: .public), orderOut=\(orderOutMs, format: .fixed(precision: 1), privacy: .public), flush=\(flushMs, format: .fixed(precision: 1), privacy: .public)"
            )
        }
    }

    private func sizeAndCenter(itemCount: Int) -> PanelSizingMetrics {
        let start = Date()
        let tileMinWidth = SwitchBladeSettings.shared.tileMinWidth
        let selectorWidthFraction = SwitchBladeSettings.shared.selectorWidthFraction
        let tileAspectRatio = SwitcherLayout.tileAspectRatio
        let showsPermissionFooter = store?.primaryMissingPermission != nil
        let mouseLocation = NSEvent.mouseLocation

        if let cachedLayout,
           cachedLayout.matches(
               itemCount: itemCount,
               mouseLocation: mouseLocation,
               tileMinWidth: tileMinWidth,
               selectorWidthFraction: selectorWidthFraction,
               tileAspectRatio: tileAspectRatio,
               showsPermissionFooter: showsPermissionFooter
           ),
           framesApproximatelyEqual(panel.frame, cachedLayout.panelFrame) {
            store?.updatePanelLayout(columns: cachedLayout.columns, tileWidth: cachedLayout.tileWidth)
            return PanelSizingMetrics(
                totalMs: Date().timeIntervalSince(start) * 1000,
                screenMs: 0,
                calcMs: 0,
                setFrameMs: 0,
                maskMs: 0,
                cacheHit: true
            )
        }

        let screenStart = Date()
        let geometry = cachedLayout.flatMap { cached -> (screenFrame: CGRect, visibleFrame: CGRect)? in
            guard cached.screenFrame.contains(mouseLocation) else { return nil }
            return (cached.screenFrame, cached.visibleFrame)
        } ?? activeScreenGeometry()
        let screenMs = Date().timeIntervalSince(screenStart) * 1000
        guard let geometry else {
            return PanelSizingMetrics(
                totalMs: Date().timeIntervalSince(start) * 1000,
                screenMs: screenMs,
                calcMs: 0,
                setFrameMs: 0,
                maskMs: 0,
                cacheHit: false
            )
        }

        let calcStart = Date()
        let result = SwitcherLayoutCalculator.calculate(.init(
            visibleFrame: geometry.visibleFrame,
            tileMinWidth: tileMinWidth,
            itemCount: itemCount,
            tileAspectRatio: tileAspectRatio,
            selectorWidthFraction: selectorWidthFraction,
            showsPermissionFooter: showsPermissionFooter
        ))
        let calcMs = Date().timeIntervalSince(calcStart) * 1000
        store?.updatePanelLayout(columns: result.columns, tileWidth: result.tileWidth)

        let setFrameStart = Date()
        if !framesApproximatelyEqual(panel.frame, result.panelFrame) {
            panel.setFrame(result.panelFrame, display: false, animate: false)
        }
        let setFrameMs = Date().timeIntervalSince(setFrameStart) * 1000

        let maskStart = Date()
        updateCardMask(panelWidth: result.panelFrame.width,
                       panelHeight: result.panelFrame.height)
        let maskMs = Date().timeIntervalSince(maskStart) * 1000

        cachedLayout = CachedPanelLayout(
            itemCount: itemCount,
            screenFrame: geometry.screenFrame,
            visibleFrame: geometry.visibleFrame,
            tileMinWidth: tileMinWidth,
            selectorWidthFraction: selectorWidthFraction,
            tileAspectRatio: tileAspectRatio,
            showsPermissionFooter: showsPermissionFooter,
            panelFrame: result.panelFrame,
            columns: result.columns,
            tileWidth: result.tileWidth
        )

        return PanelSizingMetrics(
            totalMs: Date().timeIntervalSince(start) * 1000,
            screenMs: screenMs,
            calcMs: calcMs,
            setFrameMs: setFrameMs,
            maskMs: maskMs,
            cacheHit: false
        )
    }

    /// Screen the panel should appear on. Priority:
    /// 1. The screen currently containing the mouse cursor — matches user
    ///    intent when they trigger Cmd+Tab while looking at a secondary display.
    /// 2. NSApp.keyWindow's screen — fallback when the cursor is off-screen.
    /// 3. NSScreen.main — last resort.
    private func activeScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        if let hit = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) {
            return hit
        }
        if let keyScreen = NSApp.keyWindow?.screen {
            return keyScreen
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private func activeScreenGeometry() -> (screenFrame: CGRect, visibleFrame: CGRect)? {
        activeScreen().map { ($0.frame, $0.visibleFrame) }
    }

    private func framesApproximatelyEqual(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        abs(lhs.origin.x - rhs.origin.x) < 0.5
            && abs(lhs.origin.y - rhs.origin.y) < 0.5
            && abs(lhs.size.width - rhs.size.width) < 0.5
            && abs(lhs.size.height - rhs.size.height) < 0.5
    }

    /// Keeps the CAShapeLayer mask in sync with the panel size.
    /// The card rect is the panel bounds inset by cardMarginX/Y.
    private func updateCardMask(panelWidth: CGFloat, panelHeight: CGFloat) {
        let cardRect = CGRect(
            x: cardMarginX,
            y: cardMarginY,
            width: panelWidth  - cardMarginX * 2,
            height: panelHeight - cardMarginY * 2
        )
        cardMaskLayer.frame = CGRect(origin: .zero,
                                     size: CGSize(width: panelWidth, height: panelHeight))
        cardMaskLayer.path = CGPath(roundedRect: cardRect,
                                    cornerWidth: cardCornerRadius,
                                    cornerHeight: cardCornerRadius,
                                    transform: nil)
    }
}

private final class SwitcherPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}
