import Foundation

/// What System Settings calls the permission behind `AXIsProcessTrusted`, so that people look
/// for the right list. macOS 27 renamed it, 27.3 again, and since then "Accessibility" is
/// another list, which this app can't be in.
enum ControlPermission {
    static let name = name(on: ProcessInfo.processInfo.operatingSystemVersion)

    static func name(on version: OperatingSystemVersion) -> String {
        switch (version.majorVersion, version.minorVersion) {
        case (...26, _): "Accessibility"
        case (27, ...2): "Device Control and Data Access"
        default: "System & App Protection Override"
        }
    }
}
