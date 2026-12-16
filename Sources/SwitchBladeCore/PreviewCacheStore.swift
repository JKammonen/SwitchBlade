import AppKit
import CoreGraphics

enum PreviewFrameQuality: Sendable, Equatable {
    case usable
    case mostlyWhite
    case uniformlyBlack
    case fullyTransparent
}

struct PreviewFrameClassifications: Sendable {
    var fullyTransparentIDs: Set<CGWindowID> = []
    var mostlyWhiteIDs: Set<CGWindowID> = []
    var uniformlyBlackIDs: Set<CGWindowID> = []

    func quality(for windowID: CGWindowID) -> PreviewFrameQuality {
        if fullyTransparentIDs.contains(windowID) { return .fullyTransparent }
        if uniformlyBlackIDs.contains(windowID) { return .uniformlyBlack }
        if mostlyWhiteIDs.contains(windowID) { return .mostlyWhite }
        return .usable
    }
}

/// Multi-key preview cache:
/// 1. Primary key — CGWindowID. Hits when the window is still alive and its
///    bounds haven't drifted from the cached snapshot.
/// 2. Fallback key — "pid::displayTitle" signature. Hits when the windowID
///    changed (window recreated, e.g. after a doc reload) but the same
///    process is still showing the same title; bounds may differ.
/// 3. Narrow app-process fallback. If an app currently has exactly one live
///    window, a recreated window in the same process can reuse that process's
///    last preview even when both ID and title changed.
/// 4. Retained exact signature for minimized AX rows. Visible-only snapshots
///    prune normal live keys once a window is minimized, but a recent
///    pid+bundle/title match can still safely show the last real preview.
///
/// Kept off SwitcherStore so the storage logic can be reasoned about in
/// isolation; the store just feeds it the live items + fresh captures and
/// reads back hydrated items.
@MainActor
final class PreviewCacheStore {
    private var byID: LRUDictionary<CGWindowID, CachedPreview>
    private var bySignature: LRUDictionary<String, CachedPreview>
    private var byAppProcessIdentity: LRUDictionary<String, CachedPreview>
    private var byRecentlySeenWindowIdentity: LRUDictionary<String, CachedPreview>
    private var byRecentlySeenSignature: LRUDictionary<String, CachedPreview>
    /// Bounded history prevents partial snapshots from forgetting title collisions.
    private var ambiguousSignatures: LRUDictionary<String, Date>
    // Empty capture can be intentional content protection. Suppress embedded
    // stale images too, until fresh visible pixels are accepted for this ID.
    private var transparentWindowIDs: LRUDictionary<CGWindowID, Bool>
    /// Consecutive white captures are deferred once, then accepted as content.
    private var whiteDeferredIDs: Set<CGWindowID> = []
    private let retainedPreviewMaxAge: TimeInterval
    private let now: () -> Date

    init(
        capacity: Int = 40,
        retainedPreviewMaxAge: TimeInterval = 300,
        now: @escaping () -> Date = Date.init
    ) {
        transparentWindowIDs = LRUDictionary(capacity: capacity)
        ambiguousSignatures = LRUDictionary(capacity: capacity)
        byID = LRUDictionary(capacity: capacity)
        bySignature = LRUDictionary(capacity: capacity)
        byAppProcessIdentity = LRUDictionary(capacity: capacity)
        byRecentlySeenWindowIdentity = LRUDictionary(capacity: capacity)
        byRecentlySeenSignature = LRUDictionary(capacity: capacity)
        self.retainedPreviewMaxAge = retainedPreviewMaxAge
        self.now = now
    }

    struct CachedPreview {
        let windowID: CGWindowID
        let image: NSImage
        let ownerPID: pid_t
        let bounds: CGRect
        let capturedAt: Date
    }

