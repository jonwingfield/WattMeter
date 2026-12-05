import Foundation

/// Selectable time window for the Battery History chart.
enum BatteryHistoryWindow: String, CaseIterable, Identifiable {
    case oneHour = "1h"
    case sixHours = "6h"
    case twelveHours = "12h"
    case twentyFourHours = "24h"
    case sevenDays = "7d"

    var id: String { rawValue }

    var label: String { rawValue }

    var durationSeconds: TimeInterval {
        switch self {
        case .oneHour: return 3600
        case .sixHours: return 6 * 3600
        case .twelveHours: return 12 * 3600
        case .twentyFourHours: return 24 * 3600
        case .sevenDays: return 7 * 86400
        }
    }
}

/// Single persisted battery telemetry data point used by the 24-hour battery graph.
struct BatteryHistorySample: Codable, Identifiable, Equatable {
    var id: TimeInterval { timestamp.timeIntervalSince1970 }
    let timestamp: Date
    let chargePercent: Int
    let isCharging: Bool
    let isExternalConnected: Bool
    let systemWatts: Double?
}

/// Persists up to 7 days of battery level history to `~/Library/Application Support/WattMeter/battery-history.json`
/// and asynchronously backfills historical wake/sleep/charge transitions from `pmset -g log`
/// so a multi-day timeline is available immediately even after restarts or long sleep intervals.
@MainActor
final class BatteryHistoryStore: ObservableObject {
    @Published private(set) var samples: [BatteryHistorySample] = []

    private let maxRetentionSeconds: TimeInterval = 7.5 * 86400
    private let sampleIntervalSeconds: TimeInterval = 60
    private let storageURL: URL
    private var lastRecordedAt: Date = .distantPast
    private var lastRecordedPercent: Int = -1
    private var lastRecordedExternal: Bool?
    private var lastRecordedCharging: Bool?
    private var lastDiskSaveAt: Date = .distantPast

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dir = appSupport.appendingPathComponent("WattMeter", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.storageURL = dir.appendingPathComponent("battery-history.json")

        loadFromDisk()
        backfillFromSystemLog()
    }

    /// Records a live snapshot when enough time has elapsed (60s) or when charge % / power state changes.
    func record(snapshot: PowerSnapshot) {
        guard let bat = snapshot.battery else { return }
        let now = snapshot.timestamp
        let percentChanged = bat.chargePercent != lastRecordedPercent
        let stateChanged = (bat.isExternalConnected != lastRecordedExternal)
            || (bat.isCharging != lastRecordedCharging)
        let intervalElapsed = now.timeIntervalSince(lastRecordedAt) >= sampleIntervalSeconds

        guard percentChanged || stateChanged || intervalElapsed else { return }

        let entry = BatteryHistorySample(
            timestamp: now,
            chargePercent: bat.chargePercent,
            isCharging: bat.isCharging || snapshot.flowState == .charging,
            isExternalConnected: bat.isExternalConnected,
            systemWatts: snapshot.systemWatts
        )

        lastRecordedAt = now
        lastRecordedPercent = bat.chargePercent
        lastRecordedExternal = bat.isExternalConnected
        lastRecordedCharging = entry.isCharging

        appendAndPrune(entry)

        if stateChanged || percentChanged || now.timeIntervalSince(lastDiskSaveAt) >= sampleIntervalSeconds {
            saveToDisk()
        }
    }

    func flushToDisk() {
        saveToDisk()
    }

    /// Returns samples covering the requested lookback window, including the last anchor point
    /// immediately prior to the window start so the chart edge connects cleanly.
    func samples(for window: BatteryHistoryWindow, now: Date = Date()) -> [BatteryHistorySample] {
        let cutoff = now.addingTimeInterval(-window.durationSeconds)
        guard !samples.isEmpty else { return [] }

        var result: [BatteryHistorySample] = []
        if let prior = samples.last(where: { $0.timestamp < cutoff }) {
            result.append(prior)
        }
        result.append(contentsOf: samples.filter { $0.timestamp >= cutoff })
        return result
    }

    /// Parses the last 24 hours of macOS `pmset -g log` off the main thread and merges
    /// any missing historical charge/AC points without overwriting live WattMeter samples.
    func backfillFromSystemLog() {
        let retention = maxRetentionSeconds
        Task.detached(priority: .utility) {
            let parsed = Self.parsePmsetLog(maxAgeSeconds: retention)
            guard !parsed.isEmpty else { return }
            await MainActor.run { [weak self] in
                self?.mergeBackfilledSamples(parsed)
            }
        }
    }

    // MARK: - Persistence & Merging

    private func appendAndPrune(_ entry: BatteryHistorySample) {
        if let last = samples.last, abs(entry.timestamp.timeIntervalSince(last.timestamp)) < 2.0 {
            samples[samples.count - 1] = entry
        } else {
            samples.append(entry)
        }
        pruneOldSamples(reference: entry.timestamp)
    }

