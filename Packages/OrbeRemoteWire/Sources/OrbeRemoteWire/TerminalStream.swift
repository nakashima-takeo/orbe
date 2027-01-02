import Foundation

public struct TerminalStreamID: RawRepresentable, Codable, Hashable, Sendable {
  public let rawValue: UInt32

  public init(rawValue: UInt32) { self.rawValue = rawValue }
}

public struct OpenTerminalRequest: Codable, Equatable, Sendable {
  public static let verb = "open_terminal"

  public var tabId: Int
  public var stream: TerminalStreamID

  public init(tabId: Int, stream: TerminalStreamID) {
    self.tabId = tabId
    self.stream = stream
  }
}

extension HelloReply {
  public var allowsTerminals: Bool { verbs.contains(OpenTerminalRequest.verb) }
}

struct TerminalStreamTable {
  private struct Stream {
    var isAccepted: Bool
    var pastedLength = 0
  }

  private var used: Set<TerminalStreamID> = []
  private var open: [TerminalStreamID: Stream] = [:]

  func isUsed(_ stream: TerminalStreamID) -> Bool { used.contains(stream) }

  func isOpen(_ stream: TerminalStreamID) -> Bool { open[stream] != nil }

  func isAccepted(_ stream: TerminalStreamID) -> Bool { open[stream]?.isAccepted == true }

  mutating func request() -> TerminalStreamID {
    let stream = TerminalStreamID(rawValue: UInt32(used.count + 1))
    used.insert(stream)
    open[stream] = Stream(isAccepted: false)
    return stream
  }

  mutating func accept(_ stream: TerminalStreamID) throws(SecureChannelFailure) {
    guard used.insert(stream).inserted else { throw .rejected }
    open[stream] = Stream(isAccepted: true)
  }

  mutating func close(_ stream: TerminalStreamID) { open[stream] = nil }

  // 届いたなら、相手は端末を開いている。種類の分からないレコードでも同じ。
  mutating func didReceive(on stream: TerminalStreamID) { open[stream]?.isAccepted = true }

  mutating func didExchange(
    _ effect: TerminalStreamEffect, on stream: TerminalStreamID
  ) throws(SecureChannelFailure) {
    switch effect {
    case .none: break
    case .paste(let length):
      let total = (open[stream]?.pastedLength ?? 0) + length
      guard total <= TerminalLimits.pasteLength else { throw .rejected }
      open[stream]?.pastedLength = total
    case .endOfPaste: open[stream]?.pastedLength = 0
    case .close: close(stream)
    }
  }
}
