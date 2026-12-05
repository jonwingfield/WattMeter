import Foundation
import IOKit

/// Snapshot of IORegistry `AppleSmartBattery` properties (including `PowerTelemetryData` and PD adapter details).
struct BatterySnapshot {
    let chargePercent: Int
    let isExternalConnected: Bool
    let isCharging: Bool
    let isFullyCharged: Bool
    let timeToEmptyMinutes: Int?
    let timeToFullMinutes: Int?
    let voltageV: Double
    let instantAmperageA: Double
    let batteryPowerW: Double
    let telemetrySystemLoadW: Double?
    let telemetrySystemPowerInW: Double?
    let telemetryBatteryPowerW: Double?
    let adapterMaxWatts: Int?
    let adapterVoltageV: Double?
    let adapterMaxCurrentA: Double?
    let adapterDescription: String?
    let cycleCount: Int?
    let healthPercent: Double?
    let temperatureC: Double?
}

/// Reads `AppleSmartBattery` from IORegistry without requiring elevated privileges.
enum BatteryTelemetry {
    static func read() -> BatterySnapshot? {
        let service = IOServiceGetMatchingService(
            kIOMainPortDefault,
            IOServiceMatching("AppleSmartBattery")
        )
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        var rawProps: Unmanaged<CFMutableDictionary>?
        let kr = IORegistryEntryCreateCFProperties(service, &rawProps, kCFAllocatorDefault, 0)
        guard kr == kIOReturnSuccess,
              let dict = rawProps?.takeRetainedValue() as? [String: Any] else {
            return nil
        }

        let currentCapacity = intValue(dict["CurrentCapacity"]) ?? 0
        let maxCapacity = max(intValue(dict["MaxCapacity"]) ?? 100, 1)
        let chargePercent = min(max((currentCapacity * 100) / maxCapacity, 0), 100)

        let isExternal = (dict["ExternalConnected"] as? Bool) ?? false
        let isCharging = (dict["IsCharging"] as? Bool) ?? false
        let isFullyCharged = (dict["FullyCharged"] as? Bool) ?? false

        let rawEmpty = intValue(dict["AvgTimeToEmpty"])
        let timeToEmpty = (rawEmpty != nil && rawEmpty! > 0 && rawEmpty! < 65535) ? rawEmpty : nil

        let rawFull = intValue(dict["AvgTimeToFull"])
        let timeToFull = (rawFull != nil && rawFull! > 0 && rawFull! < 65535) ? rawFull : nil

        let voltageMV = Double(intValue(dict["Voltage"]) ?? 0)
        let voltageV = voltageMV / 1000.0
        let amperageMA = Double(signedInt64(dict["InstantAmperage"]) ?? 0)
        let amperageA = amperageMA / 1000.0
        let batteryPowerW = voltageV * amperageA

        let telemetry = dict["PowerTelemetryData"] as? [String: Any]
        let telemetrySystemLoadW = telemetry.flatMap { signedInt64($0["SystemLoad"]) }.map { Double($0) / 1000.0 }
        let telemetrySystemPowerInW = telemetry.flatMap { signedInt64($0["SystemPowerIn"]) }.map { Double($0) / 1000.0 }
        let telemetryBatteryPowerW = telemetry.flatMap { signedInt64($0["BatteryPower"]) }.map { Double($0) / 1000.0 }

        let adapter = dict["AdapterDetails"] as? [String: Any]
        let adapterMaxWatts = adapter.flatMap { intValue($0["Watts"]) }
        let adapterVoltageV = adapter.flatMap { intValue($0["AdapterVoltage"]) }.map { Double($0) / 1000.0 }
        let adapterMaxCurrentA = adapter.flatMap { intValue($0["Current"]) }.map { Double($0) / 1000.0 }
        let adapterDescription = adapter?["Description"] as? String

        let cycleCount = intValue(dict["CycleCount"])

        let batteryData = dict["BatteryData"] as? [String: Any]
        let rawMaxCap = batteryData.flatMap { intValue($0["AppleRawMaxCapacity"]) }
            ?? intValue(dict["AppleRawMaxCapacity"])
        let designCap = batteryData.flatMap { intValue($0["DesignCapacity"]) }
            ?? intValue(dict["DesignCapacity"])
        var healthPercent: Double? = nil
        if let rawMax = rawMaxCap, let design = designCap, design > 0 {
            healthPercent = min((Double(rawMax) / Double(design)) * 100.0, 100.0)
        }

        // AppleSmartBattery reports temperature in centi-degrees Celsius (e.g. 3379 -> 33.79°C)
        // or decikelvin on older firmware. Check BatteryPack or root Temperature.
        let tempRaw = readPackTemperatureRaw(parent: service)
            ?? intValue(dict["Temperature"])
        let temperatureC: Double? = tempRaw.flatMap { raw in
            if raw > 2000 && raw < 4500 {
                // Centi-degrees Celsius (20.00°C .. 45.00°C) or decikelvin (200K..450K -> 2731..3500)
                // On M-series AppleSmartBatteryPack, Temperature is in centi-degrees C (e.g. 3379 = 33.79°C)
                // whereas root Temperature on older Macs was decikelvin (e.g. 3060 = 32.85°C).
                let asCentiC = Double(raw) / 100.0
                if asCentiC >= 10.0 && asCentiC <= 65.0 {
                    return asCentiC
                }
            }
            return nil
        }

        return BatterySnapshot(
            chargePercent: chargePercent,
            isExternalConnected: isExternal,
            isCharging: isCharging,
            isFullyCharged: isFullyCharged,
            timeToEmptyMinutes: timeToEmpty,
            timeToFullMinutes: timeToFull,
            voltageV: voltageV,
            instantAmperageA: amperageA,
            batteryPowerW: batteryPowerW,
            telemetrySystemLoadW: telemetrySystemLoadW,
            telemetrySystemPowerInW: telemetrySystemPowerInW,
            telemetryBatteryPowerW: telemetryBatteryPowerW,
            adapterMaxWatts: adapterMaxWatts,
            adapterVoltageV: adapterVoltageV,
            adapterMaxCurrentA: adapterMaxCurrentA,
            adapterDescription: adapterDescription,
            cycleCount: cycleCount,
            healthPercent: healthPercent,
            temperatureC: temperatureC
        )
    }

    private static func readPackTemperatureRaw(parent: io_registry_entry_t) -> Int? {
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(parent, kIOServicePlane, &iterator) == kIOReturnSuccess else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        var child = IOIteratorNext(iterator)
        while child != 0 {
            defer {
                IOObjectRelease(child)
                child = IOIteratorNext(iterator)
            }
            var rawProps: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(child, &rawProps, kCFAllocatorDefault, 0) == kIOReturnSuccess,
               let dict = rawProps?.takeRetainedValue() as? [String: Any],
               let batteryData = dict["BatteryData"] as? [String: Any],
               let temp = intValue(batteryData["Temperature"]) {
                return temp
            }
        }
        return nil
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let n = value as? NSNumber {
            return n.intValue
        }
        return nil
    }

    private static func signedInt64(_ value: Any?) -> Int64? {
        if let n = value as? NSNumber {
            return n.int64Value
        }
        return nil
    }
}
