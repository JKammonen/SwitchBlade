import Foundation
import os.log

/// macOS sometimes returns from `NSApp.activate` + `makeKeyAndOrderFront`
/// without actually granting key-window status to an accessory app, most often
/// after a long idle pause when the previously frontmost app refuses to yield.
/// The panel renders, but local NSEvent monitors (Enter, arrow keys, hover)
/// never fire, while the global CGEventTap for Cmd+Tab keeps working.
///
/// Retries once after 150 ms. A panel that lost key status because a window
/// action already activated its target must not retry: that would pull the
/// keyboard back to SwitchBlade just before the panel closes. An action that
/// leaves the panel open asks for focus again through `takeFocus`.
@MainActor
final class KeyWindowVerifier {
    private let delayNanoseconds: UInt64
    private let needsKey: () -> Bool
    private let mayTakeFocus: () -> Bool
    private let makeKey: () -> Void
    private var task: Task<Void, Never>?

    init(
        delayNanoseconds: UInt64 = 150_000_000,
        needsKey: @escaping () -> Bool,
        mayTakeFocus: @escaping () -> Bool,
        makeKey: @escaping () -> Void
    ) {
        self.delayNanoseconds = delayNanoseconds
        self.needsKey = needsKey
        self.mayTakeFocus = mayTakeFocus
        self.makeKey = makeKey
    }

    func schedule() {
        task?.cancel()
        let delay = delayNanoseconds
        task = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard let self, !Task.isCancelled, self.needsKey() else { return }
            guard self.mayTakeFocus() else {
                PerformanceDiagnostics.record("panel_key_retry", fields: ["outcome": .string("skipped-action-in-flight")])
                return
            }
            Logger.switcher.notice(
                "Panel not key after show, retrying activation (likely accessory-activation stall after idle)"
            )
            PerformanceDiagnostics.record("panel_key_retry", fields: ["outcome": .string("retried")])
            self.makeKey()

            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled, self.needsKey() else { return }
            Logger.switcher.notice(
                "Panel still not key after retry; local input (Enter, hover, click) may be lost until macOS reassigns key status"
            )
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}
