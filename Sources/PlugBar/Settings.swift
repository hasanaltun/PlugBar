import Foundation
import Security
import SwiftUI

enum Keychain {
  private static let service = "local.plugbar"
  private static let account = "tapo-password"

  private static var query: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ]
  }

  static var password: String? {
    get {
      var request = query
      request[kSecReturnData as String] = true
      var item: CFTypeRef?
      guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess,
        let data = item as? Data
      else { return nil }
      return String(data: data, encoding: .utf8)
    }
    set {
      SecItemDelete(query as CFDictionary)
      guard let newValue, !newValue.isEmpty else { return }
      var item = query
      item[kSecValueData as String] = Data(newValue.utf8)
      SecItemAdd(item as CFDictionary, nil)
    }
  }
}

struct Config {
  var email: String
  var password: String
  var host: String

  var isComplete: Bool { !email.isEmpty && !password.isEmpty }

  static func load() -> Config {
    let defaults = UserDefaults.standard
    return Config(
      email: defaults.string(forKey: "email") ?? "",
      password: Keychain.password ?? "",
      host: defaults.string(forKey: "host") ?? "")
  }

  func save() {
    let defaults = UserDefaults.standard
    defaults.set(email, forKey: "email")
    defaults.set(host, forKey: "host")
    Keychain.password = password
  }
}

struct SettingsView: View {
  @State var config: Config
  @State private var status = ""
  @State private var isWorking = false
  let onSave: (Config) -> Void

  var body: some View {
    Form {
      Section {
        TextField("TP-Link ID email", text: $config.email)
          .textContentType(.username)
        SecureField("Password", text: $config.password)
      } footer: {
        Text("The Tapo app account. Stored in your Keychain and only sent to the plug.")
          .font(.footnote)
          .foregroundStyle(.secondary)
      }
      Section {
        HStack {
          TextField("Plug IP address", text: $config.host, prompt: Text("Auto-detect"))
          Button("Find") { find() }
            .disabled(isWorking)
        }
      }
      HStack {
        Text(status)
          .font(.footnote)
          .foregroundStyle(.secondary)
          .lineLimit(3)
        Spacer()
        if isWorking { ProgressView().controlSize(.small) }
        Button("Save & Test") { test() }
          .keyboardShortcut(.defaultAction)
          .disabled(isWorking || !config.isComplete)
      }
    }
    .formStyle(.grouped)
    .frame(width: 420)
    .fixedSize(horizontal: false, vertical: true)
  }

  private func find() {
    isWorking = true
    status = "Scanning the network…"
    Task {
      let hosts = await TapoDiscovery.scan()
      if let first = hosts.first { config.host = first }
      status =
        switch hosts.count {
        case 0: "No Tapo device found."
        case 1: "Found a Tapo device."
        default: "Found \(hosts.count) Tapo devices: \(hosts.joined(separator: ", "))"
        }
      isWorking = false
    }
  }

  private func test() {
    isWorking = true
    status = "Connecting…"
    Task {
      defer { isWorking = false }
      config.email = config.email.trimmingCharacters(in: .whitespaces)
      config.host = config.host.trimmingCharacters(in: .whitespaces)
      if config.host.isEmpty {
        guard let host = await TapoDiscovery.scan().first else {
          status = "No Tapo device found."
          return
        }
        config.host = host
      }
      do {
        var session = try await TapoSession.open(
          host: config.host, email: config.email, password: config.password)
        let on = try await session.isOn()
        status = "Connected. The plug is \(on ? "on" : "off")."
        onSave(config)
      } catch {
        status = error.localizedDescription
      }
    }
  }
}
