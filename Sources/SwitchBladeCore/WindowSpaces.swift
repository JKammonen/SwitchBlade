import AppKit
import Darwin

/// WindowServer omits both minimized and other-Space windows from the
/// on-screen list. Require positive membership in an inactive desktop.
/// These read-only symbols are undocumented. Missing data disables this path.
struct WindowSpaces {
    private typealias Connection = @convention(c) () -> Int32
    private typealias Displays = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias Membership = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private let connection: Int32
    private let membership: Membership
    private let inactive: Set<UInt64>

    init?() {
        let handle = UnsafeMutableRawPointer(bitPattern: -2)
        guard let connect = dlsym(handle, "CGSMainConnectionID"),
              let displays = dlsym(handle, "CGSCopyManagedDisplaySpaces"),
              let lookup = dlsym(handle, "CGSCopySpacesForWindows") else { return nil }
        connection = unsafeBitCast(connect, to: Connection.self)()
        membership = unsafeBitCast(lookup, to: Membership.self)
        guard let list = unsafeBitCast(displays, to: Displays.self)(connection)?.takeRetainedValue()
                as? [[String: Any]] else { return nil }
        var active = Set<UInt64>(), desktops = Set<UInt64>()
        for display in list {
            guard let current = display["Current Space"] as? [String: Any],
                  let id = current["ManagedSpaceID"] as? UInt64,
                  let spaces = display["Spaces"] as? [[String: Any]] else { return nil }
            active.insert(id)
            for space in spaces where space["type"] as? Int == 0 {
                if let desktop = space["ManagedSpaceID"] as? UInt64 { desktops.insert(desktop) }
            }
        }
        inactive = desktops.subtracting(active)
        if inactive.isEmpty { return nil }
    }

    func containsOnlyInactiveDesktops(_ id: CGWindowID) -> Bool {
        guard let spaces = membership(connection, 7, [NSNumber(value: id)] as CFArray)?
            .takeRetainedValue() as? [UInt64] else { return false }
        return Self.isRemote(spaces, inactive: inactive)
    }

    static func isRemote(_ spaces: [UInt64], inactive: Set<UInt64>) -> Bool {
        !spaces.isEmpty && inactive.isSuperset(of: spaces)
    }
}
