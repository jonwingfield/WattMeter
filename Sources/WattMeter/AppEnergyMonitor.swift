import AppKit
import Darwin
import Foundation

/// Aggregated energy consumption estimate for a single macOS application (rolling up all
/// helper, renderer, and child processes under the parent app bundle).
struct AppEnergyEntry: Identifiable {
    let id: String
    let name: String
    let icon: NSImage?
    let processCount: Int
    /// Activity Monitor–style weighted Energy Impact (QoS-weighted CPU% + wakeups + disk I/O).
    let energyImpact: Double
    /// Relative share of total active system energy impact (`0...100`).
    let sharePercent: Double
    /// Estimated share of active SoC watts (`~W`), clearly bounded by active CPU share.
    let estimatedWatts: Double
    /// Raw combined CPU percentage across all processes belonging to this app.
    let cpuPercent: Double
}

/// Lightweight, unprivileged per-app energy monitor built on `proc_pid_rusage (RUSAGE_INFO_V6)`
/// and `host_processor_info` (no `sudo` required).
///
/// Groups helper/renderer subprocesses into their parent `.app` bundle, smooths deltas with an
/// exponential moving average, and estimates each app's proportional share of active SoC watts.
@MainActor
final class AppEnergyMonitor: ObservableObject {
    @Published private(set) var topApps: [AppEnergyEntry] = []
    @Published private(set) var totalUserCpuPercent: Double = 0
    @Published private(set) var totalHostCpuPercent: Double = 0

    private struct PidSnapshot {
        let userTicks: UInt64
        let sysTicks: UInt64
        let qosHighTicks: UInt64
        let qosDefaultTicks: UInt64
        let qosLowTicks: UInt64
        let wakeups: UInt64
        let diskBytes: UInt64
    }

    private struct HostCpuTicks {
        let user: UInt64
        let system: UInt64
        let nice: UInt64
        let idle: UInt64

        var active: UInt64 { user &+ system &+ nice }
        var total: UInt64 { active &+ idle }
    }

    private struct ResolvedApp {
        let key: String
        let name: String
        let bundlePath: String?
    }

    private struct SmoothedApp {
        let key: String
        let name: String
        let bundlePath: String?
        var impact: Double
        var cpuPercent: Double
        var processCount: Int
    }

    private let nsPerTick: Double
    private let coreCount: Int
    private var previousPids: [pid_t: PidSnapshot] = [:]
    private var previousHostTicks: HostCpuTicks?
    private var previousTimestamp: Date?
    private var smoothedByApp: [String: SmoothedApp] = [:]
    private var pidResolutionCache: [pid_t: ResolvedApp] = [:]
    private var iconCache: [String: NSImage] = [:]

    /// Poll cadence: 2s while popover is visible, 5s in background so Top Apps is populated
    /// the instant the user clicks the menu bar icon with negligible (<0.05%) CPU overhead.
    private let foregroundInterval: TimeInterval = 2.0
    private let backgroundInterval: TimeInterval = 5.0

    init() {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        self.nsPerTick = Double(tb.numer) / Double(max(tb.denom, 1))
        self.coreCount = max(ProcessInfo.processInfo.processorCount, 1)

        // Capture initial baseline so the first delta is ready within seconds of launch.
        let now = Date()
        self.previousPids = Self.capturePidSnapshots()
        self.previousHostTicks = Self.captureHostCpuTicks()
        self.previousTimestamp = now
    }

    /// Triggers a sample when the active foreground/background cadence has elapsed.
    func pollIfDue(snapshot: PowerSnapshot, isPopoverOpen: Bool) {
        let now = snapshot.timestamp
        let minInterval = isPopoverOpen ? foregroundInterval : backgroundInterval
        if let prev = previousTimestamp, now.timeIntervalSince(prev) < minInterval {
            return
        }
        sample(snapshot: snapshot)
    }

