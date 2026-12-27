import Foundation
import IOKit
import IOKit.ps

enum PowerState: Equatable {
    case battery, charging, charged
    /// On power but not charging: holding at the optimised or set charge limit, or a
    /// charger too weak to do more than run the Mac.
    case pluggedIn
}

/// Reads the internal battery via IOKit power-source notifications (event-driven). The
/// one thing that polls is the live input power, and only while something on screen
/// shows it and the charger is connected.
@MainActor
@Observable
final class BatteryService {
    /// A desktop Mac has none, and shows nothing about one.
    private(set) var hasBattery = false
    private(set) var level = 100
    private(set) var isCharging = false
    private(set) var isPluggedIn = false
    private(set) var isCharged = false
    /// Until it's empty, or full while charging, as macOS estimates it. Nil while it's still
    /// working that out, as for a few minutes after the charger is connected or taken out.
    private(set) var minutesLeft: Int?
    /// The Mac is saving power (System Settings › Battery).
    private(set) var isLowPower = false
    /// The connected charger's rating, as macOS reports it (e.g. 65 for a 65 W charger).
    private(set) var adapterWatts: Int?
    /// Power coming in from the charger right now, smoothed. Nil when unknown, or while
    /// nothing is watching (see `beginLiveReadings`).
    private(set) var inputWatts: Double?

    var powerState: PowerState {
        guard isPluggedIn else { return .battery }
        if isCharging { return .charging }
        return isCharged ? .charged : .pluggedIn
    }

    /// Called when the charger is connected or the battery crosses a low threshold.
    @ObservationIgnored var onPowerEvent: ((LiveActivity) -> Void)?

    @ObservationIgnored private var runLoopSource: CFRunLoopSource?
    @ObservationIgnored private var hasReading = false
    @ObservationIgnored private var followUpTask: Task<Void, Never>?
    @ObservationIgnored private var liveReaders = 0
    @ObservationIgnored private var liveTask: Task<Void, Never>?
    @ObservationIgnored private var recentInput: [Double] = []
    /// When the charger was last disconnected. A plug-in only shows if the Mac was on
    /// battery for a while first: a loose cable or tired charger can drop out and come
    /// back every few seconds, and that shouldn't flash the notch each time.
    @ObservationIgnored private var unpluggedAt = Date.distantPast
    nonisolated static let reconnectQuietPeriod: TimeInterval = 5

    nonisolated static let lowThresholds = [20, 10]

    @ObservationIgnored private var lowPowerObserver: NSObjectProtocol?

