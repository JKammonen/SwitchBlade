import AppKit
@testable import SwitchBladeCore

enum WindowSharingPolicyTests {

    static let all: [(String, @MainActor () async throws -> Void)] = [
        ("WindowSharingPolicy/privateOutlookUsesExactBundleIdentity", privateOutlookUsesExactBundleIdentity),
        ("WindowSharingPolicy/privateMinimizedOutlookRedactsTitle", privateMinimizedOutlookRedactsTitle),
        ("WindowSharingPolicy/untitledMinimizedWindowRequiresConcreteEvidence", untitledMinimizedWindowRequiresConcreteEvidence),
        ("WindowSharingPolicy/listsShareableWindows", listsShareableWindows),
        ("WindowSharingPolicy/rejectsPrivateNonTeamsWindows", rejectsPrivateNonTeamsWindows),
        ("WindowSharingPolicy/rejectsTeamsSharingIndicator", rejectsTeamsSharingIndicator),
        ("WindowSharingPolicy/allowsPrivateMicrosoftTeamsWindows", allowsPrivateMicrosoftTeamsWindows),
        ("WindowSharingPolicy/minimizedWithoutSharingMatchRedactsTitle", minimizedWithoutSharingMatchRedactsTitle),
        ("WindowSharingPolicy/minimizedShareableMatchShowsTitle", minimizedShareableMatchShowsTitle),
        ("WindowSharingPolicy/minimizedPrivateNonTeamsMatchIsExcluded", minimizedPrivateNonTeamsMatchIsExcluded),
        ("WindowSharingPolicy/minimizedPrivateTeamsMatchShowsTitle", minimizedPrivateTeamsMatchShowsTitle),
        ("WindowSharingPolicy/minimizedTeamsSharingIndicatorIsExcluded", minimizedTeamsSharingIndicatorIsExcluded),
        ("WindowSharingPolicy/minimizedPreviewRequiresShareableExactMatch", minimizedPreviewRequiresShareableExactMatch),
        ("WindowSharingStateIndex/uniqueExactTitleReturnsWindowServerID", uniqueExactTitleReturnsWindowServerID),
        ("WindowSharingStateIndex/duplicateExactTitleDoesNotGuessID", duplicateExactTitleDoesNotGuessID),
        ("WindowSharingStateIndex/uniqueFrameReturnsWindowServerIDWhenTitlesDiffer", uniqueFrameReturnsWindowServerIDWhenTitlesDiffer),
        ("WindowSharingStateIndex/duplicateFrameDoesNotGuessID", duplicateFrameDoesNotGuessID),
        ("WindowSharingStateIndex/collectsLayerZeroOwnerProcesses", collectsLayerZeroOwnerProcesses),
        ("WindowSharingStateIndex/retainedOffscreenShareableWindowProvidesFallbackEvidence", retainedOffscreenShareableWindowProvidesFallbackEvidence),
        ("WindowSharingStateIndex/offSpaceSiblingKeepsWindowIdentity", offSpaceSiblingKeepsWindowIdentity),
        ("WindowSharingStateIndex/multiSurfaceRequiresExactFocus", multiSurfaceRequiresExactFocus),
        ("WindowSharingStateIndex/rejectsUnsafeRetainedFallbackEvidence", rejectsUnsafeRetainedFallbackEvidence)
    ]

    @MainActor static func untitledMinimizedWindowRequiresConcreteEvidence() throws {
        for title in ["", "  "] {
            for confirmed in [false, true] {
                let decision = WindowSharingPolicy.minimizedTitleDecision(
                    appName: "Browser", bundleIdentifier: "example.browser",
                    title: title, matchingSharingStates: nil,
                    confirmedUntitledStandardWindow: confirmed
                )
                try expectEqual(decision, confirmed ? .redactTitle : .exclude)
                try expect(!WindowSharingPolicy.canCaptureMinimizedPreview(
                    matchedSharingState: 1, titleDecision: decision
                ))
            }
        }
    }

