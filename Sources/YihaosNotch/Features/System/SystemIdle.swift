import CoreGraphics
import Foundation

/// Whether anyone is at the Mac.
enum SystemIdle {
    /// Touched this recently, someone is there.
    static let present: TimeInterval = 5

    /// Seconds since the keyboard, mouse or trackpad was last touched. Needs no permission.
    static var seconds: TimeInterval {
        // Any kind of input (kCGAnyInputEventType, which Swift doesn't get).
        CGEventType(rawValue: ~0).map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) } ?? 0
    }
}
