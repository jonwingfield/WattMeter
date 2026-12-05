import SwiftUI

/// Rich macOS menu bar popover displaying live wattage cards, a rolling power chart,
/// hardware rail breakdown (SoC, OLED display, board, fans, battery health), and preferences.
struct PopoverView: View {
    @ObservedObject var monitor: PowerMonitor
    @State private var showWallOverlay: Bool = true
    @State private var showSettings: Bool = false
    @State private var showMoreApps: Bool = false
    @State private var hoveredBatterySample: BatteryHistorySample?

    private let panelWidth: CGFloat = 344

    var body: some View {
        VStack(spacing: 12) {
            headerSection
            heroMetricsGrid
            historyChartCard
            batteryHistoryCard
            topAppsCard
            breakdownCard
            if showSettings {
                settingsCard
            }
            footerBar
        }
        .padding(16)
        .frame(width: panelWidth)
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Image(systemName: "bolt.circle.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(flowAccentColor)
                    Text("WattMeter")
                        .font(.system(size: 14, weight: .semibold))
                }
                Text(monitor.chipName)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 2) {
                HStack(spacing: 4) {
                    Circle()
                        .fill(flowAccentColor)
                        .frame(width: 6, height: 6)
                    Text(monitor.current.flowState.label)
                        .font(.system(size: 11, weight: .medium))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(flowAccentColor.opacity(0.14), in: Capsule())

                if let bat = monitor.current.battery {
                    Text(batterySubtitle(bat))
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Hero 3-Card Summary

    private var heroMetricsGrid: some View {
        HStack(spacing: 8) {
            MetricTile(
                title: "System",
                value: PowerSnapshot.formatWatts(monitor.current.systemWatts, decimals: true, signed: false),
                subtitle: "Peak \(PowerSnapshot.formatWatts(monitor.peakSystemWatts, decimals: false, signed: false))",
                accent: .orange
            )

            MetricTile(
                title: "Wall In",
                value: PowerSnapshot.formatWatts(monitor.current.wallWatts, decimals: true, signed: false),
                subtitle: wallSubtitle,
                accent: .blue
            )

            MetricTile(
                title: "Battery",
                value: PowerSnapshot.formatWatts(monitor.current.batteryNetWatts, decimals: true, signed: true),
                subtitle: batteryCurrentSubtitle,
                accent: batteryAccentColor
            )
        }
    }

    // MARK: - Live Sparkline Chart

    private var historyChartCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Power History")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if monitor.current.wallWatts > 0.5 {
                    Button {
                        showWallOverlay.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 1)
                                .fill(showWallOverlay ? Color.blue : Color.secondary.opacity(0.4))
                                .frame(width: 10, height: 2)
                            Text("Wall")
                                .font(.system(size: 10.5))
                                .foregroundStyle(showWallOverlay ? .primary : .secondary)
                        }
                    }
                    .buttonStyle(.plain)
                }
                Text("Avg \(PowerSnapshot.formatWatts(monitor.averageSystemWatts, decimals: true, signed: false))")
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            PowerHistoryChart(
                points: monitor.history,
                showWallOverlay: showWallOverlay && monitor.current.wallWatts > 0.5
            )
            .frame(height: 68)
        }
        .padding(12)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - 24h Battery History Chart

    private var batteryHistoryCard: some View {
        let now = Date()
        let window = monitor.batteryHistoryWindow
        let windowSamples = monitor.batteryHistory.samples(for: window, now: now)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                Text("Battery History")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                Picker("Window", selection: $monitor.batteryHistoryWindow) {
                    ForEach(BatteryHistoryWindow.allCases) { w in
                        Text(w.label).tag(w)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.mini)
                .frame(width: 178)
            }

            HStack(spacing: 6) {
                if let hovered = hoveredBatterySample {
                    Circle()
                        .fill(hovered.isExternalConnected ? Color.green : Color.mint)
                        .frame(width: 5, height: 5)
                    Text(hoverReadoutText(hovered))
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.primary)
                } else {
                    Text(batteryHistorySummary(samples: windowSamples, window: window))
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(Color.green.opacity(0.55))
                            .frame(width: 8, height: 4)
                        Text("Charging")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }

            BatteryHistoryChart(
                samples: windowSamples,
                window: window,
                now: now,
                hoveredSample: $hoveredBatterySample
            )
            .frame(height: 86)
        }
        .padding(12)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func hoverReadoutText(_ sample: BatteryHistorySample) -> String {
        let isToday = Calendar.current.isDateInToday(sample.timestamp)
        let timeStr = (monitor.batteryHistoryWindow == .sevenDays || !isToday)
            ? Self.hoverDateTimeFormatter.string(from: sample.timestamp)
            : Self.hoverTimeFormatter.string(from: sample.timestamp)
        let state = sample.isCharging ? "Charging" : (sample.isExternalConnected ? "AC Power" : "On Battery")
        if let w = sample.systemWatts {
            return "\(timeStr) · \(sample.chargePercent)% · \(state) · \(PowerSnapshot.formatWatts(w, decimals: true, signed: false))"
        }
        return "\(timeStr) · \(sample.chargePercent)% · \(state)"
    }

    private func batteryHistorySummary(samples: [BatteryHistorySample], window: BatteryHistoryWindow) -> String {
        guard let first = samples.first, let last = samples.last else {
            return "Collecting \(window.label) history…"
        }
        let minPct = samples.map(\.chargePercent).min() ?? last.chargePercent
        let maxPct = samples.map(\.chargePercent).max() ?? last.chargePercent
        let delta = last.chargePercent - first.chargePercent
        let deltaStr = delta == 0 ? "0%" : String(format: "%+d%%", delta)
        return "Range \(minPct)%–\(maxPct)% · Net \(deltaStr)"
    }

    private static let hoverTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "h:mm a"
        return f
    }()

    private static let hoverDateTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MMM d, h:mm a"
        return f
    }()

    // MARK: - Top Energy Consumers

    private var topAppsCard: some View {
        let limit = showMoreApps ? 8 : 4
        let apps = Array(monitor.appEnergy.topApps.prefix(limit))
        let maxImpact = max(apps.first?.energyImpact ?? 1.0, 1.0)

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Top Apps")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                if monitor.appEnergy.topApps.count > 4 {
                    Button(showMoreApps ? "Show Less" : "Show More") {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            showMoreApps.toggle()
                        }
                    }
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .buttonStyle(.plain)
                } else {
                    Text("Est. SoC · Share · EI")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                }
            }

            if apps.isEmpty {
                Text("Sampling active apps…")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 8)
            } else {
                VStack(spacing: 7) {
                    ForEach(apps) { app in
                        TopAppRow(entry: app, maxImpact: maxImpact)
                    }
                }
            }

            Text("Est. from CPU, wakeups & I/O · Excludes GPU & root daemons")
                .font(.system(size: 9))
                .foregroundStyle(.secondary.opacity(0.85))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .padding(12)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - Hardware Breakdown

    private var breakdownCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Hardware Breakdown")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)

            if monitor.current.socWatts != nil || monitor.current.displayWatts != nil {
                let denominator = max(
                    monitor.current.systemWatts,
                    (monitor.current.socWatts ?? 0) + (monitor.current.displayWatts ?? 0),
                    1.0
                )
                VStack(spacing: 8) {
                    if let soc = monitor.current.socWatts {
                        BreakdownRow(
                            label: "SoC Package",
                            watts: soc,
                            total: denominator,
                            color: .purple
                        )
                    }
                    if let display = monitor.current.displayWatts {
                        BreakdownRow(
                            label: "Display Panel",
                            watts: display,
                            total: denominator,
                            color: .cyan
                        )
                    }
                    BreakdownRow(
                        label: "Board & I/O",
                        watts: monitor.current.otherBoardWatts,
                        total: denominator,
                        color: .orange
                    )
                }
            }

            Divider()

            VStack(spacing: 6) {
                if let bat = monitor.current.battery, bat.isExternalConnected, let maxW = bat.adapterMaxWatts, maxW > 0 {
                    DetailLine(
                        label: "Adapter",
                        value: adapterDetailText(bat, maxWatts: maxW)
                    )
                }

                if let bat = monitor.current.battery {
                    DetailLine(
                        label: "Battery Health",
                        value: batteryHealthText(bat)
                    )
                }

                if monitor.current.fanLeftRPM != nil || monitor.current.fanRightRPM != nil {
                    DetailLine(
                        label: "Fans",
                        value: fansText
                    )
                }
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - Settings

    private var settingsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Menu Bar Display")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)

            Picker("Display Mode", selection: $monitor.displayMode) {
                ForEach(MenuBarDisplayMode.allCases) { mode in
                    Text(mode.shortLabel).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            HStack {
                Text("Refresh Rate")
                    .font(.system(size: 11.5))
                Spacer()
                Picker("Interval", selection: $monitor.refreshInterval) {
                    Text("0.5s").tag(0.5)
                    Text("1s").tag(1.0)
                    Text("2s").tag(2.0)
                    Text("5s").tag(5.0)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 168)
            }

            Toggle("Decimal precision (e.g. 28.5W)", isOn: $monitor.showDecimals)
                .font(.system(size: 11.5))
                .toggleStyle(.switch)
                .controlSize(.mini)

            Toggle("Show battery icon in menu bar", isOn: $monitor.showMenuBarIcon)
                .font(.system(size: 11.5))
                .toggleStyle(.switch)
                .controlSize(.mini)

            Toggle("Show battery % in menu bar", isOn: $monitor.showBatteryPercent)
                .font(.system(size: 11.5))
                .toggleStyle(.switch)
                .controlSize(.mini)

            Toggle("Color tint menu bar readout", isOn: $monitor.colorCodeMenuBar)
                .font(.system(size: 11.5))
                .toggleStyle(.switch)
                .controlSize(.mini)

            Toggle("Launch at login", isOn: $monitor.launchAtLogin)
                .font(.system(size: 11.5))
                .toggleStyle(.switch)
                .controlSize(.mini)
        }
        .padding(12)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack(spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    showSettings.toggle()
                }
            } label: {
                Label("Preferences", systemImage: showSettings ? "slider.horizontal.3" : "gearshape")
                    .font(.system(size: 11.5))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button("Reset Peak") {
                monitor.resetSessionStats()
            }
            .font(.system(size: 11.5))
            .buttonStyle(.bordered)
            .controlSize(.small)

            Spacer()

            Button("Quit") {
                NSApplication.shared.terminate(nil)
            }
            .font(.system(size: 11.5))
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    // MARK: - Helpers

    private var flowAccentColor: Color {
        switch monitor.current.flowState {
        case .charging: return .green
        case .fullyCharged: return .mint
        case .onACIdle: return .blue
        case .onACDraining: return .orange
        case .onBattery: return .yellow
        }
    }

    private var batteryAccentColor: Color {
        if monitor.current.batteryNetWatts > 0.5 {
            return .green
        } else if monitor.current.batteryNetWatts < -0.5 {
            return .orange
        }
        return .secondary
    }

    private var wallSubtitle: String {
        if let v = monitor.current.wallVoltageV, let a = monitor.current.wallCurrentA, monitor.current.wallWatts > 0.2 {
            return String(format: "%.1fV · %.1fA", v, a)
        }
        return monitor.current.wallWatts > 0.2 ? "Connected" : "Unplugged"
    }

    private var batteryCurrentSubtitle: String {
        if let v = monitor.current.batteryVoltageV, let a = monitor.current.batteryCurrentA {
            return String(format: "%.1fV · %+.1fA", v, a)
        }
        return "—"
    }

    private func batterySubtitle(_ bat: BatterySnapshot) -> String {
        var parts = ["\(bat.chargePercent)%"]
        if bat.isCharging, let mins = bat.timeToFullMinutes {
            parts.append("\(PowerSnapshot.formatDuration(minutes: mins)) to full")
        } else if !bat.isExternalConnected, let mins = bat.timeToEmptyMinutes {
            parts.append("\(PowerSnapshot.formatDuration(minutes: mins)) left")
        }
        return parts.joined(separator: " · ")
    }

    private func adapterDetailText(_ bat: BatterySnapshot, maxWatts: Int) -> String {
        let desc = (bat.adapterDescription?.isEmpty == false) ? bat.adapterDescription!.uppercased() : "USB-C"
        if let v = bat.adapterVoltageV, v > 0 {
            return String(format: "%dW %@ (%.0fV)", maxWatts, desc, v)
        }
        return "\(maxWatts)W \(desc)"
    }

    private func batteryHealthText(_ bat: BatterySnapshot) -> String {
        var parts: [String] = []
        if let health = bat.healthPercent {
            parts.append(String(format: "%.0f%%", health))
        }
        if let cycles = bat.cycleCount {
            parts.append("\(cycles) cycles")
        }
        if let temp = bat.temperatureC {
            parts.append(String(format: "%.1f°C", temp))
        }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ")
    }

    private var fansText: String {
        let left = monitor.current.fanLeftRPM.map { Int($0.rounded()) }
        let right = monitor.current.fanRightRPM.map { Int($0.rounded()) }
        switch (left, right) {
        case let (l?, r?):
            if l == 0 && r == 0 { return "Silent (0 RPM)" }
            return "\(l) / \(r) RPM"
        case let (l?, nil):
            return l == 0 ? "Silent (0 RPM)" : "\(l) RPM"
        case let (nil, r?):
            return r == 0 ? "Silent (0 RPM)" : "\(r) RPM"
        case (nil, nil):
            return "—"
        }
    }
}

// MARK: - Subviews

private struct MetricTile: View {
    let title: String
    let value: String
    let subtitle: String
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Circle()
                    .fill(accent)
                    .frame(width: 5, height: 5)
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            Text(value)
                .font(.system(size: 16, weight: .bold, design: .rounded).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            Text(subtitle)
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

private struct BreakdownRow: View {
    let label: String
    let watts: Double
    let total: Double
    let color: Color

    private var fraction: Double {
        min(max(watts / max(total, 0.1), 0), 1)
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack {
                Text(label)
                    .font(.system(size: 11.5))
                Spacer()
                Text(PowerSnapshot.formatWatts(watts, decimals: true, signed: false))
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.08))
                    Capsule()
                        .fill(color.gradient)
                        .frame(width: max(4, geo.size.width * fraction))
                }
            }
            .frame(height: 5)
        }
    }
}