    @MainActor static func privateOutlookUsesExactBundleIdentity() throws {
        try expect(WindowSharingPolicy.canListWindow(appName: "Renamed app",
            bundleIdentifier: "com.microsoft.Outlook", title: "Inbox", sharingState: 0))
        try expect(!WindowSharingPolicy.canListWindow(appName: "Outlook",
            bundleIdentifier: "com.microsoft.Outlook", title: "Auxiliary", sharingState: 0, layer: 3))
        for bundle in [nil, "com.example.outlook", "com.microsoft.Outlook.helper"] as [String?] {
            try expect(!WindowSharingPolicy.canListWindow(appName: "Microsoft Outlook",
                bundleIdentifier: bundle, title: "Inbox", sharingState: 0))
        }
    }

    @MainActor static func privateMinimizedOutlookRedactsTitle() throws {
        try expectEqual(WindowSharingPolicy.minimizedTitleDecision(appName: "Outlook",
            bundleIdentifier: "com.microsoft.Outlook", title: "Protected subject",
            matchingSharingStates: [0]), .redactTitle)
        try expect(!WindowSharingPolicy.canCaptureMinimizedPreview(
            matchedSharingState: 0, titleDecision: .redactTitle))
    }

    @MainActor static func listsShareableWindows() async throws {
        try expect(WindowSharingPolicy.canListWindow(
            appName: "Any App",
            bundleIdentifier: "com.example.app",
            title: "Window",
            sharingState: 1
        ))
    }

    @MainActor static func rejectsPrivateNonTeamsWindows() async throws {
        try expect(!WindowSharingPolicy.canListWindow(
            appName: "Passwords",
            bundleIdentifier: "com.apple.PasswordsUIAgent",
            title: "",
            sharingState: 0
        ))
        try expect(!WindowSharingPolicy.canListWindow(
            appName: "ChatGPT",
            bundleIdentifier: "com.openai.chat",
            title: "",
            sharingState: 0
        ))
    }

    @MainActor static func rejectsTeamsSharingIndicator() async throws {
        try expect(!WindowSharingPolicy.canListWindow(
            appName: "Microsoft Teams",
            bundleIdentifier: "com.microsoft.teams2",
            title: "Sharing Indicator",
            sharingState: 0
        ))
        try expect(!WindowSharingPolicy.canListWindow(
            appName: "Microsoft Teams",
            bundleIdentifier: "com.microsoft.teams2",
            title: "Sharing Indicator",
            sharingState: 1
        ))
    }

    @MainActor static func allowsPrivateMicrosoftTeamsWindows() async throws {
        try expect(WindowSharingPolicy.canListWindow(
            appName: "Microsoft Teams",
            bundleIdentifier: "com.microsoft.teams2",
            title: "",
            sharingState: 0
        ))
        try expect(WindowSharingPolicy.canListWindow(
            appName: "Microsoft Teams",
            bundleIdentifier: "com.microsoft.teams",
            title: "",
            sharingState: 0
        ))
    }

    @MainActor static func minimizedWithoutSharingMatchRedactsTitle() async throws {
        try expectEqual(
            WindowSharingPolicy.minimizedTitleDecision(
                appName: "Mail",
                bundleIdentifier: "com.apple.mail",
                title: "Private Subject",
                matchingSharingStates: nil
            ),
            .redactTitle
        )
    }

    @MainActor static func minimizedShareableMatchShowsTitle() async throws {
        try expectEqual(
            WindowSharingPolicy.minimizedTitleDecision(
                appName: "Mail",
                bundleIdentifier: "com.apple.mail",
                title: "Inbox",
                matchingSharingStates: [1]
            ),
            .showTitle
        )
    }

    @MainActor static func minimizedPrivateNonTeamsMatchIsExcluded() async throws {
        try expectEqual(
            WindowSharingPolicy.minimizedTitleDecision(
                appName: "ChatGPT",
                bundleIdentifier: "com.openai.chat",
                title: "Sensitive",
                matchingSharingStates: [0]
            ),
            .exclude
        )
    }

