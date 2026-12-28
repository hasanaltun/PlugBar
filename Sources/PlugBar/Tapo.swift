import CommonCrypto
import CryptoKit
import Foundation

enum TapoError: LocalizedError {
  case unreachable
  case localAccessDisabled
  case badCredentials
  case device(Int)
  case unexpected(String)

  var errorDescription: String? {
    switch self {
    case .unreachable:
      "Plug not reachable on the local network."
    case .localAccessDisabled:
      "The plug rejected local login. In the Tapo app enable Me > Third-Party Services > Third-Party Compatibility."
    case .badCredentials:
      "Wrong TP-Link ID email or password."
    case .device(let code):
      "The plug returned error \(code)."
    case .unexpected(let message):
      message
    }
  }
}

private func sha256(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }
private func sha1(_ data: Data) -> Data { Data(Insecure.SHA1.hash(data: data)) }

private func aesCBC(_ operation: CCOperation, key: Data, iv: Data, input: Data) throws -> Data {
  var output = Data(count: input.count + kCCBlockSizeAES128)
  var moved = 0
  let capacity = output.count
  let status = output.withUnsafeMutableBytes { out in
    input.withUnsafeBytes { inp in
      key.withUnsafeBytes { k in
        iv.withUnsafeBytes { v in
          CCCrypt(
            operation, CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
            k.baseAddress, key.count, v.baseAddress,
            inp.baseAddress, input.count, out.baseAddress, capacity, &moved)
        }
      }
    }
  }
  guard status == kCCSuccess else { throw TapoError.unexpected("Encryption failed (\(status)).") }
  return output.prefix(moved)
}

/// KLAP v2 session keys, derived from both handshake seeds and the account hash.
struct KlapCipher: Sendable {
  private let key: Data
  private let ivPrefix: Data
  private let signatureKey: Data
  private(set) var sequence: Int32

  static func authHash(email: String, password: String) -> Data {
    sha256(sha1(Data(email.utf8)) + sha1(Data(password.utf8)))
  }

  init(localSeed: Data, remoteSeed: Data, authHash: Data) {
    let seeds = localSeed + remoteSeed + authHash
    key = sha256(Data("lsk".utf8) + seeds).prefix(16)
    let iv = sha256(Data("iv".utf8) + seeds)
    ivPrefix = iv.prefix(12)
    sequence = iv.suffix(4).reduce(Int32(0)) { ($0 << 8) | Int32($1) }
    signatureKey = sha256(Data("ldk".utf8) + seeds).prefix(28)
  }

  private var sequenceBytes: Data {
    withUnsafeBytes(of: sequence.bigEndian) { Data($0) }
  }

  mutating func encrypt(_ message: Data) throws -> Data {
    sequence &+= 1
    let cipherText = try aesCBC(
      CCOperation(kCCEncrypt), key: key, iv: ivPrefix + sequenceBytes, input: message)
    return sha256(signatureKey + sequenceBytes + cipherText) + cipherText
  }

  func decrypt(_ message: Data) throws -> Data {
    guard message.count > 32 else { throw TapoError.unexpected("Short response from plug.") }
    return try aesCBC(
      CCOperation(kCCDecrypt), key: key, iv: ivPrefix + sequenceBytes, input: message.dropFirst(32))
  }
}

struct TapoSession: Sendable {
  let host: String
  private let cookie: String
  private var cipher: KlapCipher

  static func open(host: String, email: String, password: String) async throws -> TapoSession {
    var candidates = [email]
    if email.lowercased() != email { candidates.append(email.lowercased()) }
    var lastError: Error = TapoError.badCredentials
    for candidate in candidates {
      do {
        return try await handshake(
          host: host, authHash: KlapCipher.authHash(email: candidate, password: password))
      } catch TapoError.badCredentials {
        lastError = TapoError.badCredentials
      }
    }
    throw lastError
  }

