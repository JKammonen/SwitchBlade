import AppKit
import Foundation

struct MinimizedAXScanCandidate: Equatable {
    let windowProcessIdentifier: pid_t
    let hostProcessIdentifier: pid_t
    let activationPolicy: NSApplication.ActivationPolicy
}

enum MinimizedAXScanPlan {
    private enum Priority: Int {
        case regularApplication
        case nestedAccessory
        case standaloneAccessoryWithWindowServerEvidence
        case standaloneAccessory
    }

    /// WindowServer ordering and NSWorkspace ordering are both incidental. Keep
    /// every eligible process in the plan, but put the processes most likely to
    /// own user windows first so the elapsed-time safety bound cannot be consumed
    /// by dozens of empty standalone accessory applications.
    static func ordered(
        _ candidates: [MinimizedAXScanCandidate],
        windowServerProcessIdentifiers: Set<pid_t>,
        retainedOffscreenOwners: Set<pid_t> = []
    ) -> [MinimizedAXScanCandidate] {
        candidates.enumerated().sorted { lhs, rhs in
            let leftRetained = retainedOffscreenOwners.contains(lhs.element.windowProcessIdentifier)
            let rightRetained = retainedOffscreenOwners.contains(rhs.element.windowProcessIdentifier)
            if leftRetained != rightRetained { return leftRetained }
            let lhsPriority = priority(
                for: lhs.element,
                windowServerProcessIdentifiers: windowServerProcessIdentifiers
            )
            let rhsPriority = priority(
                for: rhs.element,
                windowServerProcessIdentifiers: windowServerProcessIdentifiers
            )
            if lhsPriority != rhsPriority {
                return lhsPriority.rawValue < rhsPriority.rawValue
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    private static func priority(
        for candidate: MinimizedAXScanCandidate,
        windowServerProcessIdentifiers: Set<pid_t>
    ) -> Priority {
        if candidate.activationPolicy == .regular {
            return .regularApplication
        }
        if candidate.windowProcessIdentifier != candidate.hostProcessIdentifier {
            return .nestedAccessory
        }
        if windowServerProcessIdentifiers.contains(candidate.windowProcessIdentifier) {
            return .standaloneAccessoryWithWindowServerEvidence
        }
        return .standaloneAccessory
    }
}

struct MinimizedAXScanExecutionResult<Item> {
    let items: [Item]
    let scannedApplications: Int
    let scannedWindows: Int
    let applicationsWithoutWindows: Int
    let applicationsWithUnavailableAX: Int
    let isBudgetExhausted: Bool
    let isComplete: Bool
    let incompleteCandidateIndices: Set<Int>
}

enum MinimizedAXScanExecution {
    /// Runs the complete candidate traversal while leaving AX access and item
    /// construction injectable. This keeps the production budget/cancellation
    /// contract deterministic enough to test at the same scale as the live scan.
    static func run<Candidate, Window, Item>(
        candidates: [Candidate],
        maximumWindows: Int,
        maximumElapsedSeconds: TimeInterval,
        startedAt: TimeInterval,
        now: () -> TimeInterval,
        isCancelled: () -> Bool,
        startingWindowIndex: (Candidate) -> Int = { _ in 0 },
        onCandidateProgress: (Candidate, Int?) -> Void = { _, _ in },
        windowsForCandidate: (Candidate) -> [Window]?,
        onUnavailableCandidate: (Candidate) -> Void = { _ in },
        itemForWindow: (Candidate, Int, Window) -> Item?
    ) -> MinimizedAXScanExecutionResult<Item> {
        var budget = AXScanBudget(
            maximumApplications: candidates.count,
            maximumWindows: maximumWindows,
            maximumElapsedSeconds: maximumElapsedSeconds,
            startedAt: startedAt
        )
        var items: [Item] = []
        var applicationsWithoutWindows = 0
        var applicationsWithUnavailableAX = 0

        var incompleteCandidateIndices = Set(candidates.indices)
        candidateLoop: for (candidateIndex, candidate) in candidates.enumerated() {
            if isCancelled() { break }
            guard budget.beginApplication(now: now()) else { break }
            guard let windows = windowsForCandidate(candidate) else {
                applicationsWithUnavailableAX += 1
                onUnavailableCandidate(candidate)
                incompleteCandidateIndices.remove(candidateIndex)
                onCandidateProgress(candidate, nil)
                continue
            }
            if windows.isEmpty {
                applicationsWithoutWindows += 1
            }
            let startIndex = windows.isEmpty ? 0 : max(0, startingWindowIndex(candidate)) % windows.count
            let indices = Array(windows.indices.dropFirst(startIndex)) + Array(windows.indices.prefix(startIndex))
            for index in indices {
                if isCancelled() { onCandidateProgress(candidate, index); break candidateLoop }
                guard budget.beginWindow(now: now()) else { onCandidateProgress(candidate, index); break candidateLoop }
                if let item = itemForWindow(candidate, index, windows[index]) { items.append(item) }
            }
            incompleteCandidateIndices.remove(candidateIndex)
            onCandidateProgress(candidate, nil)
        }

        let isComplete = !isCancelled()
            && !budget.isExhausted
            && budget.scannedApplications == candidates.count
        return MinimizedAXScanExecutionResult(
            items: items,
            scannedApplications: budget.scannedApplications,
            scannedWindows: budget.scannedWindows,
            applicationsWithoutWindows: applicationsWithoutWindows,
            applicationsWithUnavailableAX: applicationsWithUnavailableAX,
            isBudgetExhausted: budget.isExhausted,
            isComplete: isComplete,
            incompleteCandidateIndices: incompleteCandidateIndices
        )
    }
}

/// A failed process query is not evidence that its previously observed windows
/// closed. Retain only those rows, with their original confirmation age.
struct MinimizedWindowCache {
    private var items: [WindowItem] = []
    private var confirmedAt: [CGWindowID: Date] = [:]

    /// These rows belong only to this opening, including its quick-release path.
    mutating func replaceOpeningFallbacks(_ rows: [WindowItem]) {
        items.removeAll(where: \.isApplicationFallback)
        items.append(contentsOf: rows)
    }

    var applicationFallbackIDs: Set<CGWindowID> {
        Set(items.lazy.filter(\.isApplicationFallback).map(\.id))
    }

    func freshItems(now: Date, maxAge: TimeInterval) -> [WindowItem] {
        // An app fallback can reopen the application without a concrete window
        // target. Only a new scan may offer it again.
        items.filter { item in
            !item.isApplicationFallback
                && (confirmedAt[item.id].map { now.timeIntervalSince($0) <= maxAge } ?? false)
        }
    }

    mutating func reconcile(_ snapshot: MinimizedWindowSnapshot, visibleItems: [WindowItem],
                            now: Date, maxAge: TimeInterval) -> [WindowItem] {
        let previous = freshItems(now: now, maxAge: maxAge)
        // A scan without coverage cannot confirm that any prior owner was visited.
        let incompleteOwners = !snapshot.isComplete && snapshot.incompleteWindowProcessIDs.isEmpty
            ? Set(previous.map(\.windowProcessIdentifier)) : snapshot.incompleteWindowProcessIDs
        let freshIDs = Set(snapshot.items.map(\.id))
        let freshOwners = Set(snapshot.items.map(\.windowProcessIdentifier))
        let visibleIDs = Set(visibleItems.filter { !$0.isMinimized }.map(\.id))
        let visibleOwners = Set(visibleItems.filter { !$0.isMinimized }.map(\.windowProcessIdentifier))
        let representedApplications = Set((visibleItems + snapshot.items).lazy
            .filter { !$0.isApplicationFallback }.map(\.pid))
        let retained = previous.filter {
            (incompleteOwners.contains($0.windowProcessIdentifier)
                || (snapshot.unresolvedWindowProcessIDs.contains($0.windowProcessIdentifier)
                    && !freshOwners.contains($0.windowProcessIdentifier)))
                && !freshIDs.contains($0.id)
                && !visibleIDs.contains($0.id)
                && !snapshot.retentionDeniedProcessIDs.contains($0.windowProcessIdentifier)
                // Synthetic IDs can change with AX order or become concrete.
                // Never retain one alongside fresh evidence from the same owner.
                && (!SyntheticWindowID.isSynthetic($0.id)
                    || (!visibleOwners.contains($0.windowProcessIdentifier)
                        && !freshOwners.contains($0.windowProcessIdentifier)))
        }
        let privacySafeRetained = retained.map { item in
            // Only fresh AX evidence can authorize displaying titles or previews.
            return WindowItem(windowID: item.windowID, pid: item.pid, appName: item.appName,
                title: item.title, bounds: item.bounds, isFrontmostApp: item.isFrontmostApp,
                isMinimized: item.isMinimized, canCapturePreview: false, isTitleRedacted: true,
                preview: nil, icon: item.icon, bundleIdentifier: item.bundleIdentifier,
                windowOwnerPID: item.windowOwnerPID)
        }
        items = snapshot.items.filter { !$0.isApplicationFallback || !representedApplications.contains($0.pid) }
            + privacySafeRetained
        let retainedIDs = Set(retained.map(\.id))
        confirmedAt = confirmedAt.filter { retainedIDs.contains($0.key) }
        for item in snapshot.items where !item.isApplicationFallback { confirmedAt[item.id] = now }
        return items
    }
}
