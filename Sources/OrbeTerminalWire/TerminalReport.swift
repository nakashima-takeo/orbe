import Foundation

// 端末ホストが、受け取った順に、画面側が反映するまで持つ。
public enum TerminalReport: Equatable, Sendable {
  // report.sock に届いた中身を、変えずに渡す。
  case hook(Data)
  case programStatus(ProgramStatus, receivedAt: Date?)
  case commandEnd(receivedAt: Date?)
}

// 違う版の画面側と端末ホストが読むので、公開した後は、種類と項目を足すことしかできない。
package struct WireReport: Codable {
  private enum CodingKeys: CodingKey {
    case hook, programStatus, commandEnd
  }

  // 知らない種類と、読めない要素では nil。
  package let value: TerminalReport?

  package init(value: TerminalReport) {
    self.value = value
  }

  package init(from decoder: any Decoder) throws {
    guard let content = try? decoder.container(keyedBy: CodingKeys.self) else {
      value = nil
      return
    }
    if let hook = try? content.decode(Data.self, forKey: .hook) {
      value = .hook(hook)
    } else if let status = try? content.decode(WireProgramStatus.self, forKey: .programStatus) {
      value = .programStatus(status.value, receivedAt: status.receivedAt)
    } else if let end = try? content.decode(WireCommandEnd.self, forKey: .commandEnd) {
      value = .commandEnd(receivedAt: end.receivedAt)
    } else {
      value = nil
    }
  }

  package func encode(to encoder: any Encoder) throws {
    var content = encoder.container(keyedBy: CodingKeys.self)
    switch value {
    case .hook(let bytes): try content.encode(bytes, forKey: .hook)
    case .programStatus(let status, let receivedAt):
      try content.encode(
        WireProgramStatus(value: status, receivedAt: receivedAt), forKey: .programStatus)
    case .commandEnd(let receivedAt):
      try content.encode(WireCommandEnd(receivedAt: receivedAt), forKey: .commandEnd)
    case nil: break
    }
  }
}

private struct WireProgramStatus: Codable {
  private enum CodingKeys: CodingKey {
    case state, kind, app, message, receivedAt
  }

  let value: ProgramStatus
  let receivedAt: Date?

  init(value: ProgramStatus, receivedAt: Date?) {
    self.value = value
    self.receivedAt = receivedAt
  }

  init(from decoder: any Decoder) throws {
    let content = try decoder.container(keyedBy: CodingKeys.self)
    value = ProgramStatus(
      state: try content.decode(ProgramStatus.State.self, forKey: .state),
      kind: content.value(.kind, or: nil), app: content.value(.app, or: nil),
      message: content.value(.message, or: nil))
    let receivedAt: Double? = content.value(.receivedAt, or: nil)
    self.receivedAt = receivedAt.map(Date.init(timeIntervalSince1970:))
  }

  func encode(to encoder: any Encoder) throws {
    var content = encoder.container(keyedBy: CodingKeys.self)
    try content.encode(value.state, forKey: .state)
    try content.encodeIfPresent(value.kind, forKey: .kind)
    try content.encodeIfPresent(value.app, forKey: .app)
    try content.encodeIfPresent(value.message, forKey: .message)
    try content.encodeIfPresent(receivedAt?.timeIntervalSince1970, forKey: .receivedAt)
  }
}

private struct WireCommandEnd: Codable {
  private enum CodingKeys: CodingKey {
    case receivedAt
  }

  let receivedAt: Date?

  init(receivedAt: Date?) {
    self.receivedAt = receivedAt
  }

  init(from decoder: any Decoder) throws {
    let content = try decoder.container(keyedBy: CodingKeys.self)
    let receivedAt: Double? = content.value(.receivedAt, or: nil)
    self.receivedAt = receivedAt.map(Date.init(timeIntervalSince1970:))
  }

  func encode(to encoder: any Encoder) throws {
    var content = encoder.container(keyedBy: CodingKeys.self)
    try content.encodeIfPresent(receivedAt?.timeIntervalSince1970, forKey: .receivedAt)
  }
}