    @MainActor static func minimizedPrivateTeamsMatchShowsTitle() async throws {
        try expectEqual(
            WindowSharingPolicy.minimizedTitleDecision(
                appName: "Microsoft Teams",
                bundleIdentifier: "com.microsoft.teams2",
                title: "Daily",
                matchingSharingStates: [0]
            ),
            .showTitle
        )
    }

    @MainActor static func minimizedTeamsSharingIndicatorIsExcluded() async throws {
        try expectEqual(
            WindowSharingPolicy.minimizedTitleDecision(
                appName: "Microsoft Teams",
                bundleIdentifier: "com.microsoft.teams2",
                title: "Sharing Indicator",
                matchingSharingStates: [0]
            ),
            .exclude
        )
    }

    @MainActor static func minimizedPreviewRequiresShareableExactMatch() async throws {
        try expect(WindowSharingPolicy.canCaptureMinimizedPreview(
            matchedSharingState: 1,
            titleDecision: .showTitle
        ))
        try expect(!WindowSharingPolicy.canCaptureMinimizedPreview(
            matchedSharingState: nil,
            titleDecision: .showTitle
        ))
        try expect(!WindowSharingPolicy.canCaptureMinimizedPreview(
            matchedSharingState: 0,
            titleDecision: .showTitle
        ))
        try expect(!WindowSharingPolicy.canCaptureMinimizedPreview(
            matchedSharingState: 1,
            titleDecision: .redactTitle
        ))
    }

    @MainActor static func uniqueExactTitleReturnsWindowServerID() async throws {
        let index = WindowSharingStateIndex(rawList: [
            sharingRow(windowID: 4561, pid: 67035, title: "Book", sharingState: 1),
            sharingRow(windowID: 99, pid: 100, title: "Other", sharingState: 1)
        ])

        try expectEqual(index.sharingStates(pid: 67035, title: "Book"), [1])
        try expectEqual(
            index.uniqueWindow(pid: 67035, title: "Book"),
            WindowSharingStateIndex.Match(windowID: 4561, sharingState: 1)
        )
    }

    @MainActor static func duplicateExactTitleDoesNotGuessID() async throws {
        let index = WindowSharingStateIndex(rawList: [
            sharingRow(windowID: 1, pid: 100, title: "Document", sharingState: 1),
            sharingRow(windowID: 2, pid: 100, title: "Document", sharingState: 1)
        ])

        try expectNil(index.uniqueWindow(pid: 100, title: "Document"))
    }

    @MainActor static func uniqueFrameReturnsWindowServerIDWhenTitlesDiffer() async throws {
        let documentFrame = CGRect(x: 289, y: 44, width: 923, height: 1366)
        let index = WindowSharingStateIndex(rawList: [
            sharingRow(
                windowID: 4561,
                pid: 67035,
                title: "WindowServer document title",
                sharingState: 1,
                bounds: documentFrame
            ),
            sharingRow(
                windowID: 99,
                pid: 67035,
                title: "Other",
                sharingState: 1,
                bounds: CGRect(x: 33, y: 63, width: 923, height: 1366)
            )
        ])

        try expectNil(index.uniqueWindow(pid: 67035, title: "AX document title"))
        try expectEqual(
            index.uniqueWindow(pid: 67035, bounds: documentFrame),
            WindowSharingStateIndex.Match(windowID: 4561, sharingState: 1)
        )
    }

    @MainActor static func duplicateFrameDoesNotGuessID() async throws {
        let duplicateFrame = CGRect(x: 289, y: 44, width: 923, height: 1366)
        let index = WindowSharingStateIndex(rawList: [
            sharingRow(
                windowID: 1,
                pid: 100,
                title: "Document A",
                sharingState: 1,
                bounds: duplicateFrame
            ),
            sharingRow(
                windowID: 2,
                pid: 100,
                title: "Document B",
                sharingState: 1,
                bounds: duplicateFrame
            )
        ])

        try expectNil(index.uniqueWindow(pid: 100, bounds: duplicateFrame))
    }

