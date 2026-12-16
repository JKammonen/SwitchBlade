import AppKit

/// Immutable, image-free payload safe to send to an off-main AX worker.
/// NSImage-backed WindowItem stays on MainActor/UI paths.
struct WindowActionTarget: Identifiable, Equatable, Sendable {
    let windowID: CGWindowID
    let pid: pid_t
    let appName: String
    let title: String
    let bounds: CGRect
    let isFrontmostApp: Bool
    let isMinimized: Bool
    let bundleIdentifier: String?
    /// Process that owns the AX/WindowServer window when it differs from the
    /// regular application process (for example a nested renderer process).
    let windowOwnerPID: pid_t?
    /// Rows the switcher listed for this application when the action started.
    /// `nil` is unknown and treated like several rows: activating the app could
    /// then expose an unselected sibling.
    var applicationRowCount: Int? = nil
    /// Accessibility was not granted when the action started, so no window
    /// identity can be read and only app-level activation is possible.
    var accessibilityUnavailable = false
    var isOffSpaceSibling = false

    var id: CGWindowID { windowID }
    var windowProcessIdentifier: pid_t { windowOwnerPID ?? pid }
    var isApplicationFallback: Bool { SyntheticApplicationID.isSynthetic(windowID) }
}

struct WindowItem: Identifiable, Equatable {
    struct PreviewSource: Equatable, Sendable {
        let target: WindowActionTarget
        let canCapture: Bool
        let isTitleRedacted: Bool
    }

    let windowID: CGWindowID
    let pid: pid_t
    let appName: String
    let title: String
    let bounds: CGRect
    let isFrontmostApp: Bool
    let isMinimized: Bool
    let canCapturePreview: Bool
    let isTitleRedacted: Bool
    let preview: NSImage?
    let icon: NSImage?
    /// Bundle identifier of the owning application, when available. Used to
    /// rebuild the MRU ordering after an app restart (CGWindowIDs aren't
    /// stable across launches but bundle IDs are).
    let bundleIdentifier: String?
    /// Process that owns the concrete window. `pid` remains the regular host
    /// application so app-level ordering, activation, hide, and quit keep their
    /// existing semantics.
    let windowOwnerPID: pid_t?

    /// Exact preview source for cache lookup and validated launch capture. Never an action target.
    struct RetainedPreviewKey: Equatable, Sendable {
        let windowID: CGWindowID
        let ownerPID: pid_t
        let sourceSize: CGSize
    }
    var retainedPreviewKey: RetainedPreviewKey? = nil

    var id: CGWindowID { windowID }
    var windowProcessIdentifier: pid_t { windowOwnerPID ?? pid }
    var isApplicationFallback: Bool { SyntheticApplicationID.isSynthetic(windowID) }

    /// Synthetic application bounds describe neither the source aspect ratio
    /// nor its size. Keep preview geometry separate from activation geometry.
    var previewBounds: CGRect {
        guard isApplicationFallback, let key = retainedPreviewKey else { return bounds }
        return CGRect(origin: .zero, size: key.sourceSize)
    }

    var isOffSpaceSibling: Bool {
        guard !isApplicationFallback, !isMinimized, let key = retainedPreviewKey else { return false }
        return key.windowID == windowID && key.ownerPID == windowProcessIdentifier
    }

    var previewSource: PreviewSource {
        PreviewSource(target: withFrontmostState(false).actionTarget,
                      canCapture: canCapturePreview, isTitleRedacted: isTitleRedacted)
    }

    /// Every scanned fact except the rendered images. Equal IDs are not equal
    /// rows: a window can keep its ID while its title, owner or privacy state
    /// (`canCapturePreview`, `isTitleRedacted`) changes.
    func hasSameScannedState(as other: WindowItem) -> Bool {
        windowID == other.windowID && pid == other.pid && appName == other.appName
            && title == other.title && bounds == other.bounds && isFrontmostApp == other.isFrontmostApp
            && isMinimized == other.isMinimized && canCapturePreview == other.canCapturePreview
            && isTitleRedacted == other.isTitleRedacted && bundleIdentifier == other.bundleIdentifier
            && windowOwnerPID == other.windowOwnerPID && retainedPreviewKey == other.retainedPreviewKey
    }

    var displayTitle: String {
        isTitleRedacted || title.isEmpty ? appName : title
    }

    var subtitle: String {
        if isApplicationFallback {
            return L10n.tr(.windowStateApplication)
        }
        return isTitleRedacted || title.isEmpty ? "App" : appName
    }

    var actionTarget: WindowActionTarget {
        WindowActionTarget(
            windowID: windowID,
            pid: pid,
            appName: appName,
            title: title,
            bounds: bounds,
            isFrontmostApp: isFrontmostApp,
            isMinimized: isMinimized,
            bundleIdentifier: bundleIdentifier,
            windowOwnerPID: windowOwnerPID,
            isOffSpaceSibling: isOffSpaceSibling
        )
    }

    func withPreview(_ preview: NSImage?) -> Self {
        WindowItem(
            windowID: windowID,
            pid: pid,
            appName: appName,
            title: title,
            bounds: bounds,
            isFrontmostApp: isFrontmostApp,
            isMinimized: isMinimized,
            canCapturePreview: canCapturePreview,
            isTitleRedacted: isTitleRedacted,
            preview: preview,
            icon: icon,
            bundleIdentifier: bundleIdentifier,
            windowOwnerPID: windowOwnerPID,
            retainedPreviewKey: retainedPreviewKey
        )
    }

    func withFrontmostState(_ isFrontmostApp: Bool) -> Self {
        WindowItem(
            windowID: windowID,
            pid: pid,
            appName: appName,
            title: title,
            bounds: bounds,
            isFrontmostApp: isFrontmostApp,
            isMinimized: isMinimized,
            canCapturePreview: canCapturePreview,
            isTitleRedacted: isTitleRedacted,
            preview: preview,
            icon: icon,
            bundleIdentifier: bundleIdentifier,
            windowOwnerPID: windowOwnerPID,
            retainedPreviewKey: retainedPreviewKey
        )
    }
}