  private static func handshake(host: String, authHash: Data) async throws -> TapoSession {
    let localSeed = Data((0..<16).map { _ in UInt8.random(in: .min ... .max) })
    let first: HTTPResponse
    do {
      first = try await httpPost(host: host, path: "/app/handshake1", body: localSeed)
    } catch {
      throw TapoError.unreachable
    }
    if first.status == 403 { throw TapoError.localAccessDisabled }
    guard first.status == 200, first.body.count == 48 else {
      throw TapoError.unexpected("Unexpected handshake response (\(first.status)).")
    }
    let remoteSeed = first.body.prefix(16)
    guard first.body.suffix(32) == sha256(localSeed + remoteSeed + authHash) else {
      throw TapoError.badCredentials
    }
    guard let cookie = first.headers["set-cookie"]?.split(separator: ";").first.map(String.init) else {
      throw TapoError.unexpected("Plug did not return a session.")
    }
    let second = try await httpPost(
      host: host, path: "/app/handshake2", body: sha256(remoteSeed + localSeed + authHash),
      cookie: cookie)
    guard second.status == 200 else { throw TapoError.badCredentials }
    return TapoSession(
      host: host, cookie: cookie,
      cipher: KlapCipher(localSeed: localSeed, remoteSeed: Data(remoteSeed), authHash: authHash))
  }

  private mutating func request(_ payload: [String: Any]) async throws -> [String: Any] {
    let body = try cipher.encrypt(JSONSerialization.data(withJSONObject: payload))
    let response = try await httpPost(
      host: host, path: "/app/request?seq=\(cipher.sequence)", body: body, cookie: cookie)
    guard response.status == 200 else {
      throw TapoError.unexpected("Request failed (\(response.status)).")
    }
    let plain = try cipher.decrypt(response.body)
    guard let json = try JSONSerialization.jsonObject(with: plain) as? [String: Any] else {
      throw TapoError.unexpected("Unreadable response from plug.")
    }
    let code = json["error_code"] as? Int ?? -1
    guard code == 0 else { throw TapoError.device(code) }
    return json["result"] as? [String: Any] ?? [:]
  }

  mutating func isOn() async throws -> Bool {
    let info = try await request(["method": "get_device_info"])
    guard let on = info["device_on"] as? Bool else {
      throw TapoError.unexpected("Plug did not report its state.")
    }
    return on
  }

  mutating func setOn(_ on: Bool) async throws {
    _ = try await request(["method": "set_device_info", "params": ["device_on": on]])
  }
}

enum TapoDiscovery {
  private static func localPrefixes() -> [String] {
    var prefixes: [String] = []
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0 else { return [] }
    defer { freeifaddrs(list) }
    var cursor = list
    while let entry = cursor {
      defer { cursor = entry.pointee.ifa_next }
      guard let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
        entry.pointee.ifa_flags & UInt32(IFF_LOOPBACK) == 0
      else { continue }
      var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
      getnameinfo(
        address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0,
        NI_NUMERICHOST)
      let text = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
      let parts = text.split(separator: ".")
      guard parts.count == 4, ["192", "10", "172"].contains(String(parts[0])) else { continue }
      let prefix = parts.prefix(3).joined(separator: ".")
      if !prefixes.contains(prefix) { prefixes.append(prefix) }
    }
    return prefixes
  }

  private static func isTapo(_ host: String) async -> Bool {
    let probe = Data(#"{"method":"get_device_info"}"#.utf8)
    guard
      let response = try? await httpPost(
        host: host, path: "/app", body: probe, contentType: "application/json", timeout: 1.5)
    else { return false }
    return response.headers["server"]?.hasPrefix("SHIP") == true
      && String(decoding: response.body, as: UTF8.self).contains("error_code")
  }

  /// Scans the local /24 networks for devices that answer like a Tapo plug.
  static func scan() async -> [String] {
    let hosts = localPrefixes().flatMap { prefix in (1...254).map { "\(prefix).\($0)" } }
    return await withTaskGroup(of: String?.self) { group in
      for host in hosts {
        group.addTask { await isTapo(host) ? host : nil }
      }
      var found: [String] = []
      for await host in group {
        if let host { found.append(host) }
      }
      return found.sorted()
    }
  }
}