    /// Returns pixels authenticated by the current cache. An embedded preview
    /// alone is not evidence: its source may have been revoked or evicted.
    ///
    /// Stale-while-revalidate: a windowID hit returns its cached image even
    /// when bounds drifted (user resized the window). The fresh capture is
    /// still in flight and will replace this preview when it lands. The user
    /// sees an instant, slightly off-aspect preview instead of a blank tile
    /// for ~100 ms. Window IDs are stable for the lifetime of the window in
    /// macOS, so there's no risk of showing the wrong window's image.
    func hydrated(_ item: WindowItem, liveItems: [WindowItem]) -> WindowItem {
        if item.isApplicationFallback || item.isOffSpaceSibling {
            // Both kinds of off-Space rows require a freshly verified exact source.
            // Never infer a window from the application, title or embedded image.
            guard !item.isTitleRedacted, let key = item.retainedPreviewKey,
                  transparentWindowIDs[key.windowID] != true,
                  let cached = byID[key.windowID], cached.ownerPID == key.ownerPID else {
                return item.withPreview(nil)
            }
            return item.withPreview(cached.image)
        }
        // A visible non-capturable window (sharingState 0, allowed only for
        // Teams or AX-verified Outlook) must not show pixels captured while it was still shareable.
        // Minimized rows are never live-capturable; their privacy gate is the
        // title redaction above, and retained previews stay valid for them.
        guard transparentWindowIDs[item.windowID] != true,
              !item.isTitleRedacted,
              item.canCapturePreview || Self.minimizedRowMayShowRetainedPixels(item) else {
            return item.withPreview(nil)
        }
        // Concrete pixels outlive snapshots that omit the window (other Space,
        // fullscreen app, current-app scope); see `record`.
        if let cached = byID[item.windowID], cached.ownerPID == item.windowProcessIdentifier {
            return item.withPreview(cached.image)
        }
        if item.isMinimized,
           let cached = byRecentlySeenWindowIdentity[windowIdentity(for: item)],
           isFreshEnough(cached) {
            return item.withPreview(cached.image)
        }
        let itemSignature = signature(for: item)
        let allowsIdentityFallback = !hasRecentAmbiguity(item)
        if allowsIdentityFallback, liveItems.filter({ signature(for: $0) == itemSignature }).count == 1,
           let cached = bySignature[itemSignature] {
            return item.withPreview(cached.image)
        }
        let exactSignature = recentSignature(for: item)
        if allowsIdentityFallback, item.isMinimized,
           liveItems.filter({ recentSignature(for: $0) == exactSignature }).count == 1,
           let cached = byRecentlySeenSignature[exactSignature],
           isFreshEnough(cached) {
            return item.withPreview(cached.image)
        }
        let identity = appIdentity(for: item)
        if allowsIdentityFallback, liveItems.filter({ appIdentity(for: $0) == identity }).count == 1,
           let cached = byAppProcessIdentity[appProcessIdentity(for: item)],
           isFreshEnough(cached) {
            return item.withPreview(cached.image)
        }
        // Old WindowItems can outlive both captures and bounded protection
        // history. A cache miss must never resurrect their embedded pixels.
        return item.withPreview(nil)
    }

    /// A minimized row is never live-capturable. A concrete (WindowServer-ID)
    /// minimized row reports `canCapturePreview == false` only when its
    /// matched window has sharingState 0 (redacted Outlook is gated above),
    /// i.e. Teams that stopped sharing: it must not show older pixels. A
    /// synthetic row has no matched sharing state; Teams is the only listable
    /// sharingState-0 app with a shown title, so synthetic Teams rows get none.
    static func minimizedRowMayShowRetainedPixels(_ item: WindowItem) -> Bool {
        guard item.isMinimized, SyntheticWindowID.isSynthetic(item.windowID) else { return false }
        return !WindowSharingPolicy.isMicrosoftTeams(appName: item.appName, bundleIdentifier: item.bundleIdentifier)
    }

