import Foundation
import Network

struct HTTPResponse: Sendable {
  var status: Int
  var headers: [String: String]
  var body: Data
}

enum HTTPError: Error {
  case timeout
  case malformed
}

private final class Exchange: @unchecked Sendable {
  private let lock = NSLock()
  private var finished = false
  // Only touched on the connection queue.
  var buffer = Data()

  func finishOnce(_ work: () -> Void) {
    lock.lock()
    let first = !finished
    finished = true
    lock.unlock()
    if first { work() }
  }
}

private func parse(_ data: Data, connectionClosed: Bool) -> HTTPResponse? {
  guard let split = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
  let head = String(decoding: data[data.startIndex..<split.lowerBound], as: UTF8.self)
  let lines = head.components(separatedBy: "\r\n")
  let statusParts = lines.first?.split(separator: " ") ?? []
  guard statusParts.count >= 2, let status = Int(statusParts[1]) else { return nil }
  var headers: [String: String] = [:]
  for line in lines.dropFirst() {
    guard let colon = line.firstIndex(of: ":") else { continue }
    let name = line[..<colon].lowercased()
    headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
  }
  let body = data[split.upperBound...]
  if let length = headers["content-length"].flatMap(Int.init) {
    guard body.count >= length else { return nil }
    return HTTPResponse(status: status, headers: headers, body: Data(body.prefix(length)))
  }
  return connectionClosed ? HTTPResponse(status: status, headers: headers, body: Data(body)) : nil
}

private func postOnce(
  host: String, path: String, body: Data, contentType: String, cookie: String?,
  wifiOnly: Bool, timeout: TimeInterval
) async throws -> HTTPResponse {
  let parameters = NWParameters.tcp
  if wifiOnly { parameters.requiredInterfaceType = .wifi }
  let connection = NWConnection(host: NWEndpoint.Host(host), port: 80, using: parameters)
  let queue = DispatchQueue(label: "plugbar.http")
  let exchange = Exchange()

  var request = "POST \(path) HTTP/1.1\r\nHost: \(host)\r\nContent-Type: \(contentType)\r\n"
  request += "Content-Length: \(body.count)\r\nConnection: close\r\n"
  if let cookie { request += "Cookie: \(cookie)\r\n" }
  request += "\r\n"
  let payload = Data(request.utf8) + body

  return try await withCheckedThrowingContinuation { continuation in
    let finish: @Sendable (Result<HTTPResponse, Error>) -> Void = { result in
      exchange.finishOnce {
        connection.cancel()
        continuation.resume(with: result)
      }
    }

    @Sendable func receive() {
      connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
        if let data { exchange.buffer.append(data) }
        let closed = isComplete || error != nil
        if let response = parse(exchange.buffer, connectionClosed: closed) {
          finish(.success(response))
        } else if closed {
          finish(.failure(error ?? HTTPError.malformed))
        } else {
          receive()
        }
      }
    }

    connection.stateUpdateHandler = { state in
      switch state {
      case .ready:
        connection.send(content: payload, completion: .contentProcessed { error in
          if let error { finish(.failure(error)) } else { receive() }
        })
      case .failed(let error), .waiting(let error):
        finish(.failure(error))
      default:
        break
      }
    }
    connection.start(queue: queue)
    queue.asyncAfter(deadline: .now() + timeout) { finish(.failure(HTTPError.timeout)) }
  }
}

/// Posts to a LAN host. Wi-Fi is tried first because a wired interface on the
/// same subnet may be isolated from wireless clients.
func httpPost(
  host: String, path: String, body: Data, contentType: String = "application/octet-stream",
  cookie: String? = nil, timeout: TimeInterval = 3
) async throws -> HTTPResponse {
  do {
    return try await postOnce(
      host: host, path: path, body: body, contentType: contentType, cookie: cookie,
      wifiOnly: true, timeout: timeout)
  } catch {
    return try await postOnce(
      host: host, path: path, body: body, contentType: contentType, cookie: cookie,
      wifiOnly: false, timeout: timeout)
  }
}
