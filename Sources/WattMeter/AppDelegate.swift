import AppKit
import SwiftUI

/// Manages the `NSStatusItem`, left-click SwiftUI popover, and right-click quick actions menu.
///
/// Renders a unified, fixed-width Retina menu bar item combining a custom live-fill battery glyph
/// (with macOS-style charging/AC/warning overlays) and a compact stacked two-line readout
/// (live wattage on top, battery percentage below) so WattMeter can cleanly replace the system
/// battery indicator without shifting neighboring menu bar icons.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private struct LayoutKey: Equatable {
        let mode: MenuBarDisplayMode
        let showDecimals: Bool
        let showIcon: Bool
        let showBatteryPercent: Bool
        let showingSecondaryBattery: Bool
        let isThreeDigitWatts: Bool
        let isHundredPercent: Bool
    }

    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var monitor: PowerMonitor!
    private var eventMonitor: Any?
    private var lastLayoutKey: LayoutKey?
    private var lockedImageWidth: CGFloat = 50

    private static let singleLineFont = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
    private static let stackedFont = NSFont.monospacedDigitSystemFont(ofSize: 9.0, weight: .medium)
    private static let statusImageHeight: CGFloat = 22
    private static let batteryIconWidth: CGFloat = 25.5
    private static let batteryIconHeight: CGFloat = 12.0
    private static let iconTextGap: CGFloat = 4.0
    private static let stackedLineGap: CGFloat = 2.5

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        monitor = PowerMonitor()
        monitor.onMenuBarNeedsUpdate = { [weak self] in
            self?.updateStatusItem()
        }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(handleStatusButtonClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageOnly
            button.imageScaling = .scaleNone
        }

        popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        let hostingController = NSHostingController(rootView: PopoverView(monitor: monitor))
        hostingController.sizingOptions = .preferredContentSize
        popover.contentViewController = hostingController

        updateStatusItem()
    }

    func applicationWillTerminate(_ notification: Notification) {
        monitor?.flushHistory()
        stopOutsideClickMonitor()
    }

    @objc private func handleStatusButtonClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            togglePopover(sender)
            return
        }
        if event.type == .rightMouseUp || (event.type == .leftMouseUp && event.modifierFlags.contains(.control)) {
            showContextMenu()
        } else {
            togglePopover(sender)
        }
    }

    private func togglePopover(_ sender: NSStatusBarButton) {
        if popover.isShown {
            closePopover()
        } else {
            monitor.isPopoverOpen = true
            popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
            startOutsideClickMonitor()
        }
    }

    private func closePopover() {
        popover.performClose(nil)
        monitor.isPopoverOpen = false
        stopOutsideClickMonitor()
    }

    func popoverDidClose(_ notification: Notification) {
        monitor.isPopoverOpen = false
        stopOutsideClickMonitor()
    }

    private func startOutsideClickMonitor() {
        stopOutsideClickMonitor()
        eventMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                if self?.popover.isShown == true {
                    self?.closePopover()
                }
            }
        }
    }

    private func stopOutsideClickMonitor() {
        if let token = eventMonitor {
            NSEvent.removeMonitor(token)
            eventMonitor = nil
        }
    }

    private func updateStatusItem() {
        guard let button = statusItem.button else { return }
        let snap = monitor.current
        let topText = snap.menuBarText(mode: monitor.displayMode, showDecimals: monitor.showDecimals)
        let showingSecondary = monitor.displayMode == .systemAndBattery && topText.contains(" ")

        let chargePercent = snap.battery?.chargePercent ?? 0
        let bottomText: String? = monitor.showBatteryPercent
            ? (snap.battery.map { "\($0.chargePercent)%" } ?? "--%")
            : nil

        let primaryWatts: Double
        switch monitor.displayMode {
        case .systemLoad, .systemAndBattery: primaryWatts = snap.systemWatts
        case .wallInput: primaryWatts = snap.wallWatts >= 0.2 ? snap.wallWatts : snap.systemWatts
        case .batteryNet: primaryWatts = abs(snap.batteryNetWatts)
        }
        let isThreeDigit = primaryWatts.rounded() >= 100
        let isHundredPercent = monitor.showBatteryPercent && chargePercent >= 100

        updateLockedWidthIfNeeded(
            showingSecondaryBattery: showingSecondary,
            isThreeDigitWatts: isThreeDigit,
            isHundredPercent: isHundredPercent
        )

        let isDarkMenuBar = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let fgColor: NSColor
        if monitor.colorCodeMenuBar {
            fgColor = tintColor(for: snap, isDarkMenuBar: isDarkMenuBar)
        } else {
            fgColor = isDarkMenuBar ? .white : .black
        }

        button.title = ""
        button.image = renderStatusImage(
            topText: topText,
            bottomText: bottomText,
            showBatteryIcon: monitor.showMenuBarIcon,
            chargePercent: chargePercent,
            flowState: snap.flowState,
            foregroundColor: fgColor,
            width: lockedImageWidth
        )

        let batPctText = snap.battery.map { " · Battery \($0.chargePercent)%" } ?? ""
        button.toolTip = String(
            format: "System: %.1fW | Wall: %.1fW | Battery: %+.1fW%@",
            snap.systemWatts,
            snap.wallWatts,
            snap.batteryNetWatts,
            batPctText
        )
    }

    /// Computes a tight, fixed canvas width for the active preferences so fluctuating wattage
    /// or battery percentage digits never shift neighboring menu bar icons.
    private func updateLockedWidthIfNeeded(
        showingSecondaryBattery: Bool,
        isThreeDigitWatts: Bool,
        isHundredPercent: Bool
    ) {
        let key = LayoutKey(
            mode: monitor.displayMode,
            showDecimals: monitor.showDecimals,
            showIcon: monitor.showMenuBarIcon,
            showBatteryPercent: monitor.showBatteryPercent,
            showingSecondaryBattery: showingSecondaryBattery,
            isThreeDigitWatts: isThreeDigitWatts,
            isHundredPercent: isHundredPercent
        )
        guard key != lastLayoutKey else { return }
        lastLayoutKey = key

        let font = key.showBatteryPercent ? Self.stackedFont : Self.singleLineFont

        var templates: [String]
        switch key.mode {
        case .systemLoad, .wallInput:
            if key.showDecimals {
                templates = ["88.8W"]
            } else {
                templates = isThreeDigitWatts ? ["188W"] : ["88W"]
            }
        case .batteryNet:
            if key.showDecimals {
                templates = ["+88.8W", "-88.8W"]
            } else {
                templates = isThreeDigitWatts ? ["+188W", "-188W"] : ["+88W", "-88W"]
            }
        case .systemAndBattery:
            if showingSecondaryBattery {
                if key.showDecimals {
                    templates = ["88.8W +88W", "88.8W -88W"]
                } else {
                    templates = isThreeDigitWatts ? ["188W +88W", "188W -88W"] : ["88W +88W", "88W -88W"]
                }
            } else if key.showDecimals {
                templates = ["88.8W"]
            } else {
                templates = isThreeDigitWatts ? ["188W"] : ["88W"]
            }
        }

        if key.showBatteryPercent {
            templates.append(isHundredPercent ? "100%" : "88%")
        }

        let maxTextWidth = templates
            .map { NSAttributedString(string: $0, attributes: [.font: font]).size().width }
            .max() ?? 22

        let iconAllowance: CGFloat = key.showIcon ? (Self.batteryIconWidth + Self.iconTextGap) : 0
        lockedImageWidth = ceil(maxTextWidth + iconAllowance)
    }

    /// Renders the custom live-fill battery glyph + stacked (or single-line) tabular readout
    /// into a fixed-width Retina `NSImage` using crisp full-contrast foreground color matched
    /// to the menu bar's live effective appearance (so it matches native 100% white/black icons).
    private func renderStatusImage(
        topText: String,
        bottomText: String?,
        showBatteryIcon: Bool,
        chargePercent: Int,
        flowState: PowerFlowState,
        foregroundColor: NSColor,
        width: CGFloat
    ) -> NSImage {
        let size = NSSize(width: width, height: Self.statusImageHeight)

        let image = NSImage(size: size, flipped: false) { bounds in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }

            if showBatteryIcon {
                let iconY = (bounds.height - Self.batteryIconHeight) / 2.0
                let iconOrigin = CGPoint(x: 0, y: iconY)
                self.drawBatteryIcon(
                    in: ctx,
                    origin: iconOrigin,
                    chargePercent: chargePercent,
                    flowState: flowState,
                    color: foregroundColor
                )
            }

            if let bottom = bottomText {
                let font = Self.stackedFont
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: font,
                    .foregroundColor: foregroundColor
                ]
                let topAttr = NSAttributedString(string: topText, attributes: attrs)
                let bottomAttr = NSAttributedString(string: bottom, attributes: attrs)

                let topSize = topAttr.size()
                let bottomSize = bottomAttr.size()

                let totalCapHeight = font.capHeight * 2.0 + Self.stackedLineGap
                // Optical vertical centering matched pixel-for-pixel to the reference battery stack.
                let bottomBaseline = (bounds.height - totalCapHeight) / 2.0 - 0.75
                let topBaseline = bottomBaseline + font.capHeight + Self.stackedLineGap

                let topY = topBaseline + font.descender
                let bottomY = bottomBaseline + font.descender

                let textColX: CGFloat = showBatteryIcon ? (Self.batteryIconWidth + Self.iconTextGap) : 0
                let textColWidth = max(0, bounds.width - textColX)

                // Center both lines inside the fixed text column (matches the 2:59 / 47% layout).
                let topX = textColX + (textColWidth - topSize.width) / 2.0
                let bottomX = textColX + (textColWidth - bottomSize.width) / 2.0
                topAttr.draw(at: NSPoint(x: topX, y: topY))
                bottomAttr.draw(at: NSPoint(x: bottomX, y: bottomY))
            } else {
                let font = Self.singleLineFont
                let attr = NSAttributedString(
                    string: topText,
                    attributes: [
                        .font: font,
                        .foregroundColor: foregroundColor
                    ]
                )
                let textSize = attr.size()
                let baseline = (bounds.height - font.capHeight) / 2.0
                let textY = baseline + font.descender
                attr.draw(at: NSPoint(x: bounds.width - textSize.width, y: textY))
            }

            return true
        }

        image.isTemplate = false
        return image
    }

    /// Draws a macOS-matched battery glyph (`25.5×12.0pt`) with a translucent outline (`0.48` alpha),
    /// crisp D-shaped terminal cap, solid full-brightness proportional charge fill, and
    /// knockout-halo overlays for charging, AC power, or AC battery-assist states.
    private func drawBatteryIcon(
        in ctx: CGContext,
        origin: CGPoint,
        chargePercent: Int,
        flowState: PowerFlowState,
        color: NSColor
    ) {
        ctx.saveGState()
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)

        // Outer shell matches macOS native battery geometry: 23.0×12.0pt outer bounds, 1.0pt stroke.
        let strokeWidth: CGFloat = 1.0
        let shellRect = CGRect(
            x: origin.x + strokeWidth / 2.0,
            y: origin.y + strokeWidth / 2.0,
            width: 23.0 - strokeWidth,
            height: 12.0 - strokeWidth
        )
        let shellRadius: CGFloat = 3.0
        let shellPath = CGPath(
            roundedRect: shellRect,
            cornerWidth: shellRadius,
            cornerHeight: shellRadius,
            transform: nil
        )

        let shellColor = color.withAlphaComponent(0.48).cgColor
        ctx.setStrokeColor(shellColor)
        ctx.setLineWidth(strokeWidth)
        ctx.addPath(shellPath)
        ctx.strokePath()

        // Half-rounded D-cap terminal nub (`1.5×4.0pt`), 1.0pt to the right of the shell.
        let nubX = origin.x + 23.0 + 1.0
        let nubMidY = origin.y + 6.0
        let nubPath = CGMutablePath()
        nubPath.move(to: CGPoint(x: nubX, y: nubMidY - 2.0))
        nubPath.addCurve(
            to: CGPoint(x: nubX, y: nubMidY + 2.0),
            control1: CGPoint(x: nubX + 1.9, y: nubMidY - 1.5),
            control2: CGPoint(x: nubX + 1.9, y: nubMidY + 1.5)
        )
        nubPath.closeSubpath()
        ctx.setFillColor(shellColor)
        ctx.addPath(nubPath)
        ctx.fillPath()

        // Solid full-brightness proportional charge fill (`19.0×8.0pt` max, 2.0pt inset from outer edge).
        let clampedPct = min(max(chargePercent, 0), 100)
        if clampedPct > 0 {
            let maxFillWidth: CGFloat = 19.0
            let fillHeight: CGFloat = 8.0
            let fillWidth = max(2.0, maxFillWidth * CGFloat(clampedPct) / 100.0)
            let fillRect = CGRect(
                x: origin.x + 2.0,
                y: origin.y + 2.0,
                width: fillWidth,
                height: fillHeight
            )
            let fillRadius = min(1.5, fillWidth / 2.0)
            let fillPath = CGPath(
                roundedRect: fillRect,
                cornerWidth: fillRadius,
                cornerHeight: fillRadius,
                transform: nil
            )
            ctx.setFillColor(color.cgColor)
            ctx.addPath(fillPath)
            ctx.fillPath()
        }

        // macOS-style state overlay with transparent knockout halo for crisp readability at any %.
        let center = CGPoint(x: origin.x + 11.5, y: origin.y + 6.0)
        switch flowState {
        case .onBattery:
            break

        case .charging:
            let bolt = makeBoltPath(centeredAt: center)
            drawOverlayPath(bolt, in: ctx, color: color, haloWidth: 2.2)

        case .onACIdle, .fullyCharged:
            let plug = makePlugPath(centeredAt: center)
            drawOverlayPath(plug, in: ctx, color: color, haloWidth: 2.0)

        case .onACDraining:
            let tri = makeWarningTrianglePath(centeredAt: center)
            drawOverlayPath(tri, in: ctx, color: color, haloWidth: 2.0)
            ctx.saveGState()
            ctx.setBlendMode(.clear)
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.fill(CGRect(x: center.x - 0.65, y: center.y - 0.6, width: 1.3, height: 3.1))
            ctx.fillEllipse(in: CGRect(x: center.x - 0.7, y: center.y - 2.6, width: 1.4, height: 1.4))
            ctx.restoreGState()
        }

        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    private func drawOverlayPath(
        _ path: CGPath,
        in ctx: CGContext,
        color: NSColor,
        haloWidth: CGFloat
    ) {
        // Punch a crisp cutout halo through the battery fill & shell.
        ctx.saveGState()
        ctx.setBlendMode(.clear)
        ctx.setLineWidth(haloWidth)
        ctx.setLineJoin(.round)
        ctx.setLineCap(.round)
        ctx.addPath(path)
        ctx.strokePath()
        ctx.addPath(path)
        ctx.fillPath()
        ctx.restoreGState()

        // Fill the crisp overlay symbol itself.
        ctx.saveGState()
        ctx.setFillColor(color.cgColor)
        ctx.addPath(path)
        ctx.fillPath()
        ctx.restoreGState()
    }

    private func makeBoltPath(centeredAt c: CGPoint) -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: c.x + 1.0, y: c.y + 5.8))
        p.addLine(to: CGPoint(x: c.x - 3.4, y: c.y - 0.4))
        p.addLine(to: CGPoint(x: c.x - 0.2, y: c.y - 0.4))
        p.addLine(to: CGPoint(x: c.x - 1.2, y: c.y - 5.8))
        p.addLine(to: CGPoint(x: c.x + 3.4, y: c.y + 0.5))
        p.addLine(to: CGPoint(x: c.x + 0.2, y: c.y + 0.5))
        p.closeSubpath()
        return p
    }

    private func makePlugPath(centeredAt c: CGPoint) -> CGPath {
        let p = CGMutablePath()
        // Two prongs on the left
        p.addRoundedRect(in: CGRect(x: c.x - 4.7, y: c.y + 0.9, width: 2.3, height: 1.25), cornerWidth: 0.4, cornerHeight: 0.4)
        p.addRoundedRect(in: CGRect(x: c.x - 4.7, y: c.y - 2.15, width: 2.3, height: 1.25), cornerWidth: 0.4, cornerHeight: 0.4)
        // Plug body (flat left, rounded right)
        let body = CGRect(x: c.x - 2.6, y: c.y - 3.0, width: 5.2, height: 6.0)
        p.move(to: CGPoint(x: body.minX, y: body.minY))
        p.addLine(to: CGPoint(x: body.midX + 0.2, y: body.minY))
        p.addArc(
            center: CGPoint(x: body.midX + 0.2, y: body.midY),
            radius: 3.0,
            startAngle: -.pi / 2,
            endAngle: .pi / 2,
            clockwise: false
        )
        p.addLine(to: CGPoint(x: body.minX, y: body.maxY))
        p.closeSubpath()
        // Short cord stub on the right
        p.addRoundedRect(in: CGRect(x: c.x + 2.8, y: c.y - 0.75, width: 2.2, height: 1.5), cornerWidth: 0.5, cornerHeight: 0.5)
        return p
    }

    private func makeWarningTrianglePath(centeredAt c: CGPoint) -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: c.x, y: c.y + 4.4))
        p.addLine(to: CGPoint(x: c.x - 4.7, y: c.y - 3.6))
        p.addLine(to: CGPoint(x: c.x + 4.7, y: c.y - 3.6))
        p.closeSubpath()
        return p
    }

    private func tintColor(for snap: PowerSnapshot, isDarkMenuBar: Bool) -> NSColor {
        if snap.systemWatts >= 60 {
            return .systemRed
        } else if snap.systemWatts >= 35 {
            return .systemOrange
        } else if snap.flowState == .charging {
            return .systemGreen
        }
        return isDarkMenuBar ? .white : .black
    }

    // MARK: - Right-Click Context Menu

    private func showContextMenu() {
        let menu = NSMenu()

        let header = NSMenuItem(
            title: String(
                format: "Sys %.1fW · Wall %.1fW · Bat %+.1fW",
                monitor.current.systemWatts,
                monitor.current.wallWatts,
                monitor.current.batteryNetWatts
            ),
            action: nil,
            keyEquivalent: ""
        )
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        for mode in MenuBarDisplayMode.allCases {
            let item = NSMenuItem(title: mode.label, action: #selector(selectDisplayMode(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = (monitor.displayMode == mode) ? .on : .off
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let percentItem = NSMenuItem(title: "Show Battery %", action: #selector(toggleBatteryPercent), keyEquivalent: "")
        percentItem.target = self
        percentItem.state = monitor.showBatteryPercent ? .on : .off
        menu.addItem(percentItem)

        let decimalsItem = NSMenuItem(title: "Show Decimals", action: #selector(toggleDecimals), keyEquivalent: "")
        decimalsItem.target = self
        decimalsItem.state = monitor.showDecimals ? .on : .off
        menu.addItem(decimalsItem)

        let loginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        loginItem.target = self
        loginItem.state = monitor.launchAtLogin ? .on : .off
        menu.addItem(loginItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit WattMeter", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func selectDisplayMode(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String,
           let mode = MenuBarDisplayMode(rawValue: raw) {
            monitor.displayMode = mode
        }
    }

    @objc private func toggleBatteryPercent() {
        monitor.showBatteryPercent.toggle()
    }

    @objc private func toggleDecimals() {
        monitor.showDecimals.toggle()
    }

    @objc private func toggleLaunchAtLogin() {
        monitor.launchAtLogin.toggle()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
