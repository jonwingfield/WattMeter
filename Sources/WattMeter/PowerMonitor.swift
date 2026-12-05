import AppKit
import Combine
import Foundation
import ServiceManagement

/// Central power-sampling controller that polls `AppleSMC` and `AppleSmartBattery`,
/// maintains rolling history statistics, and synchronizes user preferences.
@MainActor
final class PowerMonitor: ObservableObject {
    @Published private(set) var current: PowerSnapshot
    @Published private(set) var history: [PowerHistoryPoint] = []
    @Published private(set) var peakSystemWatts: Double = 0
    @Published private(set) var averageSystemWatts: Double = 0
    @Published var isPopoverOpen: Bool = false

    @Published var displayMode: MenuBarDisplayMode {
        didSet {
            defaults.set(displayMode.rawValue, forKey: Keys.displayMode)
            onMenuBarNeedsUpdate?()
        }
    }

    @Published var refreshInterval: TimeInterval {
        didSet {
            defaults.set(refreshInterval, forKey: Keys.refreshInterval)
            restartTimer()
        }
    }

    @Published var showDecimals: Bool {
        didSet {
            defaults.set(showDecimals, forKey: Keys.showDecimals)
            onMenuBarNeedsUpdate?()
        }
    }

    @Published var showMenuBarIcon: Bool {
        didSet {
            defaults.set(showMenuBarIcon, forKey: Keys.showMenuBarIcon)
            onMenuBarNeedsUpdate?()
        }
    }

    @Published var showBatteryPercent: Bool {
        didSet {
            defaults.set(showBatteryPercent, forKey: Keys.showBatteryPercent)
            onMenuBarNeedsUpdate?()
        }
    }

    @Published var colorCodeMenuBar: Bool {
        didSet {
            defaults.set(colorCodeMenuBar, forKey: Keys.colorCodeMenuBar)
            onMenuBarNeedsUpdate?()
        }
    }

    @Published var batteryHistoryWindow: BatteryHistoryWindow {
        didSet {
            defaults.set(batteryHistoryWindow.rawValue, forKey: Keys.batteryHistoryWindow)
        }
    }

    @Published var launchAtLogin: Bool {
        didSet {
            guard launchAtLogin != oldValue else { return }
            updateLaunchAtLogin(enabled: launchAtLogin)
        }
    }

    let chipName: String
    let batteryHistory = BatteryHistoryStore()
    let appEnergy = AppEnergyMonitor()
    var onMenuBarNeedsUpdate: (() -> Void)?

    private let smc = SMCClient()
    private let defaults = UserDefaults.standard
    private let maxHistoryPoints = 120
    private var timer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var sleepObserver: NSObjectProtocol?
    private var historyCancellable: AnyCancellable?
    private var appEnergyCancellable: AnyCancellable?

    private enum Keys {
        static let displayMode = "wattmeter.displayMode"
        static let refreshInterval = "wattmeter.refreshInterval"
        static let showDecimals = "wattmeter.showDecimals"
        static let showMenuBarIcon = "wattmeter.showMenuBarIcon"
        static let showBatteryPercent = "wattmeter.showBatteryPercent"
        static let colorCodeMenuBar = "wattmeter.colorCodeMenuBar"
        static let batteryHistoryWindow = "wattmeter.batteryHistoryWindow"
    }