    /// Performs a synchronous delta measurement and updates `topApps`.
    func sample(snapshot: PowerSnapshot) {
        let now = snapshot.timestamp
        let currentPids = Self.capturePidSnapshots()
        let currentHostTicks = Self.captureHostCpuTicks()

        guard let prevTime = previousTimestamp else {
            previousPids = currentPids
            previousHostTicks = currentHostTicks
            previousTimestamp = now
            return
        }

        let dt = now.timeIntervalSince(prevTime)
        guard dt >= 0.4 else { return }

        // Prune dead PIDs from the resolution cache periodically.
        if pidResolutionCache.count > 600 {
            pidResolutionCache = pidResolutionCache.filter { currentPids[$0.key] != nil }
        }

        // Compute system-wide CPU% across all cores (including root daemons & kernel_task).
        var hostCpuPct = 0.0
        if let prevHost = previousHostTicks, let curHost = currentHostTicks {
            let dActive = curHost.active >= prevHost.active ? (curHost.active - prevHost.active) : 0
            let dTotal = curHost.total >= prevHost.total ? (curHost.total - prevHost.total) : 0
            if dTotal > 0 {
                hostCpuPct = (Double(dActive) / Double(dTotal)) * Double(coreCount) * 100.0
            }
        }

        // Map running GUI applications once per sample for accurate display names.
        var runningAppsByPid: [pid_t: (name: String, bundlePath: String?)] = [:]
        var runningAppsByBundle: [String: String] = [:]
        for app in NSWorkspace.shared.runningApplications {
            let name = app.localizedName ?? app.bundleURL?.deletingPathExtension().lastPathComponent
            let path = app.bundleURL?.path
            if let name = name {
                runningAppsByPid[app.processIdentifier] = (name, path)
                if let path = path {
                    runningAppsByBundle[path] = name
                }
            }
        }

        var perAppImpact: [String: Double] = [:]
        var perAppCpu: [String: Double] = [:]
        var perAppCount: [String: Int] = [:]
        var perAppMeta: [String: ResolvedApp] = [:]
        var sumUserCpu = 0.0

        for (pid, cur) in currentPids {
            guard let prev = previousPids[pid] else { continue }

            let dUser = cur.userTicks >= prev.userTicks ? (cur.userTicks - prev.userTicks) : 0
            let dSys = cur.sysTicks >= prev.sysTicks ? (cur.sysTicks - prev.sysTicks) : 0
            let totalCpuSec = Double(dUser &+ dSys) * nsPerTick / 1e9
            let cpuPct = (totalCpuSec / dt) * 100.0

            let dHigh = cur.qosHighTicks >= prev.qosHighTicks ? (cur.qosHighTicks - prev.qosHighTicks) : 0
            let dDef = cur.qosDefaultTicks >= prev.qosDefaultTicks ? (cur.qosDefaultTicks - prev.qosDefaultTicks) : 0
            let dLow = cur.qosLowTicks >= prev.qosLowTicks ? (cur.qosLowTicks - prev.qosLowTicks) : 0
            let qosWeightedSec = (Double(dHigh) * 1.35 + Double(dDef) * 1.0 + Double(dLow) * 0.40) * nsPerTick / 1e9
            let weightedCpuPct = max((qosWeightedSec / dt) * 100.0, cpuPct * 0.70)

            let dWake = cur.wakeups >= prev.wakeups ? (cur.wakeups - prev.wakeups) : 0
            let wakeupsPerSec = Double(dWake) / dt

            let dDisk = cur.diskBytes >= prev.diskBytes ? (cur.diskBytes - prev.diskBytes) : 0
            let diskMBPerSec = Double(dDisk) / (1024.0 * 1024.0) / dt

            let impact = weightedCpuPct + (wakeupsPerSec * 0.02) + (diskMBPerSec * 0.15)
            sumUserCpu += cpuPct

            guard impact >= 0.05 || cpuPct >= 0.05 else { continue }

            let resolved = resolveApp(
                pid: pid,
                runningByPid: runningAppsByPid,
                runningByBundle: runningAppsByBundle
            )
            perAppImpact[resolved.key, default: 0] += impact
            perAppCpu[resolved.key, default: 0] += cpuPct
            perAppCount[resolved.key, default: 0] += 1
            perAppMeta[resolved.key] = resolved
        }

        // Smooth with EMA so brief spikes decay gracefully without erratic row hopping.
        let alpha = 0.45
        var activeKeys = Set(perAppImpact.keys)
        activeKeys.formUnion(smoothedByApp.keys)

        for key in activeKeys {
            let newImpact = perAppImpact[key] ?? 0
            let newCpu = perAppCpu[key] ?? 0
            let count = perAppCount[key] ?? 0

            if var existing = smoothedByApp[key] {
                existing.impact = existing.impact * (1.0 - alpha) + newImpact * alpha
                existing.cpuPercent = existing.cpuPercent * (1.0 - alpha) + newCpu * alpha
                if count > 0 { existing.processCount = count }
                if existing.impact < 0.08 && existing.cpuPercent < 0.05 {
                    smoothedByApp.removeValue(forKey: key)
                } else {
                    smoothedByApp[key] = existing
                }
            } else if let meta = perAppMeta[key], newImpact >= 0.1 {
                smoothedByApp[key] = SmoothedApp(
                    key: key,
                    name: meta.name,
                    bundlePath: meta.bundlePath,
                    impact: newImpact,
                    cpuPercent: newCpu,
                    processCount: max(count, 1)
                )
            }
        }

        // Compute total denominator including unprivileged system/root CPU overhead.
        let sumSmoothedImpact = smoothedByApp.values.reduce(0.0) { $0 + $1.impact }
        let unattributedCpu = max(0, hostCpuPct - sumUserCpu)
        let totalImpactPool = max(sumSmoothedImpact + unattributedCpu, 0.01)

        // Estimate attributable active SoC watts (bounded by user CPU fraction and realistic per-core power).
        let baseSocW = snapshot.socWatts ?? max(0, snapshot.systemWatts - (snapshot.displayWatts ?? 0))
        let activeSocW = max(0, baseSocW - 0.6)
        let userCpuFraction = min(1.0, sumUserCpu / max(hostCpuPct, sumUserCpu, 1.0))
        // Cap CPU-attributed watts at ~3.5W per active core equivalent so GPU-heavy idle periods
        // don't over-attribute GPU power to a low-CPU background app.
        let maxCpuPlausibleW = max(0.2, (sumSmoothedImpact / 100.0) * 3.8)
        let attributableUserW = min(activeSocW * userCpuFraction, maxCpuPlausibleW)

        let entries: [AppEnergyEntry] = smoothedByApp.values
            .sorted { $0.impact > $1.impact }
            .prefix(12)
            .map { app in
                let share = (app.impact / totalImpactPool) * 100.0
                let estW = sumSmoothedImpact > 0
                    ? attributableUserW * (app.impact / sumSmoothedImpact)
                    : 0
                return AppEnergyEntry(
                    id: app.key,
                    name: app.name,
                    icon: icon(for: app.bundlePath),
                    processCount: app.processCount,
                    energyImpact: app.impact,
                    sharePercent: min(max(share, 0), 100),
                    estimatedWatts: max(0, estW),
                    cpuPercent: app.cpuPercent
                )
            }

        self.totalUserCpuPercent = sumUserCpu
        self.totalHostCpuPercent = max(hostCpuPct, sumUserCpu)
        self.topApps = entries

        previousPids = currentPids
        previousHostTicks = currentHostTicks
        previousTimestamp = now
    }

