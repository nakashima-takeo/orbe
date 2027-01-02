import CryptoKit
import Foundation
import XCTest

@testable import Orbe
@testable import OrbeRemoteWire

// relay/worker.js と同じ決まりで、待機中の Mac とデバイスを対にする。
@MainActor
final class StandInRelay {
  struct Refusal {
    let status: Int
    var reason: String?
  }

  enum Side {
    case mac(allowed: Set<String>)
    case device(registration: String)
  }

  let installation: RelayInstallation
  var refusal: Refusal?
  // 止めている間は、つながっても、何も返さない。
  var isSilent = false {
    didSet { if !isSilent { for visit in visits { visit.shakeHands() } } }
  }
  // デバイスから Mac への内容を、release() まで届けずに持つ。
  var isHolding = false
  private(set) var requests: [String] = []
  private(set) var messages: [Data] = []
  private(set) var headers: [[String: String]] = []
  private let listener: RemoteListener
  private var visits: [Visit] = []
  private var held: [(message: Data, mac: Visit)] = []
  private weak var waiting: Visit?

  init() throws {
    listener = try RemoteListener.forTest()
    installation = RelayInstallation(
      url: try XCTUnwrap(URL(string: "http://[::1]:\(listener.port)")), token: .remoteNonce(),
      account: .init(id: "account", name: "個人"), programHash: Data())
    listener.start(from: RemoteMac.loopbackRange) { descriptor in
      DispatchQueue.main.async { MainActor.assumeIsolated { self.accept(descriptor) } }
    }
  }

  var endpoint: RemoteEndpoint { .relay(installation.url) }

  var hasWaitingMac: Bool { waiting != nil }

  var connectionCount: Int { visits.count }

  var heldCount: Int { held.count }

  func count(of path: String) -> Int { requests.filter { $0 == path }.count }

  func stop() {
    listener.close()
    hangUp()
  }

  func hangUp() {
    for visit in visits { visit.hangUp() }
  }

  func release() {
    isHolding = false
    for (message, mac) in held { mac.send(message) }
    held = []
  }

  private func accept(_ descriptor: Int32) {
    guard let socket = SocketChannel(fd: descriptor, queue: .main) else { return }
    let visit = Visit(socket, self)
    visits.append(visit)
    socket.open(for: visit)
  }

  // つないでよければ、どちらの側かを返す。
  fileprivate func admit(_ request: [String: String], _ path: String) -> Result<Side, Refusal> {
    requests.append(path)
    headers.append(request)
    guard let token = request["orbe-token"].flatMap({ Data(base64URL: $0) }) else {
      return .failure(Refusal(status: 400))
    }
    if let refusal { return .failure(refusal) }
    if path == "/1/mac" {
      guard token == installation.token else {
        return .failure(Refusal(status: 403, reason: "refused"))
      }
      let allowed = (request["orbe-allow"] ?? "").split(separator: ",").map(String.init)
      return .success(.mac(allowed: Set(allowed)))
    }
    guard let waiting, case .mac(let allowed) = waiting.side else {
      return .failure(Refusal(status: 503, reason: "absent"))
    }
    let hash = Data(SHA256.hash(data: token)).base64URL
    guard let entry = allowed.first(where: { $0.hasSuffix(":" + hash) }) else {
      return .failure(Refusal(status: 403, reason: "refused"))
    }
    return .success(.device(registration: String(entry.prefix { $0 != ":" })))
  }

  fileprivate func didOpen(_ visit: Visit) {
    guard case .mac = visit.side else { return }
    waiting?.close()
    waiting = visit
  }

  fileprivate func didReceive(_ message: Data, from visit: Visit) {
    messages.append(message)
    if let partner = visit.partner {
      if isHolding, case .device = visit.side { return held.append((message, partner)) }
      return partner.send(message)
    }
    guard case .device(let registration) = visit.side else { return }
    guard let mac = waiting, case .mac(let allowed) = mac.side,
      message.prefix(16).base64URL == registration,
      allowed.contains(where: { $0.hasPrefix(registration + ":") })
    else { return visit.close() }
    waiting = nil
    (visit.partner, mac.partner) = (mac, visit)
    mac.send(message)
  }

  fileprivate func didClose(_ visit: Visit) {
    visits.removeAll { $0 === visit }
    visit.partner?.close()
  }
}

extension StandInRelay.Refusal: Error {}

private struct Frame {
  let opcode: UInt8
  let payload: Data
  let isLast: Bool
}

@MainActor
private final class Visit {
  private let socket: SocketChannel
  private weak var relay: StandInRelay?
  private(set) var side: StandInRelay.Side?
  weak var partner: Visit?
  private var received = Data()
  private var message = Data()
  private var isClosing = false