private struct DetailLine: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.system(size: 11, weight: .medium).monospacedDigit())
        }
    }
}

private struct TopAppRow: View {
    let entry: AppEnergyEntry
    let maxImpact: Double

    private var barFraction: Double {
        min(max(entry.energyImpact / max(maxImpact, 0.1), 0), 1)
    }

    private var wattsLabel: String {
        if entry.estimatedWatts < 0.05 {
            return "<0.1W"
        }
        return String(format: "~%.1fW", entry.estimatedWatts)
    }

    private var shareLabel: String {
        if entry.sharePercent < 1.0 {
            return "<1%"
        }
        return String(format: "%.0f%%", entry.sharePercent)
    }

    private var impactLabel: String {
        if entry.energyImpact >= 10 {
            return String(format: "EI %.0f", entry.energyImpact)
        }
        return String(format: "EI %.1f", entry.energyImpact)
    }

    var body: some View {
        VStack(spacing: 3) {
            HStack(spacing: 6) {
                if let icon = entry.icon {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 14, height: 14)
                } else {
                    Image(systemName: "terminal.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .frame(width: 14, height: 14)
                }

                Text(entry.name)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                Text(wattsLabel)
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.primary)

                Text(shareLabel)
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 28, alignment: .trailing)

                Text(impactLabel)
                    .font(.system(size: 9.5).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .frame(minWidth: 38, alignment: .trailing)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.07))
                    Capsule()
                        .fill(barColor.gradient)
                        .frame(width: max(3, geo.size.width * barFraction))
                }
            }
            .frame(height: 3.5)
        }
        .help(String(format: "%@ (%d proc) · CPU %.1f%% · %@", entry.name, entry.processCount, entry.cpuPercent, impactLabel))
    }

    private var barColor: Color {
        if entry.estimatedWatts >= 5.0 || entry.energyImpact >= 80 {
            return .red
        } else if entry.estimatedWatts >= 2.0 || entry.energyImpact >= 30 {
            return .orange
        }
        return .blue
    }
}