    @MainActor static func collectsLayerZeroOwnerProcesses() async throws {
        let index = WindowSharingStateIndex(rawList: [
            sharingRow(windowID: 1, pid: 100, title: "Visible", sharingState: 1),
            sharingRow(windowID: 2, pid: 200, title: "Minimized", sharingState: 1),
            sharingRow(windowID: 3, pid: 300, title: "Overlay", sharingState: 1, layer: 8)
        ])

        try expectEqual(index.windowProcessIdentifiers, [100, 200])
    }

    @MainActor static func retainedOffscreenShareableWindowProvidesFallbackEvidence() async throws {
        let bounds = CGRect(x: 617, y: 386, width: 1656, height: 1005)
        let index = WindowSharingStateIndex(rawList: [
            sharingRow(
                windowID: 21419,
                pid: 27308,
                title: "",
                sharingState: 1,
                bounds: bounds,
                alpha: 1
            )
        ])

        try expect(index.hasSafeRetainedOffscreenWindow(
            windowID: 21419,
            ownerPID: 27308
        ))
    }

    @MainActor static func offSpaceSiblingKeepsWindowIdentity() async throws {
        let bounds = CGRect(x: 0, y: 0, width: 1724, height: 1300)
        func remembered(_ id: CGWindowID) -> RememberedConcreteWindow {
            .init(windowID: id, hostProcessIdentifier: 100, windowProcessIdentifier: 100,
                  appName: "Example", bundleIdentifier: nil)
        }
        let visible = makeItem(id: 10, pid: 100, appName: "Example")
        var raw: [[String: Any]] = []
        for id: CGWindowID in 10...16 {
            raw.append(sharingRow(windowID: id, pid: id == 14 ? 200 : 100, title: "Same",
                sharingState: id == 13 ? 0 : 1, bounds: bounds, isOnScreen: id == 10, alpha: 1))
        }
        let index = WindowSharingStateIndex(rawList: raw)
        let history = [10, 11, 12, 13, 14, 15, 11].map { remembered(CGWindowID($0)) }
        let rows = index.offSpaceSiblings(visible: [visible], remembered: history) { $0 != 12 }
        try expectEqual(rows.map(\.id), [11, 15])
        try expect(index.offSpaceSiblings(visible: [], remembered: history) { _ in true }.isEmpty)
        try expect(index.offSpaceSiblings(visible: [visible], remembered: history) { _ in false }.isEmpty)
        guard let remote = rows.first else { return }
        try expect(remote.isOffSpaceSibling && !remote.isApplicationFallback && !remote.isFrontmostApp)
        try expect(remote.actionTarget.isOffSpaceSibling)
        try expectEqual(remote.actionTarget.windowID, 11)
        var target = remote.actionTarget
        target.applicationRowCount = 1
        try expect(!WindowActivator.allowsApplicationLevelFallback(for: target))
        try expectNil(WindowCatalog.focusedWindowMatch(in: [visible, remote], pid: 100,
            focusedTitle: "Same", focusedFrame: bounds))
        try expect(WindowSpaces.isRemote([5], inactive: [5]))
        try expect(!WindowSpaces.isRemote([1, 5], inactive: [5]))
        try expect(!WindowSpaces.isRemote([], inactive: [5]))
        let cache = PreviewCacheStore()
        let frame = NSImage(size: CGSize(width: 10, height: 10))
        cache.record([11: frame], liveItems: [visible], retainedOwners: [11: 100])
        try expect(cache.hydrated(remote, liveItems: rows).preview === frame)
        try expectNil(cache.hydrated(rows[1], liveItems: rows).preview)
    }

