import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class CloudflareFake {
  enum Call: String {
    case token, revoke, accounts, readSubdomain, createSubdomain, inspect, put, expose, delete
  }

  enum Fault {
    case refused(Int, code: Int? = nil, message: String = "")
    case replied(Int, String)
    case lost(isApplied: Bool = false)
    case held
  }

  struct Request {
    let call: Call
    let path: String
    let authorization: String?
    let body: Data

    var form: [String: String] {
      var components = URLComponents()
      components.percentEncodedQuery = String(bytes: body, encoding: .utf8)
      return Dictionary(
        uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    }

    var json: NSDictionary? {
      (try? JSONSerialization.jsonObject(with: body)) as? NSDictionary
    }
  }

  static let token = "secret-access-token"

  var accounts = [RelayInstallation.Account(id: "account-1", name: "Example")]
  var subdomain: String? = "example"
  var workers: Set<String> = []
  var faults: [Call: [Fault]] = [:]
  private(set) var requests: [Request] = []
  private(set) var held = 0

  var calls: [Call] { requests.map(\.call) }

  func sent(_ call: Call) -> [Request] { requests.filter { $0.call == call } }

  nonisolated var send: CloudflareTransport.Send { { try await self.answer($0) } }

  private func answer(_ request: URLRequest) async throws -> (Data, URLResponse) {
    let url = try XCTUnwrap(request.url)
    let call = try XCTUnwrap(Self.call(request.httpMethod, url), "知らない要求: \(url.path)")
    requests.append(
      Request(
        call: call, path: url.path,
        authorization: request.value(forHTTPHeaderField: "Authorization"),
        body: request.httpBody ?? Data()))
    let fault = faults[call]?.isEmpty == false ? faults[call]?.removeFirst() : nil
    switch fault {
    case nil:
      return reply(to: url, apply(call, url, request.httpBody))
    case .refused(let status, let code, let message):
      return reply(to: url, (status, Self.failure(code, message)))
    case .replied(let status, let body):
      return reply(to: url, (status, body))
    case .lost(let isApplied):
      if isApplied { _ = apply(call, url, request.httpBody) }
      throw URLError(.networkConnectionLost)
    case .held:
      held += 1
      defer { held -= 1 }
      _ = await AsyncGate().wait()
      throw URLError(.cancelled)
    }
  }

  private static func call(_ method: String?, _ url: URL) -> Call? {
    if url.host == "dash.cloudflare.com" {
      return ["/oauth2/token": .token, "/oauth2/revoke": .revoke][url.path]
    }
    guard url.host == "api.cloudflare.com" else { return nil }
    let parts = url.path.split(separator: "/").dropFirst(2).map(String.init)
    switch (method, parts.count, parts.last) {
    case ("GET", 1, "accounts"): return .accounts
    case ("GET", 4, "subdomain"): return .readSubdomain
    case ("PUT", 4, "subdomain"): return .createSubdomain
    case ("GET", 6, "settings"): return .inspect
    case ("POST", 6, "subdomain"): return .expose
    case ("PUT", 5, _): return .put
    case ("DELETE", 5, _): return .delete
    default: return nil
    }
  }

  private func apply(_ call: Call, _ url: URL, _ body: Data?) -> (Int, String) {
    let parts = url.path.split(separator: "/").map(String.init)
    let worker = parts.count > 6 ? parts[6] : ""
    let missing = (404, Self.failure(10_007, "missing"))
    switch call {
    case .token:
      return (200, #"{"access_token": "\#(Self.token)", "expires_in": 3600}"#)
    case .revoke:
      return (200, "")
    case .accounts:
      let list = accounts.map { #"{"id": "\#($0.id)", "name": "\#($0.name)", "type": "x"}"# }
      return (200, #"{"success": true, "result": [\#(list.joined(separator: ","))]}"#)
    case .readSubdomain:
      guard let subdomain else { return missing }
      return (200, #"{"success": true, "result": {"subdomain": "\#(subdomain)"}}"#)
    case .createSubdomain:
      let value = body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: String]
      subdomain = value?["subdomain"]
    case .inspect:
      guard workers.contains(worker) else { return missing }
    case .put:
      workers.insert(worker)
    case .expose:
      break
    case .delete:
      guard workers.remove(worker) != nil else { return missing }
      return (200, "")
    }
    return (200, #"{"success": true, "errors": [], "result": {}}"#)
  }

  private static func failure(_ code: Int?, _ message: String) -> String {
    let errors = code.map { #"{"code": \#($0), "message": "\#(message)"}"# } ?? ""
    return #"{"success": false, "errors": [\#(errors)], "result": null}"#
  }

  private func reply(to url: URL, _ answer: (Int, String)) -> (Data, URLResponse) {
    let response = HTTPURLResponse(
      url: url, statusCode: answer.0, httpVersion: nil, headerFields: nil)
    return (Data(answer.1.utf8), response ?? URLResponse())
  }
}

@MainActor
final class RelayStoreFake: RelayStoring {
  private(set) var relay: RelayInstallation?
  var fault: (any Error)?

  init(_ relay: RelayInstallation? = nil) { self.relay = relay }

  func saveRelay(_ relay: RelayInstallation) throws {
    if let fault { throw fault }
    self.relay = relay
  }

  func replaceRelay(with relay: RelayInstallation) throws { try saveRelay(relay) }

  func removeRelay() throws {
    if let fault { throw fault }
    relay = nil
  }
}

enum ReturnVisit {
  static func request(_ url: URL) -> String {
    "GET \(url.path)?\(url.query(percentEncoded: true) ?? "") HTTP/1.1\r\nHost: orbe.test\r\n\r\n"
  }

  static func send(_ text: String, on descriptor: Int32) {
    _ = text.withCString { Darwin.send(descriptor, $0, strlen($0), 0) }
  }

  static func reply(on descriptor: Int32) -> String {
    var limit = timeval(tv_sec: 10, tv_usec: 0)
    setsockopt(
      descriptor, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
    var received = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
      let count = recv(descriptor, &buffer, buffer.count, 0)
      guard count > 0 else {
        XCTAssertEqual(count, 0, "接続が閉じられない")
        break
      }
      received += buffer[..<count]
    }
    return String(bytes: received, encoding: .utf8) ?? ""
  }

  static func open(_ url: URL) throws -> String {
    let port = try XCTUnwrap(url.port.flatMap(UInt16.init(exactly:)))
    let descriptor = try TCP.connect(to: "127.0.0.1", port: port)
    defer { close(descriptor) }
    send(request(url), on: descriptor)
    return reply(on: descriptor)
  }
}
