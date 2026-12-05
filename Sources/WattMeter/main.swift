import AppKit
import Foundation

// CLI diagnostic mode: `WattMeter --probe` prints a live hardware power reading and exits.
if CommandLine.arguments.contains("--probe") {
    let smc = SMCClient()
    let snap = PowerMonitor.sample(smc: smc)
    let socStr = snap.socWatts.map { String(format: "%.2fW", $0) } ?? "n/a"
    let dispStr = snap.displayWatts.map { String(format: "%.2fW", $0) } ?? "n/a"
    let fansStr = "\(snap.fanLeftRPM.map { String(format: "%.0f", $0) } ?? "-") / \(snap.fanRightRPM.map { String(format: "%.0f", $0) } ?? "-") RPM"
    let batPct = snap.battery.map { "\($0.chargePercent)%" } ?? "n/a"
    print("WattMeter probe (SMC=\(snap.usedSMCSensors)):")
    print("  System Load:  \(String(format: "%.2fW", snap.systemWatts))")
    print("  Wall Input:   \(String(format: "%.2fW", snap.wallWatts))")
    print("  Battery Net:  \(String(format: "%+.2fW", snap.batteryNetWatts)) (\(batPct), \(snap.flowState.label))")
    print("  SoC Package:  \(socStr)")
    print("  Display:      \(dispStr)")
    print("  Fans:         \(fansStr)")
    print("  Menu Bar:     \(snap.menuBarText(mode: .systemLoad, showDecimals: true))")
    exit(0)
}

if CommandLine.arguments.contains("--probe-apps") {
    MainActor.assumeIsolated {
        let smc = SMCClient()
        let appMon = AppEnergyMonitor()
        Thread.sleep(forTimeInterval: 1.5)
        let snap = PowerMonitor.sample(smc: smc)
        appMon.sample(snapshot: snap)
        print(String(format: "System=%.1fW SoC=%.1fW HostCPU=%.1f%% UserCPU=%.1f%%", snap.systemWatts, snap.socWatts ?? 0, appMon.totalHostCpuPercent, appMon.totalUserCpuPercent))
        for app in appMon.topApps.prefix(8) {
            print(String(format: "  %-24s ~%4.1fW  %4.1f%%  EI=%5.1f  cpu=%5.1f%%  procs=%d", (app.name as NSString).utf8String!, app.estimatedWatts, app.sharePercent, app.energyImpact, app.cpuPercent, app.processCount))
        }
    }
    exit(0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