    isolated deinit {
        if let lowPowerObserver { NotificationCenter.default.removeObserver(lowPowerObserver) }
        // The run-loop source holds an unretained pointer to self; remove it first.
        if let runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes) }
    }

    /// Development aid (`--preview-battery`): a MacBook charging, made up, on any Mac.
    func showDemo() {
        (hasBattery, level, isCharging, isPluggedIn) = (true, 84, true, true)
        (adapterWatts, inputWatts, minutesLeft) = (96, 61, 35)
    }

    /// Call once; a second call would add a second run-loop source.
    func start() {
        guard runLoopSource == nil else { return }
        update()
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let service = Unmanaged<BatteryService>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { service.update() }
        }, context)?.takeRetainedValue() else { return }
        lowPowerObserver = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateLowPower() }
        }
        updateLowPower()
        // Common modes, so updates aren't held back while scrolling or scrubbing.
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        runLoopSource = source
    }

    private func updateLowPower() {
        let on = ProcessInfo.processInfo.isLowPowerModeEnabled
        if isLowPower != on { isLowPower = on }
    }

    private func update() {
        let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let sources = IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef]
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
            else { continue }

            let current = description[kIOPSCurrentCapacityKey] as? Int ?? 0
            let max = description[kIOPSMaxCapacityKey] as? Int ?? 100
            let newLevel = max > 0 ? Int((Double(current) / Double(max) * 100).rounded()) : 0
            let pluggedIn = description[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            let charging = description[kIOPSIsChargingKey] as? Bool ?? false
            let charged = description[kIOPSIsChargedKey] as? Bool ?? false

            if hasReading, pluggedIn != isPluggedIn {
                scheduleFollowUpReads()
            }
            if hasReading {
                if !pluggedIn && isPluggedIn { unpluggedAt = .now }
                if let event = Self.event(from: (level, isPluggedIn), to: (newLevel, pluggedIn),
                                          sinceUnplugged: Date.now.timeIntervalSince(unpluggedAt)) {
                    onPowerEvent?(event)
                }
            }
            hasReading = true
            if !hasBattery { hasBattery = true }
            if level != newLevel { level = newLevel }
            if isPluggedIn != pluggedIn { isPluggedIn = pluggedIn }
            if isCharging != charging { isCharging = charging }
            if isCharged != charged { isCharged = charged }
            let left = Self.minutesLeft(pluggedIn: pluggedIn, charging: charging,
                                        toEmpty: description[kIOPSTimeToEmptyKey] as? Int,
                                        toFull: description[kIOPSTimeToFullChargeKey] as? Int)
            if minutesLeft != left { minutesLeft = left }
            // The charger's details can be missing for a moment while it's connected
            // (most often just after it connects), so the last rating is kept until
            // it's unplugged.
            let watts = pluggedIn ? (Self.readAdapterWatts() ?? adapterWatts) : nil
            if adapterWatts != watts { adapterWatts = watts }
            updateLiveReadings()
            return
        }
    }

    /// macOS gives -1 while it's still working it out, and 0 for the one that doesn't apply.
    nonisolated static func minutesLeft(pluggedIn: Bool, charging: Bool, toEmpty: Int?, toFull: Int?) -> Int? {
        guard let minutes = charging ? toFull : pluggedIn ? nil : toEmpty, (1...48 * 60).contains(minutes) else { return nil }
        return minutes
    }

    /// "50 min", "4 h", "4 h 10 min": an estimate, so to the nearest five minutes past ten.
    nonisolated static func durationText(minutes: Int) -> String {
        let rounded = minutes <= 10 ? minutes : (minutes + 2) / 5 * 5
        let (hours, rest) = (rounded / 60, rounded % 60)
        if hours == 0 { return "\(rest) min" }
        return rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min"
    }

    /// The full story for the tooltip: "Charging at 42 W from a 65 W charger, full in about 50 min."
    nonisolated static func description(_ state: PowerState, input: Double? = nil, charger: Int? = nil,
                                        minutesLeft: Int? = nil, lowPower: Bool = false) -> String {
        let left = minutesLeft.map { durationText(minutes: $0) }
        let on = charger.map { ", on a \($0) W charger" } ?? ""
        let text = switch state {
        case .battery: "On battery" + (left.map { ", about \($0) left" } ?? "")
        case .charging:
            "Charging" + (input.map { " at \(Int($0.rounded())) W" } ?? "") + (charger.map { " from a \($0) W charger" } ?? "")
                + (left.map { ", full in about \($0)" } ?? "")
        case .charged: "Fully charged" + on
        case .pluggedIn: "Plugged in, not charging" + on
        }
        return lowPower ? text + ". Low Power Mode is on" : text
    }

    /// What a new reading is worth showing in the notch.
    nonisolated static func event(from old: (level: Int, isPluggedIn: Bool), to new: (level: Int, isPluggedIn: Bool),
                                  sinceUnplugged: TimeInterval) -> LiveActivity? {
        if new.isPluggedIn && !old.isPluggedIn, sinceUnplugged >= reconnectQuietPeriod {
            return .charging(level: new.level)
        } else if !new.isPluggedIn, lowThresholds.contains(where: { new.level <= $0 && old.level > $0 }) {
            return .lowBattery(level: new.level)
        }
        return nil
    }

    /// Laptops have an internal battery; desktop Macs don't.
    static let isLaptop: Bool = {
        let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let sources = IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef]
        return sources.contains { source in
            let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any]
            return description?[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
        }
    }()

    private static func readAdapterWatts() -> Int? {
        guard let details = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any],
              let watts = details[kIOPSPowerAdapterWattsKey] as? Int, watts > 0
        else { return nil }
        return watts
    }

    // MARK: Live input power

    /// Views showing `inputWatts` call this when they appear and `endLiveReadings` when
    /// they go; readings run every 2 s while at least one is showing and the charger is in.
    func beginLiveReadings() {
        liveReaders += 1
        updateLiveReadings()
    }

    func endLiveReadings() {
        liveReaders = max(0, liveReaders - 1)
        updateLiveReadings()
    }

    private func updateLiveReadings() {
        let wanted = liveReaders > 0 && isPluggedIn
        if wanted, liveTask == nil {
            liveTask = Task { [weak self] in
                while !Task.isCancelled {
                    self?.readInputPower()
                    try? await Task.sleep(for: .seconds(2))
                }
            }
        } else if !wanted, let task = liveTask {
            task.cancel()
            liveTask = nil
            recentInput.removeAll()
            if inputWatts != nil { inputWatts = nil }
        }
    }

    /// The battery controller's "system power in" (milliwatts). It isn't public API: if
    /// it's missing or zero (as for a moment while a charger negotiates), the reading
    /// is simply unknown and views fall back to the charger's rating.
    private func readInputPower() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != IO_OBJECT_NULL else { return }
        defer { IOObjectRelease(service) }
        let telemetry = IORegistryEntryCreateCFProperty(service, "PowerTelemetryData" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? [String: Any]
        guard let milliwatts = telemetry?["SystemPowerIn"] as? Int, milliwatts > 500, milliwatts < 400_000 else {
            recentInput.removeAll()
            if inputWatts != nil { inputWatts = nil }
            return
        }
        // Averaged over the last three readings, so the number doesn't flicker.
        recentInput = Array((recentInput + [Double(milliwatts) / 1000]).suffix(3))
        let average = recentInput.reduce(0, +) / Double(recentInput.count)
        if inputWatts.map({ abs($0 - average) >= 0.5 }) ?? true { inputWatts = average }
    }

    /// Right after the charger is connected macOS reports "AC power, not charging",
    /// and no notification fires when charging actually begins a moment later.
    /// Re-read a few times so the charging state catches up.
    private func scheduleFollowUpReads() {
        followUpTask?.cancel()
        followUpTask = Task { [weak self] in
            for delay in [1.5, 4.0, 10.0] {
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                self?.update()
            }
        }
    }
}