    @MainActor static func multiSurfaceRequiresExactFocus() async throws {
        func window(_ id: CGWindowID, _ owner: pid_t = 100) -> RememberedConcreteWindow {
            RememberedConcreteWindow(windowID: id, hostProcessIdentifier: 100,
                windowProcessIdentifier: owner, appName: "Example", bundleIdentifier: nil)
        }
        let bounds = CGRect(x: 0, y: 0, width: 1200, height: 900)
        var raw: [[String: Any]] = []
        for id: CGWindowID in 1...6 {
            let pid: pid_t = id == 5 ? 200 : 100
            raw.append(sharingRow(windowID: id, pid: pid, title: "", sharingState: id == 4 ? 0 : 1,
                                  bounds: bounds, isOnScreen: id == 6, alpha: 1))
        }
        let index = WindowSharingStateIndex(rawList: raw)
        let rows = [window(1), window(2), window(3)]
        for id: CGWindowID in [1, 2, 3] {
            let key = index.retainedPreviewKey(for: rows) { $0 == 100 ? id : nil }
            try expectEqual(key, WindowItem.RetainedPreviewKey(windowID: id, ownerPID: 100, sourceSize: bounds.size))
        }
        try expectNil(index.retainedPreviewKey(for: rows) { _ in nil })
        try expectNil(index.retainedPreviewKey(for: rows) { _ in 99 })
        try expectNil(index.retainedPreviewKey(for: [window(1), window(4)]) { _ in 4 })
        try expectNil(index.retainedPreviewKey(for: rows + [window(5, 200)]) { _ in 1 })
        try expectNil(index.retainedPreviewKey(for: rows + [window(6)]) { _ in 6 })
        try expectNil(index.retainedPreviewKey(for: [window(5)]) { _ in 5 })
        try expectEqual(index.retainedPreviewKey(for: [window(2)]) { _ in nil }?.windowID, 2)
    }

    @MainActor static func rejectsUnsafeRetainedFallbackEvidence() async throws {
        let normalBounds = CGRect(x: 100, y: 80, width: 1200, height: 800)
        let index = WindowSharingStateIndex(rawList: [
            sharingRow(windowID: 1, pid: 100, title: "", sharingState: 1, bounds: normalBounds, isOnScreen: true, alpha: 1),
            sharingRow(windowID: 2, pid: 100, title: "", sharingState: 0, bounds: normalBounds, alpha: 1),
            sharingRow(windowID: 3, pid: 100, title: "", sharingState: 1, bounds: CGRect(x: 0, y: 0, width: 30, height: 30), alpha: 1),
            sharingRow(windowID: 4, pid: 100, title: "", sharingState: 1, bounds: normalBounds, alpha: 0)
        ])

        try expect(!index.hasSafeRetainedOffscreenWindow(windowID: 1, ownerPID: 100))
        try expect(!index.hasSafeRetainedOffscreenWindow(windowID: 2, ownerPID: 100))
        try expect(!index.hasSafeRetainedOffscreenWindow(windowID: 3, ownerPID: 100))
        try expect(!index.hasSafeRetainedOffscreenWindow(windowID: 4, ownerPID: 100))
        try expect(!index.hasSafeRetainedOffscreenWindow(windowID: 21419, ownerPID: 27308))
        try expect(!index.hasSafeRetainedOffscreenWindow(windowID: 1, ownerPID: 999))
    }

    private static func sharingRow(
        windowID: CGWindowID,
        pid: pid_t,
        title: String,
        sharingState: Int,
        bounds: CGRect? = nil,
        layer: Int = 0,
        isOnScreen: Bool? = nil,
        alpha: Double? = nil
    ) -> [String: Any] {
        var row: [String: Any] = [
            kCGWindowNumber as String: windowID,
            kCGWindowOwnerPID as String: pid,
            kCGWindowLayer as String: layer,
            kCGWindowName as String: title,
            kCGWindowSharingState as String: sharingState
        ]
        if let bounds {
            row[kCGWindowBounds as String] = bounds.dictionaryRepresentation
        }
        if let isOnScreen {
            row[kCGWindowIsOnscreen as String] = isOnScreen
        }
        if let alpha {
            row[kCGWindowAlpha as String] = alpha
        }
        return row
    }
}
