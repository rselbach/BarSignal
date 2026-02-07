# BarSignal

A macOS menubar app that displays real-time network diagnostics at a glance — WiFi signal strength, router/internet ping, DNS lookup times, and interface stats.

## Requirements

- macOS 14.0+ (Sonoma)
- Xcode 15+ or Swift 5.9+
- [just](https://github.com/casey/just) command runner (recommended)

## Building & Running

```bash
# Quick start (build + run)
just run

# Or without just:
swift build && swift run
```

## Development

### Prerequisites

1. Clone the repo
2. Grant **Location Services** permission when prompted — macOS requires this for WiFi SSID access via CoreWLAN. Without it, WiFi info will show as "Not connected."

### Common recipes

```bash
just             # build (debug)
just run         # build + run debug
just release     # build release
just package     # build + create .app bundle
just sign        # package + ad-hoc code sign
just run-release # sign + launch .app
just clean       # clean build artifacts
```

### Release signing

```bash
just sign-release "Developer ID Application: Your Name"
```

## Architecture

```
Sources/
  BarSignalApp.swift        — App entry point, LocationManager, scenes
  NetworkMonitor.swift      — State management, polling, data models
  NetworkOperations.swift   — Subprocess-based network data collection
  NetworkMenuView.swift     — Main menubar popup UI
  SparklineView.swift       — Chart components
  SettingsView.swift        — Preferences window
  UpdaterController.swift   — Sparkle auto-update wrapper
```

## License

MIT License — see [LICENSE](LICENSE) for details.