    init() {
        self.chipName = Self.readChipName()

        let savedMode = defaults.string(forKey: Keys.displayMode)
            .flatMap(MenuBarDisplayMode.init(rawValue:)) ?? .systemLoad
        self.displayMode = savedMode

        let savedInterval = defaults.double(forKey: Keys.refreshInterval)
        self.refreshInterval = savedInterval > 0 ? savedInterval : 1.0

        if defaults.object(forKey: Keys.showDecimals) != nil {
            self.showDecimals = defaults.bool(forKey: Keys.showDecimals)
        } else {
            self.showDecimals = true
        }

        if defaults.object(forKey: Keys.showMenuBarIcon) != nil {
            self.showMenuBarIcon = defaults.bool(forKey: Keys.showMenuBarIcon)
        } else {
            self.showMenuBarIcon = true
        }

        if defaults.object(forKey: Keys.showBatteryPercent) != nil {
            self.showBatteryPercent = defaults.bool(forKey: Keys.showBatteryPercent)
        } else {
            self.showBatteryPercent = true
        }

        self.colorCodeMenuBar = defaults.bool(forKey: Keys.colorCodeMenuBar)
        self.batteryHistoryWindow = defaults.string(forKey: Keys.batteryHistoryWindow)
            .flatMap(BatteryHistoryWindow.init(rawValue:)) ?? .twentyFourHours
        self.launchAtLogin = SMAppService.mainApp.status == .enabled

        let initial = Self.sample(smc: smc)
        self.current = initial
        self.peakSystemWatts = initial.systemWatts
        self.averageSystemWatts = initial.systemWatts
        self.history = [
            PowerHistoryPoint(
                timestamp: initial.timestamp,
                systemWatts: initial.systemWatts,
                wallWatts: initial.wallWatts,
                batteryNetWatts: initial.batteryNetWatts
            )
        ]
        self.batteryHistory.record(snapshot: initial)

        // Forward background backfill and per-app energy updates so SwiftUI refreshes immediately.
        historyCancellable = batteryHistory.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        appEnergyCancellable = appEnergy.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.smc.reconnect()
                self?.tick()
                self?.batteryHistory.backfillFromSystemLog()
            }
        }

        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.batteryHistory.flushToDisk()
            }
        }

        restartTimer()
    }

    deinit {
        timer?.invalidate()
        if let observer = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        if let observer = sleepObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    func flushHistory() {
        batteryHistory.flushToDisk()
    }

    func resetSessionStats() {
        peakSystemWatts = current.systemWatts
        history = [
            PowerHistoryPoint(
                timestamp: current.timestamp,
                systemWatts: current.systemWatts,
                wallWatts: current.wallWatts,
                batteryNetWatts: current.batteryNetWatts
            )
        ]
        averageSystemWatts = current.systemWatts
    }

    func tick() {
        let snapshot = Self.sample(smc: smc)
        current = snapshot
        batteryHistory.record(snapshot: snapshot)
        appEnergy.pollIfDue(snapshot: snapshot, isPopoverOpen: isPopoverOpen)

        if snapshot.systemWatts > peakSystemWatts {
            peakSystemWatts = snapshot.systemWatts
        }

        history.append(
            PowerHistoryPoint(
                timestamp: snapshot.timestamp,
                systemWatts: snapshot.systemWatts,
                wallWatts: snapshot.wallWatts,
                batteryNetWatts: snapshot.batteryNetWatts
            )
        )
        if history.count > maxHistoryPoints {
            history.removeFirst(history.count - maxHistoryPoints)
        }

        let avgWindow = history.suffix(60)
        let sum = avgWindow.reduce(0.0) { $0 + $1.systemWatts }
        averageSystemWatts = avgWindow.isEmpty ? snapshot.systemWatts : (sum / Double(avgWindow.count))

        onMenuBarNeedsUpdate?()
    }

    private func restartTimer() {
        timer?.invalidate()
        let interval = max(0.5, refreshInterval)
        let newTimer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.tick()
            }
        }
        newTimer.tolerance = min(0.15, interval * 0.15)
        RunLoop.main.add(newTimer, forMode: .common)
        timer = newTimer
    }

    private func updateLaunchAtLogin(enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            // Revert UI toggle to actual system registration state on failure.
            let actual = SMAppService.mainApp.status == .enabled
            if launchAtLogin != actual {
                launchAtLogin = actual
            }
        }
    }

    /// Performs a single synchronous hardware read (reused by `--probe` CLI verification).
    nonisolated static func sample(smc: SMCClient) -> PowerSnapshot {
        let battery = BatteryTelemetry.read()

        let rawPSTR = smc.readDouble("PSTR").flatMap { ($0 >= 0 && $0 < 350) ? $0 : nil }
        let rawPDTR = smc.readDouble("PDTR").flatMap { ($0 >= 0 && $0 < 350) ? $0 : nil }
        let rawPHPC = smc.readDouble("PHPC").flatMap { ($0 >= 0 && $0 < 250) ? $0 : nil }
            ?? smc.readDouble("PPSM").flatMap { ($0 >= 0 && $0 < 250) ? $0 : nil }
        let rawPDBR = smc.readDouble("PDBR").flatMap { ($0 >= 0 && $0 < 100) ? $0 : nil }

        let rawVD0R = smc.readDouble("VD0R").flatMap { ($0 >= 0 && $0 < 40) ? $0 : nil }
        let rawID0R = smc.readDouble("ID0R").flatMap { ($0 >= 0 && $0 < 20) ? $0 : nil }

        let rawB0AV = smc.readDouble("B0AV").flatMap { ($0 >= 5000 && $0 <= 20000) ? ($0 / 1000.0) : nil }
        let rawB0AC = smc.readDouble("B0AC").flatMap { (abs($0) <= 20000) ? ($0 / 1000.0) : nil }

        let fanLeft = smc.readDouble("F0Ac").flatMap { ($0 >= 0 && $0 < 12000) ? $0 : nil }
        let fanRight = smc.readDouble("F1Ac").flatMap { ($0 >= 0 && $0 < 12000) ? $0 : nil }

        let usedSMC = rawPSTR != nil || rawPDTR != nil

        let wallWatts: Double
        if let pdtr = rawPDTR {
            wallWatts = pdtr
        } else if let telIn = battery?.telemetrySystemPowerInW, telIn >= 0 {
            wallWatts = telIn
        } else {
            wallWatts = 0
        }

        let systemWatts: Double
        if let pstr = rawPSTR {
            systemWatts = pstr
        } else if let telLoad = battery?.telemetrySystemLoadW, telLoad >= 0 {
            systemWatts = telLoad
        } else if let bat = battery {
            systemWatts = abs(bat.batteryPowerW)
        } else {
            systemWatts = 0
        }

        let batteryVoltageV = rawB0AV ?? (battery.map { $0.voltageV > 0 ? $0.voltageV : nil } ?? nil)
        let batteryCurrentA = rawB0AC ?? battery?.instantAmperageA

        let batteryNetWatts: Double
        if let bv = rawB0AV, let ba = rawB0AC {
            batteryNetWatts = bv * ba
        } else if let telBat = battery?.telemetryBatteryPowerW {
            batteryNetWatts = telBat
        } else if let bat = battery {
            batteryNetWatts = bat.batteryPowerW
        } else {
            batteryNetWatts = wallWatts - systemWatts
        }

        return PowerSnapshot(
            timestamp: Date(),
            systemWatts: max(0, systemWatts),
            wallWatts: max(0, wallWatts),
            batteryNetWatts: batteryNetWatts,
            socWatts: rawPHPC,
            displayWatts: rawPDBR,
            wallVoltageV: rawVD0R,
            wallCurrentA: rawID0R,
            batteryVoltageV: batteryVoltageV,
            batteryCurrentA: batteryCurrentA,
            fanLeftRPM: fanLeft,
            fanRightRPM: fanRight,
            battery: battery,
            usedSMCSensors: usedSMC
        )
    }

    private static func readChipName() -> String {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        guard size > 1 else { return "Apple Silicon" }
        var buffer = [CChar](repeating: 0, count: size)
        sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0)
        let raw = String(cString: buffer).trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? "Apple Silicon" : raw
    }
}