    /// Records fresh previews and prunes the cross-ID aliases of anything not
    /// in `liveItems`. Returns the accepted previews so callers don't
    /// immediately paint captures we intentionally rejected.
    ///
    /// Concrete window-ID pixels are not pruned by absence: a snapshot covers
    /// only the current Space (or app), so a window missing from it is not
    /// proof that it closed. They are bounded by the LRU `capacity` and are
    /// hydrated only for the same ID and owner in a fresh snapshot, through the
    /// same privacy gates.
    /// `classifications`, when supplied, contains frame-quality results already
    /// decoded off the main thread. Production passes it so pixel inspection
    /// doesn't run on @MainActor during first paint; callers that omit it (tests)
    /// fall back to inline classification.
    @discardableResult
    func record(
        _ previews: [CGWindowID: NSImage],
        liveItems: [WindowItem],
        classifications: PreviewFrameClassifications? = nil,
        retainedOwners: [CGWindowID: pid_t] = [:]
    ) -> [CGWindowID: NSImage] {
        // A visible-only capture can omit a minimized same-title sibling.
        // Remember observed ambiguity across partial snapshots for a bounded time.
        let groups = Dictionary(grouping: liveItems, by: recentSignature(for:))
        for (key, group) in groups where group.count > 1 {
            ambiguousSignatures[key] = now()
            byRecentlySeenSignature[key] = nil
            for item in group { bySignature[signature(for: item)] = nil }
        }
        // Promote returning live entries before insertion can evict them.
        keepOnlyLive(liveItems, retainedIDs: Set(retainedOwners.keys))
        guard !previews.isEmpty else { return [:] }
        let itemsByID = Dictionary(liveItems.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
        let singleWindowAppIdentities = Self.singleWindowAppIdentities(in: liveItems, appIdentity: appIdentity(for:))
        var accepted: [CGWindowID: NSImage] = [:]
        for (windowID, image) in previews {
            let quality = classifications?.quality(for: windowID) ?? Self.frameQuality(image)
            let item = itemsByID[windowID]
            let retainedOwner = retainedOwners[windowID]
            guard item != nil || retainedOwner != nil else {
                // The row left `liveItems` while its capture was in flight. Its
                // concrete pixels are retained, so a protected-content signal
                // must still clear them.
                if quality == .fullyTransparent {
                    invalidateCapturedWindow(windowID)
                    transparentWindowIDs[windowID] = true
                }
                continue
            }
            if quality == .fullyTransparent {
                // Outlook can return transparent pixels while showing protected
                // mail. Do not retain or resurrect the previous window content.
                invalidateCapturedWindow(windowID)
                if let item { invalidate([item]) }
                transparentWindowIDs[windowID] = true
                continue
            }
            if quality == .uniformlyBlack {
                // SCKit can occasionally report success with a fully black frame.
                // Never let that frame replace a known-good stale preview or become
                // the cached result that keeps the tile black across later opens.
                whiteDeferredIDs.remove(windowID)
                continue
            }
            if quality == .mostlyWhite {
                // A mostly-white frame is usually a transient blank: a window
                // still loading, or a cold SCKit pipeline returning an empty
                // frame. But it can also be genuinely white content (a blank
                // doc, a light web page). Distinguish the two by persistence —
                // never overwrite an existing good preview, defer the FIRST
                // white sighting, and accept the SECOND consecutive white
                // capture as real content. A glitch rarely repeats identically;
                // real white content reproduces every capture, so a white window
                // stops being a permanent icon placeholder after one extra open
                // instead of re-capturing forever.
                if whiteDeferredIDs.insert(windowID).inserted {
                    continue
                }
            } else {
                whiteDeferredIDs.remove(windowID)
            }
            whiteDeferredIDs.remove(windowID)
            transparentWindowIDs[windowID] = nil
            if let retainedOwner {
                // A fallback has no document identity. Do not populate app or title aliases.
                byID[windowID] = CachedPreview(windowID: windowID, image: image, ownerPID: retainedOwner,
                                               bounds: .zero, capturedAt: now())
                accepted[windowID] = image
                continue
            }
            guard let item else { continue }
            let cached = CachedPreview(windowID: windowID, image: image, ownerPID: item.windowProcessIdentifier,
                bounds: item.bounds, capturedAt: now())
            byID[windowID] = cached
            byRecentlySeenWindowIdentity[windowIdentity(for: item)] = cached
            if !hasRecentAmbiguity(item) {
                bySignature[signature(for: item)] = cached
                byRecentlySeenSignature[recentSignature(for: item)] = cached
            }
            if !hasRecentAmbiguity(item), singleWindowAppIdentities.contains(appIdentity(for: item)) {
                byAppProcessIdentity[appProcessIdentity(for: item)] = cached
            }
            accepted[windowID] = image
        }
        return accepted
    }

    /// A late protected frame has no live row from which to reconstruct aliases.
    /// Track capture provenance so every alias of that frame can still be revoked.
    private func invalidateCapturedWindow(_ windowID: CGWindowID) {
        byID[windowID] = nil
        Self.removeCaptures(of: windowID, from: &bySignature)
        Self.removeCaptures(of: windowID, from: &byRecentlySeenWindowIdentity)
        Self.removeCaptures(of: windowID, from: &byRecentlySeenSignature)
        Self.removeCaptures(of: windowID, from: &byAppProcessIdentity)
        whiteDeferredIDs.remove(windowID)
    }

    private static func removeCaptures(of windowID: CGWindowID, from cache: inout LRUDictionary<String, CachedPreview>) {
        let keys = Set(cache.keysInOrder.filter { cache[$0]?.windowID == windowID })
        cache.removeAll { keys.contains($0) }
    }

    /// Drops cached previews for the given concrete windows/app identities.
    /// Used when an app moved to the background and its last live capture is no
    /// longer trustworthy (for example a browser tab changed while the app was
    /// frontmost). The next switcher open may show an icon briefly, but it must
    /// not keep replaying the wrong old preview across multiple opens.
    func invalidate(_ items: [WindowItem]) {
        guard !items.isEmpty else { return }
        let windowIDs = Set(items.map(\.windowID))
        let signatures = Set(items.map(signature(for:)))
        let windowIdentities = Set(items.map(windowIdentity(for:)))
        let recentSignatures = Set(items.map(recentSignature(for:)))
        let appProcessIdentities = Set(items.map(appProcessIdentity(for:)))
        byID.removeAll { windowIDs.contains($0) }
        bySignature.removeAll { signatures.contains($0) }
        byRecentlySeenWindowIdentity.removeAll { windowIdentities.contains($0) }
        byRecentlySeenSignature.removeAll { recentSignatures.contains($0) }
        byAppProcessIdentity.removeAll { appProcessIdentities.contains($0) }
        whiteDeferredIDs.subtract(windowIDs)
    }

    /// Membership is re-enumerated after Space changes. Keep only concrete
    /// window-ID/owner pixels; cross-ID title/app aliases belong to the old Space.
    func prepareForSpaceChange() {
        bySignature.keepOnly([])
        byRecentlySeenWindowIdentity.keepOnly([])
        byRecentlySeenSignature.keepOnly([])
        byAppProcessIdentity.keepOnly([])
        whiteDeferredIDs.removeAll()
    }

    func removeAll() {
        ambiguousSignatures.keepOnly([])
        byID.keepOnly([])
        bySignature.keepOnly([])
        byRecentlySeenWindowIdentity.keepOnly([])
        byRecentlySeenSignature.keepOnly([])
        byAppProcessIdentity.keepOnly([])
        whiteDeferredIDs.removeAll()
        transparentWindowIDs.keepOnly([])
    }

    private func keepOnlyLive(_ items: [WindowItem], retainedIDs: Set<CGWindowID> = []) {
        let liveWindowIDs = Set(items.map(\.windowID)).union(retainedIDs)
        // byID is deliberately not pruned here (see `record`): a round trip
        // through a fullscreen app's Space used to drop every other window's
        // preview, leaving placeholders on the first open back. Live entries
        // are refreshed in LRU order so absent ones are evicted first.
        for windowID in byID.keysInOrder where liveWindowIDs.contains(windowID) {
            if let cached = byID[windowID] { byID[windowID] = cached }
        }
        bySignature.keepOnly(Set(items.map(signature(for:))))
        let singleWindowAppIdentities = Self.singleWindowAppIdentities(in: items, appIdentity: appIdentity(for:))
        byAppProcessIdentity.keepOnly(Set(
            items
                .filter { singleWindowAppIdentities.contains(appIdentity(for: $0)) }
                .map(appProcessIdentity(for:))
        ))
        whiteDeferredIDs.formIntersection(liveWindowIDs)
        // Protection survives partial snapshots until a usable capture arrives.
        // Its separate LRU is capacity-bounded, like the retained pixel caches.
    }

    private func signature(for item: WindowItem) -> String {
        "\(item.pid)::\(item.displayTitle)"
    }

    private func recentSignature(for item: WindowItem) -> String {
        "\(item.pid)::\(appIdentity(for: item))::\(item.displayTitle)"
    }

    private func windowIdentity(for item: WindowItem) -> String {
        "\(item.pid)::\(item.windowProcessIdentifier)::\(item.windowID)"
    }

    private func appIdentity(for item: WindowItem) -> String {
        item.bundleIdentifier ?? item.appName
    }

    private func appProcessIdentity(for item: WindowItem) -> String {
        "\(item.pid)::\(appIdentity(for: item))"
    }

    private func hasRecentAmbiguity(_ item: WindowItem) -> Bool {
        ambiguousSignatures[recentSignature(for: item)].map {
            now().timeIntervalSince($0) <= retainedPreviewMaxAge
        } ?? false
    }

    private func isFreshEnough(_ cached: CachedPreview) -> Bool {
        now().timeIntervalSince(cached.capturedAt) <= retainedPreviewMaxAge
    }

    /// Classifies captured frames off the main thread.
    /// The pixel decode is the part worth moving off @MainActor; `record`'s LRU
    /// bookkeeping stays on the main actor where that state lives.
    nonisolated static func classifyCapturedFrames(
        _ previews: [CGWindowID: NSImage]
    ) async -> PreviewFrameClassifications {
        guard !previews.isEmpty else { return PreviewFrameClassifications() }
        return await Task.detached(priority: .userInitiated) {
            var result = PreviewFrameClassifications()
            for (windowID, image) in previews {
                switch frameQuality(image) {
                case .usable:
                    break
                case .mostlyWhite:
                    result.mostlyWhiteIDs.insert(windowID)
                case .uniformlyBlack:
                    result.uniformlyBlackIDs.insert(windowID)
                case .fullyTransparent:
                    result.fullyTransparentIDs.insert(windowID)
                }
            }
            return result
        }.value
    }

    nonisolated static func isMostlyWhite(_ image: NSImage) -> Bool {
        frameQuality(image) == .mostlyWhite
    }

    nonisolated static func isUniformlyBlack(_ image: NSImage) -> Bool {
        frameQuality(image) == .uniformlyBlack
    }

    nonisolated static func frameQuality(_ image: NSImage) -> PreviewFrameQuality {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return .usable
        }

        let width = 16
        let height = 16
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return .usable
        }

