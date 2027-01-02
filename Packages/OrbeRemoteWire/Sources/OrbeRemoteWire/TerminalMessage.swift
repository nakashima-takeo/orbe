import Foundation

public enum TerminalLimits {
  public static let columns = 1...2048
  public static let rows = 1...1024
  // 0 は、セルの大きさが分からないことを表す。
  public static let cellLength = 0...4096
  public static let historyRows = 0...100_000
  public static let nameLength = 256
  public static let pasteLength = 4 << 20
}

enum TerminalStreamEffect: Equatable {
  case none
  case paste(length: Int)
  case endOfPaste
  case close
}

protocol TerminalMessage: Equatable, Sendable {
  // 知らない種類では nil を返し、壊れた中身では失敗する。
  static func decode(kind: UInt8, _ content: Data) throws(SecureChannelFailure) -> Self?
  var encoded: (kind: UInt8, content: Data) { get }
  var effect: TerminalStreamEffect { get }
}

protocol TerminalFields: Codable {
  var isWithinLimits: Bool { get }
}

extension TerminalFields {
  init(json: Data) throws(SecureChannelFailure) {
    guard let fields = try? JSONDecoder().decode(Self.self, from: json), fields.isWithinLimits
    else { throw .rejected }
    self = fields
  }

  var json: Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    do { return try encoder.encode(self) } catch { preconditionFailure("JSON にできない値") }
  }
}