/// Zero-dependency rolling power sparkline rendered via SwiftUI `Canvas`.
private struct PowerHistoryChart: View {
    let points: [PowerHistoryPoint]
    let showWallOverlay: Bool

    var body: some View {
        Canvas { context, size in
            guard size.width > 4, size.height > 4 else { return }

            let maxSys = points.map(\.systemWatts).max() ?? 10
            let maxWall = showWallOverlay ? (points.map(\.wallWatts).max() ?? 0) : 0
            let ceiling = max(15.0, ceil(max(maxSys, maxWall) / 10.0) * 10.0)

            // Subtle horizontal gridlines (0%, 50%, 100%)
            let gridColor = Color.primary.opacity(0.08)
            for step in [0.0, 0.5, 1.0] {
                let y = size.height * (1.0 - step)
                var gridPath = Path()
                gridPath.move(to: CGPoint(x: 0, y: y))
                gridPath.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(gridPath, with: .color(gridColor), lineWidth: 1)
            }

            // Ceiling label in top-left
            let label = Text("\(Int(ceiling))W")
                .font(.system(size: 9).monospacedDigit())
                .foregroundStyle(.secondary)
            context.draw(label, at: CGPoint(x: 2, y: 2), anchor: .topLeading)

            guard points.count >= 2 else { return }

            let count = points.count
            let xStep = size.width / CGFloat(max(count - 1, 1))

            func yCoord(_ watts: Double) -> CGFloat {
                let normalized = min(max(watts / ceiling, 0), 1)
                return size.height - (CGFloat(normalized) * (size.height - 4)) - 2
            }

            // Optional wall input dashed curve
            if showWallOverlay {
                var wallPath = Path()
                for (i, pt) in points.enumerated() {
                    let p = CGPoint(x: CGFloat(i) * xStep, y: yCoord(pt.wallWatts))
                    if i == 0 { wallPath.move(to: p) } else { wallPath.addLine(to: p) }
                }
                context.stroke(
                    wallPath,
                    with: .color(Color.blue.opacity(0.65)),
                    style: StrokeStyle(lineWidth: 1.25, dash: [4, 3])
                )
            }

            // System load area + stroke
            var linePath = Path()
            for (i, pt) in points.enumerated() {
                let p = CGPoint(x: CGFloat(i) * xStep, y: yCoord(pt.systemWatts))
                if i == 0 { linePath.move(to: p) } else { linePath.addLine(to: p) }
            }

            var fillPath = linePath
            fillPath.addLine(to: CGPoint(x: CGFloat(count - 1) * xStep, y: size.height))
            fillPath.addLine(to: CGPoint(x: 0, y: size.height))
            fillPath.closeSubpath()

            context.fill(
                fillPath,
                with: .linearGradient(
                    Gradient(colors: [Color.orange.opacity(0.32), Color.orange.opacity(0.02)]),
                    startPoint: CGPoint(x: 0, y: 0),
                    endPoint: CGPoint(x: 0, y: size.height)
                )
            )

            context.stroke(
                linePath,
                with: .color(.orange),
                style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round)
            )
        }
    }
}