        context.interpolationQuality = .low
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var visibleSamples = 0
        var opaqueSamples = 0
        var whiteSamples = 0
        var nearBlackSamples = 0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = pixels[index + 3]
            if alpha > 0 { visibleSamples += 1 }
            guard alpha > 245 else { continue }
            opaqueSamples += 1
            let red = pixels[index]
            let green = pixels[index + 1]
            let blue = pixels[index + 2]
            if red > 246, green > 246, blue > 246 {
                whiteSamples += 1
            }
            if red < 8, green < 8, blue < 8 {
                nearBlackSamples += 1
            }
        }

        if visibleSamples == 0 {
            // Confirm at native resolution: a tiny visible element can disappear
            // from the 16x16 sample. Never equate translucency with empty pixels.
            var nativePixels = [UInt8](repeating: 0, count: cgImage.width * cgImage.height * 4)
            guard let nativeContext = CGContext(data: &nativePixels,
                width: cgImage.width, height: cgImage.height, bitsPerComponent: 8,
                bytesPerRow: cgImage.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return .usable }
            nativeContext.draw(cgImage, in: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
            return stride(from: 3, to: nativePixels.count, by: 4).contains {
                nativePixels[$0] > 0
            } ? .usable : .fullyTransparent
        }
        guard opaqueSamples > 0 else { return .usable }
        if Double(whiteSamples) / Double(opaqueSamples) > 0.97 {
            return .mostlyWhite
        }
        // Keep this deliberately strict: a real dark UI with even a small
        // amount of visible chrome/text remains usable, while an effectively
        // uniform SCKit failure frame is rejected.
        if Double(nearBlackSamples) / Double(opaqueSamples) > 0.995 {
            return .uniformlyBlack
        }
        return .usable
    }

    private static func singleWindowAppIdentities(
        in items: [WindowItem],
        appIdentity: (WindowItem) -> String
    ) -> Set<String> {
        Set(
            Dictionary(grouping: items, by: appIdentity)
                .filter { $0.value.count == 1 }
                .map(\.key)
        )
    }
}
