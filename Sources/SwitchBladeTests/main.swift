import AppKit
import Foundation

/// In-process test runner. Each test is a `@MainActor () async throws -> Void`
/// thunk; failures print as `✗ <name>  <file>:<line> <message>`.
/// Exit code is the number of failures (0 = green).
@MainActor
func runAll() async -> Int {
    let suites: [(String, [(String, @MainActor () async throws -> Void)])] = [
        ("CatalogReliability", CatalogReliabilityTests.all),
        ("FocusIntent", FocusIntentIntegrationTests.all),
        ("InteractionIntent", InteractionIntentTests.all),
        ("WindowItem",              WindowItemTests.all),
        ("PermissionState",         PermissionStateTests.all),
        ("Localization",            LocalizationTests.all),
        ("SecureInputMonitor",      SecureInputMonitorTests.all),
        ("MenuBarController",       MenuBarControllerTests.all),
        ("AppLifecycle",            AppLifecycleTests.all),
        ("SwitchBladeSettings",     SwitchBladeSettingsTests.all),
        ("SwitcherLayoutCalculator", SwitcherLayoutCalculatorTests.all),
        ("HotkeyMonitor",           HotkeyMonitorTests.all),
        ("LockedValue",             LockedValueTests.all),
        ("LRUDictionary",           LRUDictionaryTests.all),
        ("PreviewCacheStore",       PreviewCacheStoreTests.all),
        ("MRUTracker",              MRUTrackerTests.all),
        ("WindowSharingPolicy",     WindowSharingPolicyTests.all),
        ("WindowEligibilityPolicy", WindowEligibilityPolicyTests.all),
        ("WindowCatalogFocus",      WindowCatalogFocusTests.all),
        ("IconNaming",              IconNamingTests.all),
        ("SyntheticWindowID",       SyntheticWindowIDTests.all),
        ("WindowActivator",         WindowActivatorTests.all),
        ("SwitcherStore",           SwitcherStoreTests.all),
        ("CachedSwitchOrdering",     CachedSwitchOrderingTests.all),
        ("WindowFocusHistory",        WindowFocusHistoryTests.all),
        ("WindowFocusReadRecovery",   WindowFocusReadRecoveryTests.all),
        ("FocusTrackingDiagnostics",  FocusTrackingDiagnosticsTests.all),
        ("PartialActivation",        PartialActivationTests.all),
        ("ActivationVerification",   ActivationVerificationTests.all),
        ("ActivationOutcomeProbe",   ActivationOutcomeProbeTests.all),
        ("WindowLookupDiagnostics",  WindowLookupDiagnosticsTests.all),
        ("Relaunch",                 RelaunchTests.all),
        ("DeferredInput", DeferredInputTests.all),
        ("DismissalFocus",           DismissalFocusTests.all),
        ("OpeningSelection",         OpeningSelectionTests.all),
        ("InputDuringAction",        InputDuringActionTests.all),
        ("WindowActionLane",         WindowActionLaneTests.all),
        ("MRUPersistence",          MRUPersistenceTests.all),
        ("PerformanceMetrics",      PerformanceMetricsTests.all),
        ("CaptureTimeout",          CaptureTimeoutTests.all),
        ("CapturePermitPool",       CapturePermitPoolTests.all),
        ("PreviewScalingPolicy",    PreviewScalingPolicyTests.all),
        ("PerformanceDiagnostics",  PerformanceDiagnosticsTests.all),
        ("UIRenderSmoke",           UIRenderSmokeTests.all)
    ]

    var passed = 0
    var failed: [(name: String, failure: TestFailure)] = []
    var unexpected: [(name: String, error: Error)] = []

    let started = Date()

    // Flake hunting: SWITCHBLADE_TEST_FILTER (comma-separated name
    // substrings) selects tests; SWITCHBLADE_TEST_REPEAT runs each N times.
    let environment = ProcessInfo.processInfo.environment
    let filters = (environment["SWITCHBLADE_TEST_FILTER"] ?? "")
        .split(separator: ",").map { String($0) }.filter { !$0.isEmpty }
    let repeatCount = max(1, Int(environment["SWITCHBLADE_TEST_REPEAT"] ?? "") ?? 1)

    for (_, suite) in suites {
        for (name, thunk) in suite where filters.isEmpty || filters.contains(where: { name.contains($0) }) {
          for _ in 0..<repeatCount {
            do {
                try await thunk()
                print("✓ \(name)")
                passed += 1
            } catch let f as TestFailure {
                print("✗ \(name)\n    \(prettyFile(f.file)):\(f.line)  \(f.message)")
                failed.append((name, f))
            } catch {
                print("✗ \(name)\n    unexpected error: \(error)")
                unexpected.append((name, error))
            }
          }
        }
    }

    let elapsed = Date().timeIntervalSince(started)
    let total = passed + failed.count + unexpected.count
    let failures = failed.count + unexpected.count

    print("")
    print(String(format: "Ran %d tests in %.2fs — %d passed, %d failed",
                 total, elapsed, passed, failures))

    // Keep the actual failure visible in the tail retained by delivery gates.
    for (name, failure) in failed {
        print("FAILED: \(name) — \(prettyFile(failure.file)):\(failure.line)  \(failure.message)")
    }
    for (name, error) in unexpected {
        print("FAILED: \(name) — unexpected error: \(error)")
    }

    return failures
}

/// Strip the repo prefix from file paths so output stays terse.
private func prettyFile(_ path: String) -> String {
    if let range = path.range(of: "/Sources/") {
        return String(path[range.upperBound...])
    }
    return path
}

// Entry point. Run on the main actor — SwitcherStore tests need it.
let failures = await MainActor.run { Task { @MainActor in await runAll() } }.value
exit(Int32(failures == 0 ? 0 : 1))