/// Interactive battery level history chart (`1h`–`24h`) with green charging/AC bands,
/// clock-time X-axis ticks, and live pointer hover scrubbing.
private struct BatteryHistoryChart: View {
    let samples: [BatteryHistorySample]
    let window: BatteryHistoryWindow
    let now: Date
    @Binding var hoveredSample: BatteryHistorySample?

    @State private var hoverLocationX: CGFloat?

    private let plotTopInset: CGFloat = 4
    private let axisBottomHeight: CGFloat = 14

    var body: some View {
        GeometryReader { geo in
            let plotHeight = max(20, geo.size.height - axisBottomHeight)
            let startDate = now.addingTimeInterval(-window.durationSeconds)
            let duration = window.durationSeconds

            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    let pHeight = max(20, size.height - axisBottomHeight)
                    let usableHeight = pHeight - plotTopInset - 2

                    func xCoord(_ date: Date) -> CGFloat {
                        let frac = date.timeIntervalSince(startDate) / duration
                        return CGFloat(min(max(frac, 0), 1)) * size.width
                    }

                    func yCoord(_ percent: Double) -> CGFloat {
                        let norm = min(max(percent / 100.0, 0), 1)
                        return plotTopInset + usableHeight * (1.0 - CGFloat(norm))
                    }

                    // Horizontal gridlines (0%, 50%, 100%)
                    let gridColor = Color.primary.opacity(0.08)
                    for pct in [0.0, 50.0, 100.0] {
                        let y = yCoord(pct)
                        var grid = Path()
                        grid.move(to: CGPoint(x: 0, y: y))
                        grid.addLine(to: CGPoint(x: size.width, y: y))
                        context.stroke(grid, with: .color(gridColor), lineWidth: 1)
                    }

                    // Subtle vertical time gridlines (4 quartiles)
                    for step in 1..<4 {
                        let x = size.width * CGFloat(step) / 4.0
                        var vGrid = Path()
                        vGrid.move(to: CGPoint(x: x, y: plotTopInset))
                        vGrid.addLine(to: CGPoint(x: x, y: pHeight))
                        context.stroke(vGrid, with: .color(Color.primary.opacity(0.05)), lineWidth: 1)
                    }

                    // Build plotted points clamped into [startDate, now], extending latest sample to `now`.
                    let plotted = makePlottedSamples(startDate: startDate)

                    // Green shaded charging / AC power bands
                    if plotted.count >= 2 {
                        for i in 0..<(plotted.count - 1) {
                            let a = plotted[i]
                            let b = plotted[i + 1]
                            if a.isExternalConnected {
                                let x0 = xCoord(a.timestamp)
                                let x1 = xCoord(b.timestamp)
                                guard x1 > x0 else { continue }
                                let bandRect = CGRect(
                                    x: x0,
                                    y: plotTopInset,
                                    width: x1 - x0,
                                    height: pHeight - plotTopInset
                                )
                                context.fill(Path(bandRect), with: .color(Color.green.opacity(0.11)))

                                let barRect = CGRect(
                                    x: x0,
                                    y: pHeight - 2.5,
                                    width: x1 - x0,
                                    height: 2.5
                                )
                                context.fill(Path(barRect), with: .color(Color.green.opacity(0.75)))
                            }
                        }

                        // Area fill under battery level curve
                        var linePath = Path()
                        for (i, sample) in plotted.enumerated() {
                            let pt = CGPoint(x: xCoord(sample.timestamp), y: yCoord(Double(sample.chargePercent)))
                            if i == 0 { linePath.move(to: pt) } else { linePath.addLine(to: pt) }
                        }

                        var fillPath = linePath
                        fillPath.addLine(to: CGPoint(x: xCoord(plotted.last!.timestamp), y: pHeight))
                        fillPath.addLine(to: CGPoint(x: xCoord(plotted.first!.timestamp), y: pHeight))
                        fillPath.closeSubpath()

                        context.fill(
                            fillPath,
                            with: .linearGradient(
                                Gradient(colors: [Color.green.opacity(0.28), Color.green.opacity(0.02)]),
                                startPoint: CGPoint(x: 0, y: plotTopInset),
                                endPoint: CGPoint(x: 0, y: pHeight)
                            )
                        )

                        // Segment-colored battery level stroke (green on AC/charging, mint on battery, orange <= 20%)
                        for i in 0..<(plotted.count - 1) {
                            let a = plotted[i]
                            let b = plotted[i + 1]
                            var seg = Path()
                            seg.move(to: CGPoint(x: xCoord(a.timestamp), y: yCoord(Double(a.chargePercent))))
                            seg.addLine(to: CGPoint(x: xCoord(b.timestamp), y: yCoord(Double(b.chargePercent))))

                            let segColor: Color
                            if a.isExternalConnected || a.isCharging {
                                segColor = .green
                            } else if b.chargePercent <= 20 {
                                segColor = .orange
                            } else {
                                segColor = .mint
                            }

                            context.stroke(
                                seg,
                                with: .color(segColor),
                                style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round)
                            )
                        }
                    }

                    // Y-axis reference labels
                    let label100 = Text("100%")
                        .font(.system(size: 8.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                    context.draw(label100, at: CGPoint(x: 2, y: plotTopInset + 1), anchor: .topLeading)

                    let label50 = Text("50%")
                        .font(.system(size: 8.5).monospacedDigit())
                        .foregroundStyle(.secondary.opacity(0.8))
                    context.draw(label50, at: CGPoint(x: 2, y: yCoord(50) - 1), anchor: .bottomLeading)

                    // X-axis clock-time ticks (5 evenly spaced anchors)
                    let labelY = pHeight + 3
                    for step in 0...4 {
                        let frac = Double(step) / 4.0
                        let x = size.width * CGFloat(frac)
                        let tickDate = startDate.addingTimeInterval(duration * frac)
                        let text = (step == 4) ? "Now" : formatAxisTime(tickDate)
                        let anchor: UnitPoint = (step == 0) ? .topLeading : (step == 4 ? .topTrailing : .top)
                        context.draw(
                            Text(text)
                                .font(.system(size: 8.5).monospacedDigit())
                                .foregroundStyle(.secondary),
                            at: CGPoint(x: x, y: labelY),
                            anchor: anchor
                        )
                    }

                    // Hover scrub hairline + dot
                    if let hx = hoverLocationX, let sample = hoveredSample {
                        let clampedX = min(max(hx, 0), size.width)
                        var guide = Path()
                        guide.move(to: CGPoint(x: clampedX, y: plotTopInset))
                        guide.addLine(to: CGPoint(x: clampedX, y: pHeight))
                        context.stroke(
                            guide,
                            with: .color(Color.primary.opacity(0.35)),
                            style: StrokeStyle(lineWidth: 1, dash: [3, 2])
                        )

                        let dotX = xCoord(sample.timestamp)
                        let dotY = yCoord(Double(sample.chargePercent))
                        let dotRect = CGRect(x: dotX - 3.5, y: dotY - 3.5, width: 7, height: 7)
                        context.fill(Path(ellipseIn: dotRect), with: .color(sample.isExternalConnected ? .green : .mint))
                        context.stroke(Path(ellipseIn: dotRect), with: .color(.white), lineWidth: 1.25)
                    }
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let loc):
                    guard loc.y <= plotHeight else {
                        hoverLocationX = nil
                        hoveredSample = nil
                        return
                    }
                    hoverLocationX = loc.x
                    let frac = Double(min(max(loc.x / max(geo.size.width, 1), 0), 1))
                    let targetDate = startDate.addingTimeInterval(duration * frac)
                    hoveredSample = nearestSample(to: targetDate, startDate: startDate)
                case .ended:
                    hoverLocationX = nil
                    hoveredSample = nil
                }
            }
        }
    }

    private func makePlottedSamples(startDate: Date) -> [BatteryHistorySample] {
        guard !samples.isEmpty else { return [] }
        var list: [BatteryHistorySample] = []
        list.reserveCapacity(samples.count + 2)

        // If we have a sample before startDate, interpolate/anchor the left edge cleanly.
        if let first = samples.first, first.timestamp < startDate {
            if let second = samples.dropFirst().first {
                let span = second.timestamp.timeIntervalSince(first.timestamp)
                let t = span > 0 ? startDate.timeIntervalSince(first.timestamp) / span : 0
                let interpPct = Int((Double(first.chargePercent) + (Double(second.chargePercent - first.chargePercent) * t)).rounded())
                list.append(
                    BatteryHistorySample(
                        timestamp: startDate,
                        chargePercent: min(max(interpPct, 0), 100),
                        isCharging: first.isCharging,
                        isExternalConnected: first.isExternalConnected,
                        systemWatts: first.systemWatts
                    )
                )
            } else {
                list.append(
                    BatteryHistorySample(
                        timestamp: startDate,
                        chargePercent: first.chargePercent,
                        isCharging: first.isCharging,
                        isExternalConnected: first.isExternalConnected,
                        systemWatts: first.systemWatts
                    )
                )
            }
        }

        for s in samples where s.timestamp >= startDate && s.timestamp <= now {
            list.append(s)
        }

        if let last = list.last, now.timeIntervalSince(last.timestamp) > 1.0 {
            list.append(
                BatteryHistorySample(
                    timestamp: now,
                    chargePercent: last.chargePercent,
                    isCharging: last.isCharging,
                    isExternalConnected: last.isExternalConnected,
                    systemWatts: last.systemWatts
                )
            )
        }
        return list
    }

    private func nearestSample(to target: Date, startDate: Date) -> BatteryHistorySample? {
        let plotted = makePlottedSamples(startDate: startDate)
        return plotted.min {
            abs($0.timestamp.timeIntervalSince(target)) < abs($1.timestamp.timeIntervalSince(target))
        }
    }

    private func formatAxisTime(_ date: Date) -> String {
        switch window {
        case .oneHour:
            return Self.minuteFormatter.string(from: date)
        case .sixHours, .twelveHours, .twentyFourHours:
            return Self.hourFormatter.string(from: date).lowercased()
        case .sevenDays:
            return Self.dayFormatter.string(from: date)
        }
    }

    private static let hourFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "ha"
        return f
    }()

    private static let minuteFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "h:mm"
        return f
    }()

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MMM d"
        return f
    }()
}
