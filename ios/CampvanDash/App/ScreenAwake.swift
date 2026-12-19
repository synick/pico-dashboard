import UIKit

/// Keeps the phone's screen on while Campvan is open, for a dashboard mount.
/// Set in Settings; off by default. With "Only while charging" (on by
/// default) the screen may sleep again as soon as the phone is unplugged, so
/// a forgotten setting can't flatten the phone.
@MainActor
final class ScreenAwake {
    static let shared = ScreenAwake()
    static let enabledKey = "keepScreenOn"
    static let chargingOnlyKey = "keepScreenOnChargingOnly"

    private var observers: [NSObjectProtocol] = []

    private init() {
        UserDefaults.standard.register(defaults: [Self.chargingOnlyKey: true])
        let nc = NotificationCenter.default
        for name in [UIDevice.batteryStateDidChangeNotification,
                     UIApplication.didBecomeActiveNotification,
                     UserDefaults.didChangeNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { ScreenAwake.shared.update() }
            })
        }
    }

    var enabled: Bool { UserDefaults.standard.bool(forKey: Self.enabledKey) }
    var chargingOnly: Bool { UserDefaults.standard.bool(forKey: Self.chargingOnlyKey) }

    /// Plugged in (charging or already full). The simulator reports "unknown".
    var isCharging: Bool {
        switch UIDevice.current.batteryState {
        case .charging, .full: true
        case .unknown: Self.isSimulator
        default: false
        }
    }

    private static var isSimulator: Bool {
        #if targetEnvironment(simulator)
        true
        #else
        false
        #endif
    }

    /// True when the screen is being kept on right now.
    var isActive: Bool { UIApplication.shared.isIdleTimerDisabled }

    func update() {
        UIDevice.current.isBatteryMonitoringEnabled = enabled && chargingOnly
        let keepOn = enabled && (!chargingOnly || isCharging)
        if UIApplication.shared.isIdleTimerDisabled != keepOn {
            UIApplication.shared.isIdleTimerDisabled = keepOn
        }
    }
}