    private func pruneOldSamples(reference: Date = Date()) {
        let cutoff = reference.addingTimeInterval(-maxRetentionSeconds)
        if let firstValid = samples.firstIndex(where: { $0.timestamp >= cutoff }), firstValid > 0 {
            samples.removeFirst(firstValid)
        }
    }

    private func mergeBackfilledSamples(_ backfilled: [BatteryHistorySample]) {
        let now = Date()
        let cutoff = now.addingTimeInterval(-maxRetentionSeconds)

        var merged = samples.filter { $0.timestamp >= cutoff }
        // Index existing samples into 60-second buckets for O(1) dedup against pmset backfill.
        var existingBuckets = Set<Int>(minimumCapacity: merged.count)
        for existing in merged {
            existingBuckets.insert(Int(existing.timestamp.timeIntervalSince1970 / 60.0))
        }

        for item in backfilled where item.timestamp >= cutoff && item.timestamp <= now {
            let bucket = Int(item.timestamp.timeIntervalSince1970 / 60.0)
            if !existingBuckets.contains(bucket) && !existingBuckets.contains(bucket - 1) && !existingBuckets.contains(bucket + 1) {
                merged.append(item)
                existingBuckets.insert(bucket)
            }
        }

        merged.sort { $0.timestamp < $1.timestamp }
        samples = Self.thinRedundantSamples(merged, now: now)
        saveToDisk()
    }

    /// Keeps ~1-minute resolution for the last 24h and ~5-minute resolution for older history
    /// while always preserving every percentage or AC/charging state transition.
    private nonisolated static func thinRedundantSamples(
        _ sorted: [BatteryHistorySample],
        now: Date = Date()
    ) -> [BatteryHistorySample] {
        guard sorted.count > 2 else { return sorted }
        let recentCutoff = now.addingTimeInterval(-24 * 3600)
        var kept: [BatteryHistorySample] = []
        kept.reserveCapacity(sorted.count)

        for sample in sorted {
            guard let prev = kept.last else {
                kept.append(sample)
                continue
            }
            let sameState = prev.chargePercent == sample.chargePercent
                && prev.isExternalConnected == sample.isExternalConnected
                && prev.isCharging == sample.isCharging
            let dt = sample.timestamp.timeIntervalSince(prev.timestamp)
            let minGap: TimeInterval = sample.timestamp >= recentCutoff ? 55.0 : 300.0
            if !sameState || dt >= minGap {
                kept.append(sample)
            }
        }
        return kept
    }

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: storageURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let loaded = try? decoder.decode([BatteryHistorySample].self, from: data) else { return }

        let cutoff = Date().addingTimeInterval(-maxRetentionSeconds)
        samples = loaded
            .filter { $0.timestamp >= cutoff }
            .sorted { $0.timestamp < $1.timestamp }

        if let last = samples.last {
            lastRecordedAt = last.timestamp
            lastRecordedPercent = last.chargePercent
            lastRecordedExternal = last.isExternalConnected
            lastRecordedCharging = last.isCharging
        }
    }

    private func saveToDisk() {
        lastDiskSaveAt = Date()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(samples) else { return }
        try? data.write(to: storageURL, options: .atomic)
    }

    // MARK: - pmset -g log Parser

    private nonisolated static func parsePmsetLog(maxAgeSeconds: TimeInterval) -> [BatteryHistorySample] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["-g", "log"]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return []
        }

        let outputData = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        guard let text = String(data: outputData, encoding: .utf8), !text.isEmpty else {
            return []
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss Z"

        let now = Date()
        let cutoff = now.addingTimeInterval(-maxAgeSeconds)
        var results: [BatteryHistorySample] = []

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = Substring(rawLine)
            guard line.count >= 25, line.contains("Charge:") else { continue }

            let tsPrefix = String(line.prefix(25))
            guard let date = formatter.date(from: tsPrefix), date >= cutoff, date <= now else {
                continue
            }

            guard let charge = extractChargePercent(from: line) else { continue }

            let isAC = line.contains("Using AC") || line.contains("Using ac")
            let isCharging = isAC && charge < 100

            results.append(
                BatteryHistorySample(
                    timestamp: date,
                    chargePercent: charge,
                    isCharging: isCharging,
                    isExternalConnected: isAC,
                    systemWatts: nil
                )
            )
        }

        results.sort { $0.timestamp < $1.timestamp }
        return thinRedundantSamples(results)
    }

    private nonisolated static func extractChargePercent(from line: Substring) -> Int? {
        guard let range = line.range(of: "Charge:") else { return nil }
        var idx = range.upperBound
        while idx < line.endIndex && line[idx] == " " {
            idx = line.index(after: idx)
        }
        var digits = ""
        while idx < line.endIndex, line[idx].isNumber {
            digits.append(line[idx])
            idx = line.index(after: idx)
        }
        guard let val = Int(digits), val >= 0, val <= 100 else { return nil }
        return val
    }
}