    // MARK: - Process Grouping & Icons

    private func resolveApp(
        pid: pid_t,
        runningByPid: [pid_t: (name: String, bundlePath: String?)],
        runningByBundle: [String: String]
    ) -> ResolvedApp {
        if let cached = pidResolutionCache[pid] {
            return cached
        }

        if let direct = runningByPid[pid] {
            let key = direct.bundlePath ?? "app:\(direct.name)"
            let resolved = ResolvedApp(key: key, name: direct.name, bundlePath: direct.bundlePath)
            pidResolutionCache[pid] = resolved
            return resolved
        }

        if let path = Self.executablePath(for: pid),
           let outerBundle = Self.outermostAppBundlePath(from: path) {
            let displayName = runningByBundle[outerBundle]
                ?? URL(fileURLWithPath: outerBundle).deletingPathExtension().lastPathComponent
            let resolved = ResolvedApp(key: outerBundle, name: displayName, bundlePath: outerBundle)
            pidResolutionCache[pid] = resolved
            return resolved
        }

        // Walk up parent PIDs briefly so helper/worker children roll into their parent `.app`.
        var ancestor = Self.parentPid(of: pid)
        for _ in 0..<3 {
            guard ancestor > 1 else { break }
            if let direct = runningByPid[ancestor] {
                let key = direct.bundlePath ?? "app:\(direct.name)"
                let resolved = ResolvedApp(key: key, name: direct.name, bundlePath: direct.bundlePath)
                pidResolutionCache[pid] = resolved
                return resolved
            }
            if let path = Self.executablePath(for: ancestor),
               let outerBundle = Self.outermostAppBundlePath(from: path) {
                let displayName = runningByBundle[outerBundle]
                    ?? URL(fileURLWithPath: outerBundle).deletingPathExtension().lastPathComponent
                let resolved = ResolvedApp(key: outerBundle, name: displayName, bundlePath: outerBundle)
                pidResolutionCache[pid] = resolved
                return resolved
            }
            ancestor = Self.parentPid(of: ancestor)
        }

        let rawName = Self.processName(for: pid)
        if rawName.hasPrefix("com.apple.WebKit") {
            let safariPath = "/Applications/Safari.app"
            let resolved = ResolvedApp(
                key: safariPath,
                name: "Safari",
                bundlePath: FileManager.default.fileExists(atPath: safariPath) ? safariPath : nil
            )
            pidResolutionCache[pid] = resolved
            return resolved
        }

        let cleanName = rawName.isEmpty ? "Process \(pid)" : rawName
        let resolved = ResolvedApp(key: "proc:\(cleanName)", name: cleanName, bundlePath: nil)
        pidResolutionCache[pid] = resolved
        return resolved
    }

