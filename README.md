# WattMeter

Lightweight native macOS menu bar watt meter and battery monitor for Apple Silicon MacBook Pros (tested on Apple M5 Pro / macOS 27).

## Features

- **Unified Menu Bar Indicator:** Native-style live-fill battery glyph with charging (bolt), AC idle/full (plug), and AC battery-assist (warning triangle) overlays paired with a fixed-width, zero-jitter stacked readout (`14W` / `45%`).
- **Live Power Telemetry (No `sudo`):** Reads direct `AppleSMC` sensors (`PSTR`, `PDTR`, `VD0R`, `ID0R`, `B0AV`, `B0AC`, `PHPC`/`PPSM`, `PDBR`, `F0Ac`/`F1Ac`) and `AppleSmartBattery` (`PowerTelemetryData`, USB-PD adapter rating, battery health, cycle count, temperature).
- **Live Power History:** 2-minute rolling system load sparkline with toggleable wall input overlay, 60-second average, and session peak.
- **Battery History (`1h` / `6h` / `12h` / `24h` / `7d`):** Persistent 7-day charge history with automatic background backfill from `pmset -g log`, green charging/AC bands, and interactive pointer hover scrubbing.
- **Top Apps Breakdown:** Unprivileged per-app Energy Impact (`EI`), relative `%` share, and estimated SoC watt share (`~W`) using `proc_pid_rusage` and `host_processor_info`, rolling helper/renderer subprocesses up into their parent `.app` bundles.
- **Customizable & Efficient:** Configurable menu bar mode (`System`, `Sys + Bat`, `Battery`, `Wall`), refresh interval (`0.5s`–`5s`), decimals, battery icon/percentage toggles, optional load color tinting, and Launch at Login (`SMAppService`).

## Requirements

- Apple Silicon Mac running macOS 14+
- Xcode Command Line Tools (`swiftc`)

## Build & Install

```bash
./scripts/build-and-install.sh
```

This compiles an optimized `arm64` release binary, generates `AppIcon.icns`, bundles and ad-hoc signs `/Applications/WattMeter.app`, and launches it.

To build the `.app` bundle locally without installing to `/Applications`:

```bash
./scripts/build-and-install.sh --build-only
```

## CLI Diagnostics

Inspect live hardware power telemetry or grouped per-app energy attribution directly from Terminal:

```bash
/Applications/WattMeter.app/Contents/MacOS/WattMeter --probe
/Applications/WattMeter.app/Contents/MacOS/WattMeter --probe-apps
```
