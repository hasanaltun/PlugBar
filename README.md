# PlugBar

<img src="docs/menubar.png" width="64" alt="PlugBar icon in the macOS menu bar">

A tiny macOS menu bar app that turns a TP-Link Tapo smart plug on and off with one click.

PlugBar talks to the plug directly over your local network. It does not use the Tapo cloud, Google Home, or a browser, and it has no third-party dependencies.

## Usage

- **Left click** the plug icon to toggle the plug.
- **Right click** for the current state, Settings, Launch at Login, and Quit.

| Icon | Meaning |
| --- | --- |
| Filled plug | The plug is on |
| Outlined plug | The plug is off |
| Warning triangle | Something went wrong; hover for the reason |

The state is refreshed every minute, so changes made from the Tapo or Google Home app show up too.

## Setup

<img src="docs/settings.png" width="420" alt="PlugBar settings window">

1. In the Tapo mobile app, enable **Me > Third-Party Services > Third-Party Compatibility**. Without it the plug rejects local logins.
2. Build and install the app (see below). The settings window opens on first launch.
3. Enter the email and password of your TP-Link ID, the account used in the Tapo app.
4. Leave the IP address empty or press **Find** to detect the plug, then press **Save & Test**.
5. Allow local network access when macOS asks.

If the plug later gets a new IP address, PlugBar scans the network and finds it again on its own.

## Build

Requires macOS 14 or later and a Swift 6 toolchain (Xcode or the command line tools).

```sh
./build.sh           # builds build/PlugBar.app
./build.sh install   # also copies it to ~/Applications and launches it
```

The app is signed ad hoc, so it is meant to run on the Mac that built it.

## Privacy

- The password is stored in the macOS Keychain. It is never sent anywhere in plain form; only a hash derived from it is used in the handshake with the plug.
- The email and the plug's IP address are stored in the app's preferences.
- PlugBar makes no internet connections. It only talks to the plug, and when the plug cannot be found it probes the other addresses on your local network to locate it. Those probes contain no account data.

## Notes

- Tested with a Tapo P100. Other Tapo plugs that speak the same local protocol (KLAP) should work, but are untested.
- Only one plug is supported.
- Wi-Fi is tried first when connecting, because a wired connection on the same network may not be able to reach wireless devices.

## How it works

| File | Purpose |
| --- | --- |
| `Sources/PlugBar/main.swift` | Menu bar item, click handling, state refresh |
| `Sources/PlugBar/Tapo.swift` | KLAP handshake, encrypted requests, network discovery |
| `Sources/PlugBar/HTTP.swift` | Minimal HTTP client that can be pinned to Wi-Fi |
| `Sources/PlugBar/Settings.swift` | Settings window, Keychain and preferences storage |

## License

[MIT](LICENSE)
