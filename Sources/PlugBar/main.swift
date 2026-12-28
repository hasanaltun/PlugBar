import AppKit
import ServiceManagement
import SwiftUI

enum PlugState: Equatable {
  case unknown
  case on
  case off
  case failed(String)
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
  private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
  private var config = Config.load()
  private var state = PlugState.unknown { didSet { render() } }
  private var isBusy = false { didSet { render() } }
  private var settingsWindow: NSWindow?
  private var refreshTimer: Timer?

  func applicationDidFinishLaunching(_ notification: Notification) {
    if let button = statusItem.button {
      button.target = self
      button.action = #selector(statusItemClicked)
      button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }
    render()
    if config.isComplete {
      refresh()
    } else {
      openSettings()
    }
    refreshTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.refresh() }
    }
  }

  // MARK: Status item

  private func render() {
    guard let button = statusItem.button else { return }
    let symbol: String
    let tooltip: String
    switch state {
    case .on:
      symbol = "powerplug.fill"
      tooltip = "Plug is on. Click to turn off."
    case .off:
      symbol = "powerplug"
      tooltip = "Plug is off. Click to turn on."
    case .unknown:
      symbol = "powerplug"
      tooltip = "Plug state unknown."
    case .failed(let message):
      symbol = "exclamationmark.triangle"
      tooltip = message
    }
    let image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)
    image?.isTemplate = true
    button.image = image
    button.toolTip = tooltip
    button.appearsDisabled = isBusy || state == .unknown
  }

  @objc private func statusItemClicked() {
    let event = NSApp.currentEvent
    if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
      showMenu()
    } else if config.isComplete {
      toggle()
    } else {
      openSettings()
    }
  }

  private func showMenu() {
    let menu = NSMenu()
    let title: String =
      switch state {
      case .on: "Plug is on"
      case .off: "Plug is off"
      case .unknown: "Plug state unknown"
      case .failed(let message): message
      }
    let header = NSMenuItem(title: title, action: nil, keyEquivalent: "")
    header.isEnabled = false
    menu.addItem(header)
    menu.addItem(.separator())
    menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
      .target = self
    let login = menu.addItem(
      withTitle: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
    login.target = self
    login.state = SMAppService.mainApp.status == .enabled ? .on : .off
    menu.addItem(.separator())
    menu.addItem(
      withTitle: "Quit PlugBar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    statusItem.menu = menu
    statusItem.button?.performClick(nil)
    statusItem.menu = nil
  }

  @objc private func toggleLaunchAtLogin() {
    do {
      if SMAppService.mainApp.status == .enabled {
        try SMAppService.mainApp.unregister()
      } else {
        try SMAppService.mainApp.register()
      }
    } catch {
      state = .failed("Launch at login: \(error.localizedDescription)")
    }
  }

  // MARK: Plug control

  /// Runs `work` against the plug, rediscovering its address once if it moved.
  private func perform(_ work: @escaping @Sendable (inout TapoSession) async throws -> Bool) {
    guard !isBusy, config.isComplete else { return }
    isBusy = true
    let config = config
    Task {
      defer { isBusy = false }
      do {
        var host = config.host
        var session: TapoSession
        do {
          guard !host.isEmpty else { throw TapoError.unreachable }
          session = try await TapoSession.open(
            host: host, email: config.email, password: config.password)
        } catch TapoError.unreachable {
          guard let found = await TapoDiscovery.scan().first else { throw TapoError.unreachable }
          host = found
          session = try await TapoSession.open(
            host: host, email: config.email, password: config.password)
          self.config.host = host
          self.config.save()
        }
        state = try await work(&session) ? .on : .off
      } catch {
        state = .failed(error.localizedDescription)
      }
    }
  }

  private func refresh() {
    perform { session in try await session.isOn() }
  }

  private func toggle() {
    perform { session in
      let target = try await !session.isOn()
      try await session.setOn(target)
      return target
    }
  }

  // MARK: Settings

  @objc private func openSettings() {
    if settingsWindow == nil {
      let view = SettingsView(config: config) { [weak self] saved in
        saved.save()
        self?.config = saved
        self?.refresh()
      }
      let window = NSWindow(contentViewController: NSHostingController(rootView: view))
      window.title = "PlugBar"
      window.styleMask = [.titled, .closable]
      window.isReleasedWhenClosed = false
      window.delegate = self
      window.center()
      settingsWindow = window
    }
    NSApp.activate(ignoringOtherApps: true)
    settingsWindow?.makeKeyAndOrderFront(nil)
  }

  func windowWillClose(_ notification: Notification) {
    settingsWindow = nil
  }
}

if CommandLine.arguments.contains("--klap-vector") {
  // Prints a deterministic KLAP exchange so the crypto can be compared with a reference.
  let hash = KlapCipher.authHash(email: "user@example.com", password: "secret")
  var cipher = KlapCipher(
    localSeed: Data(repeating: 1, count: 16), remoteSeed: Data(repeating: 2, count: 16),
    authHash: hash)
  let encrypted = try cipher.encrypt(Data(#"{"method":"get_device_info"}"#.utf8))
  print(hash.map { String(format: "%02x", $0) }.joined())
  print(cipher.sequence)
  print(encrypted.map { String(format: "%02x", $0) }.joined())
  print(String(decoding: try cipher.decrypt(encrypted), as: UTF8.self))
  exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
