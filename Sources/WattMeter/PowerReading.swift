import Foundation

/// Controls which metric is rendered directly inside the macOS menu bar.
enum MenuBarDisplayMode: String, CaseIterable, Identifiable {
    case systemLoad = "system"
    case systemAndBattery = "system_battery"
    case batteryNet = "battery"
    case wallInput = "wall"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .systemLoad: return "System Load"
        case .systemAndBattery: return "System + Battery"
        case .batteryNet: return "Battery Net"
        case .wallInput: return "Wall Input"
        }
    }

    var shortLabel: String {
        switch self {
        case .systemLoad: return "System"
        case .systemAndBattery: return "Sys + Bat"
        case .batteryNet: return "Battery"
        case .wallInput: return "Wall"
        }
    }
}

/// High-level electrical flow state for display badges and subtle tinting.
enum PowerFlowState: Equatable {
    case charging
    case onACIdle
    case onACDraining
    case onBattery
    case fullyCharged

    var label: String {
        switch self {
        case .charging: return "Charging"
        case .onACIdle: return "AC Power"
        case .onACDraining: return "AC + Battery Assist"
        case .onBattery: return "On Battery"
        case .fullyCharged: return "Fully Charged"
        }
    }

    var symbolName: String {
        switch self {
        case .charging: return "bolt.fill"
        case .onACIdle, .fullyCharged: return "powerplug.fill"
        case .onACDraining: return "bolt.trianglebadge.exclamationmark.fill"
        case .onBattery: return "battery.75percent"
        }
    }
}

/// Complete, immutable snapshot of live Mac power telemetry at a single sampling instant.
struct PowerSnapshot {
    let timestamp: Date
    let systemWatts: Double
    let wallWatts: Double
    let batteryNetWatts: Double
    let socWatts: Double?
    let displayWatts: Double?
    let wallVoltageV: Double?
    let wallCurrentA: Double?
    let batteryVoltageV: Double?
    let batteryCurrentA: Double?
    let fanLeftRPM: Double?
    let fanRightRPM: Double?
    let battery: BatterySnapshot?
    let usedSMCSensors: Bool

    var otherBoardWatts: Double {
        let accounted = (socWatts ?? 0) + (displayWatts ?? 0)
        return max(0, systemWatts - accounted)
    }

    var flowState: PowerFlowState {
        let external = battery?.isExternalConnected ?? (wallWatts > 0.5)
        if !external {
            return .onBattery
        }
        if battery?.isFullyCharged == true && abs(batteryNetWatts) < 1.0 {
            return .fullyCharged
        }
        if batteryNetWatts > 0.75 || battery?.isCharging == true {
            return .charging
        }
        if batteryNetWatts < -1.0 {
            return .onACDraining
        }
        return .onACIdle
    }

    /// Formats the compact text shown in the macOS menu bar.
    func menuBarText(mode: MenuBarDisplayMode, showDecimals: Bool) -> String {
        switch mode {
        case .systemLoad:
            return Self.formatWatts(systemWatts, decimals: showDecimals, signed: false)

        case .batteryNet:
            return Self.formatWatts(batteryNetWatts, decimals: showDecimals, signed: true)

        case .wallInput:
            if wallWatts >= 0.2 {
                return Self.formatWatts(wallWatts, decimals: showDecimals, signed: false)
            }
            return Self.formatWatts(systemWatts, decimals: showDecimals, signed: false)

        case .systemAndBattery:
            let sys = Self.formatWatts(systemWatts, decimals: showDecimals, signed: false)
            if abs(batteryNetWatts) >= 0.5 && (battery?.isExternalConnected ?? (wallWatts > 0.5)) {
                let bat = Self.formatWatts(batteryNetWatts, decimals: false, signed: true)
                return "\(sys) \(bat)"
            }
            return sys
        }
    }

    static func formatWatts(_ value: Double, decimals: Bool, signed: Bool) -> String {
        let clamped = abs(value) < 0.05 ? 0.0 : value
        let prefix: String
        if signed {
            if clamped > 0.05 {
                prefix = "+"
            } else if clamped < -0.05 {
                prefix = "-"
            } else {
                prefix = ""
            }
        } else {
            prefix = ""
        }

        let magnitude = abs(clamped)
        if decimals && magnitude < 100.0 {
            return String(format: "%@%.1fW", prefix, magnitude)
        } else {
            return String(format: "%@%.0fW", prefix, magnitude.rounded())
        }
    }

    static func formatDuration(minutes: Int) -> String {
        let h = minutes / 60
        let m = minutes % 60
        if h > 0 {
            return "\(h)h \(m)m"
        }
        return "\(m)m"
    }
}

/// Lightweight data point stored in the rolling history ring buffer for the live chart.
struct PowerHistoryPoint: Identifiable {
    let id = UUID()
    let timestamp: Date
    let systemWatts: Double
    let wallWatts: Double
    let batteryNetWatts: Double
}