  init(_ socket: SocketChannel, _ relay: StandInRelay) {
    self.socket = socket
    self.relay = relay
  }

  func send(_ message: Data) { write(0x2, message) }

  // close フレームは、番号を付けて送る。
  func close() {
    guard !isClosing else { return }
    isClosing = true
    write(0x8, Data([0x03, 0xe9]))
  }

  func hangUp() {
    socket.close()
    relay?.didClose(self)
  }

  private func receive(_ bytes: Data) {
    received += bytes
    shakeHands()
    while side != nil, let frame = nextFrame() {
      switch frame.opcode {
      case 0x0, 0x2:
        message += frame.payload
        guard frame.isLast else { continue }
        let whole = message
        message = Data()
        relay?.didReceive(whole, from: self)
      case 0x8:
        if !isClosing { write(0x8, frame.payload) }
        return hangUp()
      case 0x9: if relay?.isSilent != true { write(0xA, frame.payload) }
      default: break
      }
    }
  }

  func shakeHands() {
    guard side == nil, relay?.isSilent != true, let end = received.range(of: Data("\r\n\r\n".utf8)),
      let head = String(bytes: received[..<end.lowerBound], encoding: .utf8)
    else { return }
    let lines = head.components(separatedBy: "\r\n")
    received = Data(received[end.upperBound...])
    let headers = Dictionary(
      lines.dropFirst().compactMap { line -> (String, String)? in
        guard let colon = line.firstIndex(of: ":") else { return nil }
        return (
          line[..<colon].lowercased(),
          line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        )
      }, uniquingKeysWith: { first, _ in first })
    let path = String(lines[0].split(separator: " ")[1])
    switch relay?.admit(headers, path) {
    case .success(let side):
      self.side = side
      let key = (headers["sec-websocket-key"] ?? "") + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
      let accept = Data(Insecure.SHA1.hash(data: Data(key.utf8))).base64EncodedString()
      respond([
        "HTTP/1.1 101 Switching Protocols", "Upgrade: websocket", "Connection: Upgrade",
        "Sec-WebSocket-Accept: \(accept)",
      ])
      relay?.didOpen(self)
    case .failure(let refusal):
      respond(
        [
          "HTTP/1.1 \(refusal.status) Refused", "Content-Length: 0", "Connection: close",
          "Location: /elsewhere",
        ]
          + (refusal.reason.map { ["Orbe-Relay: \($0)"] } ?? []))
      socket.closeAfterDelivery()
    case nil: hangUp()
    }
  }

  private func respond(_ lines: [String]) {
    socket.send(Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8))
  }

  // クライアントのフレームは、いつもマスクされている。
  private func nextFrame() -> Frame? {
    let bytes = [UInt8](received.prefix(14))
    guard bytes.count >= 2 else { return nil }
    let sizeLength =
      switch bytes[1] & 0x7F {
      case 126: 2
      case 127: 8
      default: 0
      }
    let header = 2 + sizeLength + 4
    guard bytes.count >= header else { return nil }
    let size =
      sizeLength == 0
      ? Int(bytes[1] & 0x7F) : bytes[2..<2 + sizeLength].reduce(0) { $0 << 8 | Int($1) }
    guard received.count >= header + size else { return nil }
    let mask = bytes[(header - 4)..<header].map(\.self)
    let masked = received.dropFirst(header).prefix(size)
    let payload = Data(masked.enumerated().map { $1 ^ mask[$0 % 4] })
    received = Data(received.dropFirst(header + size))
    return Frame(opcode: bytes[0] & 0x0F, payload: payload, isLast: bytes[0] & 0x80 != 0)
  }

  private func write(_ opcode: UInt8, _ payload: Data) {
    var frame = Data([0x80 | opcode])
    switch payload.count {
    case ..<126: frame.append(UInt8(payload.count))
    case ..<65_536:
      frame += [126, UInt8(payload.count >> 8), UInt8(payload.count & 0xFF)]
    default:
      frame.append(127)
      frame += (0..<8).reversed().map { UInt8(truncatingIfNeeded: payload.count >> ($0 * 8)) }
    }
    socket.send(frame + payload)
  }
}

extension Visit: ControlChannelOwner {
  nonisolated var queue: DispatchQueue { .main }

  nonisolated func channelDidReceive(_ bytes: Data, validUntil _: ContinuousClock.Instant?) {
    MainActor.assumeIsolated { receive(bytes) }
  }

  nonisolated func channelDidDeliver() {}

  nonisolated func channelDidClose() {
    MainActor.assumeIsolated { relay?.didClose(self) }
  }
}