    private func icon(for bundlePath: String?) -> NSImage? {
        guard let path = bundlePath else { return nil }
        if let cached = iconCache[path] {
            return cached
        }
        let img = NSWorkspace.shared.icon(forFile: path)
        img.size = NSSize(width: 16, height: 16)
        iconCache[path] = img
        return img
    }

    /// Extracts the outermost `.app` bundle path so nested helpers (e.g.
    /// `Google Chrome.app/.../Google Chrome Helper (Renderer).app/...`) roll up cleanly.
    private nonisolated static func outermostAppBundlePath(from executablePath: String) -> String? {
        guard let range = executablePath.range(of: ".app/") else { return nil }
        return String(executablePath[..<range.upperBound].dropLast())
    }

    private nonisolated static func executablePath(for pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: 4096) // PROC_PIDPATHINFO_MAXSIZE
        let len = proc_pidpath(pid, &buf, UInt32(buf.count))
        guard len > 0 else { return nil }
        return String(cString: buf)
    }

    private nonisolated static func processName(for pid: pid_t) -> String {
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let len = proc_name(pid, &buf, UInt32(buf.count))
        guard len > 0 else { return "" }
        return String(cString: buf)
    }

    private nonisolated static func parentPid(of pid: pid_t) -> pid_t {
        var info = proc_bsdinfo()
        let size = MemoryLayout<proc_bsdinfo>.stride
        let ret = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(size))
        guard ret == size else { return 0 }
        return pid_t(info.pbi_ppid)
    }

    // MARK: - Kernel Telemetry Capture

    private nonisolated static func capturePidSnapshots() -> [pid_t: PidSnapshot] {
        let maxPids = 4096
        var pids = [pid_t](repeating: 0, count: maxPids)
        let bytes = proc_listallpids(&pids, Int32(maxPids * MemoryLayout<pid_t>.stride))
        guard bytes > 0 else { return [:] }
        let count = Int(bytes) / MemoryLayout<pid_t>.stride

        var result: [pid_t: PidSnapshot] = [:]
        result.reserveCapacity(count)

        for i in 0..<count {
            let pid = pids[i]
            if pid <= 0 { continue }

            var rinfo = rusage_info_v6()
            let kr = withUnsafeMutablePointer(to: &rinfo) { ptr -> Int32 in
                ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
                    proc_pid_rusage(pid, RUSAGE_INFO_V6, rebound)
                }
            }
            guard kr == 0 else { continue }

            result[pid] = PidSnapshot(
                userTicks: rinfo.ri_user_time,
                sysTicks: rinfo.ri_system_time,
                qosHighTicks: rinfo.ri_cpu_time_qos_user_interactive &+ rinfo.ri_cpu_time_qos_user_initiated,
                qosDefaultTicks: rinfo.ri_cpu_time_qos_default &+ rinfo.ri_cpu_time_qos_legacy,
                qosLowTicks: rinfo.ri_cpu_time_qos_utility
                    &+ rinfo.ri_cpu_time_qos_background
                    &+ rinfo.ri_cpu_time_qos_maintenance,
                wakeups: rinfo.ri_pkg_idle_wkups &+ rinfo.ri_interrupt_wkups,
                diskBytes: rinfo.ri_diskio_bytesread &+ rinfo.ri_diskio_byteswritten
            )
        }
        return result
    }

    private nonisolated static func captureHostCpuTicks() -> HostCpuTicks? {
        var cpuCount: natural_t = 0
        var cpuInfo: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0

        let kr = host_processor_info(
            mach_host_self(),
            PROCESSOR_CPU_LOAD_INFO,
            &cpuCount,
            &cpuInfo,
            &infoCount
        )
        guard kr == KERN_SUCCESS, let info = cpuInfo else { return nil }
        defer {
            let byteCount = vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), byteCount)
        }

        var user: UInt64 = 0
        var system: UInt64 = 0
        var nice: UInt64 = 0
        var idle: UInt64 = 0
        let stride = Int(CPU_STATE_MAX)
        for cpu in 0..<Int(cpuCount) {
            let base = cpu * stride
            user &+= UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]))
            system &+= UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]))
            nice &+= UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]))
            idle &+= UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]))
        }
        return HostCpuTicks(user: user, system: system, nice: nice, idle: idle)
    }
}
