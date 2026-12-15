import AppKit
@testable import SwitchBladeCore

enum PreviewScalingPolicyTests {

    static let all: [(String, @MainActor () async throws -> Void)] = [
        ("PreviewScalingPolicy/offSpaceGeometryMatchesOriginal", offSpaceGeometryMatchesOriginal),
        ("PreviewScalingPolicy/retinaCaptureMatchesRenderedSize", retinaCaptureMatchesRenderedSize),
        ("PreviewScalingPolicy/containsPreview_whenWindowSmallerThanTile", containsPreview_whenWindowSmallerThanTile),
        ("PreviewScalingPolicy/containsPreview_whenAspectMismatchWouldCropTooMuch", containsPreview_whenAspectMismatchWouldCropTooMuch),
        ("PreviewScalingPolicy/fillsPreview_whenWindowLargerThanTile", fillsPreview_whenWindowLargerThanTile),
        ("PreviewScalingPolicy/minimizedPlaceholderUsesSmallerIcon", minimizedPlaceholderUsesSmallerIcon),
        ("BadgeContrastPolicy/selectsReadableForeground", badgeContrastSelectsReadableForeground),
        ("BadgeContrastPolicy/honorsOpacityOverKnownBacking", badgeContrastHonorsOpacityOverKnownBacking),
        ("BadgeContrastPolicy/selectedForegroundMeetsWCAGContrast", badgeContrastMeetsWCAGContrast)
    ]

    @MainActor static func offSpaceGeometryMatchesOriginal() throws {
        let tile = CGSize(width: 320, height: 320 / SwitcherLayout.tileAspectRatio)
        let placeholder = CGRect(x: 0, y: 0, width: 640, height: 400)
        let id = SyntheticApplicationID.make(pid: 100, bundleIdentifier: nil, appName: "Example")
        var row = makeItem(id: id, canCapturePreview: false, bounds: placeholder)
        for (width, height, contained) in [(738, 1410, true), (853, 1410, true), (967, 1410, true),
                                            (1627, 1190, false), (1728, 1124, false), (1724, 1300, false)] {
            let size = CGSize(width: width, height: height)
            row.retainedPreviewKey = .init(windowID: 42, ownerPID: 100, sourceSize: size)
            let shown = row.withPreview(NSImage(size: size)).withFrontmostState(false)
            try expectEqual(shown.previewBounds.size, size)
            try expectEqual(PreviewScalingPolicy.shouldContainPreview(
                windowBounds: shown.previewBounds, tileSize: tile), contained)
            try expectEqual(shown.actionTarget.bounds, placeholder)
        }
    }

    @MainActor static func retinaCaptureMatchesRenderedSize() throws {
        func pixels(_ width: CGFloat, _ height: CGFloat, _ scale: CGFloat) -> Int {
            PreviewScalingPolicy.captureLongEdge(
                windowBounds: CGRect(x: 0, y: 0, width: width, height: height),
                tileWidth: 320, displayScale: scale)
        }
        try expectEqual(pixels(738, 1410, 2), 340)
        try expectEqual(pixels(1728, 1124, 2), 640)
        try expectEqual(pixels(1728, 1124, 1), 320)
        try expectEqual(pixels(2000, 1000, 2), 776)
        try expectEqual(pixels(0, 0, 2), 320)
    }

    @MainActor static func containsPreview_whenWindowSmallerThanTile() throws {
        let shouldContain = PreviewScalingPolicy.shouldContainPreview(
            windowBounds: CGRect(x: 0, y: 0, width: 220, height: 160),
            tileSize: CGSize(width: 420, height: 255)
        )

        try expect(shouldContain, "expected compact utility window to stay contained in tile")
    }

    @MainActor static func containsPreview_whenAspectMismatchWouldCropTooMuch() throws {
        let shouldContain = PreviewScalingPolicy.shouldContainPreview(
            windowBounds: CGRect(x: 0, y: 0, width: 320, height: 520),
            tileSize: CGSize(width: 420, height: 255)
        )

        try expect(shouldContain, "expected tall utility window to avoid aggressive fill crop")
    }

    @MainActor static func fillsPreview_whenWindowLargerThanTile() throws {
        let shouldContain = PreviewScalingPolicy.shouldContainPreview(
            windowBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
            tileSize: CGSize(width: 420, height: 255)
        )

        try expect(!shouldContain, "expected large document window to keep fill behavior")
    }

    @MainActor static func minimizedPlaceholderUsesSmallerIcon() throws {
        let tileSize = CGSize(width: 420, height: 255)
        let normal = PreviewScalingPolicy.placeholderIconSide(tileSize: tileSize, isMinimized: false)
        let minimized = PreviewScalingPolicy.placeholderIconSide(tileSize: tileSize, isMinimized: true)

        try expect(minimized < normal, "minimized fallback must not look like a large fake preview")
        try expect(abs(minimized - 61.2) < 0.001, "expected minimized fallback icon to stay compact")
    }

    @MainActor static func badgeContrastSelectsReadableForeground() throws {
        try expect(BadgeContrastPolicy.usesDarkForeground(red: 1, green: 1, blue: 1))
        try expect(!BadgeContrastPolicy.usesDarkForeground(red: 0, green: 0, blue: 0))
        try expect(BadgeContrastPolicy.usesDarkForeground(red: 5, green: 5, blue: 5))
        try expect(BadgeContrastPolicy.usesDarkForeground(red: 0, green: 0.86, blue: 0))
    }

    @MainActor static func badgeContrastHonorsOpacityOverKnownBacking() throws {
        let transparent = BadgeContrastPolicy.compositedOverBlack(red: 1, green: 0.5, blue: 0.25, opacity: 0)
        let half = BadgeContrastPolicy.compositedOverBlack(red: 1, green: 0.5, blue: 0.25, opacity: 0.5)
        let opaque = BadgeContrastPolicy.compositedOverBlack(red: 1, green: 0.5, blue: 0.25, opacity: 1)
        try expectEqual(transparent, BadgeColorComponents(red: 0, green: 0, blue: 0))
        try expectEqual(half, BadgeColorComponents(red: 0.5, green: 0.25, blue: 0.125))
        try expectEqual(opaque, BadgeColorComponents(red: 1, green: 0.5, blue: 0.25))
    }

    @MainActor static func badgeContrastMeetsWCAGContrast() throws {
        for color in [
            BadgeColorComponents(red: 0, green: 0, blue: 0),
            BadgeColorComponents(red: 1, green: 1, blue: 1),
            BadgeColorComponents(red: 0, green: 0.86, blue: 0),
            BadgeColorComponents(red: 0.4, green: 0.4, blue: 0.4)
        ] {
            let luminance = BadgeContrastPolicy.relativeLuminance(
                red: color.red,
                green: color.green,
                blue: color.blue
            )
            let foregroundLuminance = BadgeContrastPolicy.usesDarkForeground(
                red: color.red,
                green: color.green,
                blue: color.blue
            ) ? 0.0 : 1.0
            try expectGreaterThanOrEqual(
                BadgeContrastPolicy.contrastRatio(luminance, foregroundLuminance),
                BadgeContrastPolicy.minimumTextContrastRatio
            )
        }
    }
}
