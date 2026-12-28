import AppKit

@main
@MainActor
enum Main {
    static func main() {
        // Before there's an app: this process only looks after the restart into an update.
        if UpdateWatcher.isAsked { UpdateWatcher.main() }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
