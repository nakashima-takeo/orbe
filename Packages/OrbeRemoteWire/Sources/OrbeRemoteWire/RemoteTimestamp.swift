import Foundation

public struct RemoteTimestamp: Hashable, Sendable {
  public let milliseconds: Int64

  public init(_ date: Date) {
    milliseconds = Int64((date.timeIntervalSince1970 * 1000).rounded())
  }

  public var date: Date { Date(timeIntervalSince1970: Double(milliseconds) / 1000) }
}

extension RemoteTimestamp: Codable {
  private static let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

  public init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    let text = try container.decode(String.self)
    guard let date = try? Self.format.parse(text) else {
      throw DecodingError.dataCorruptedError(
        in: container, debugDescription: "invalid timestamp: \(text)")
    }
    self.init(date)
  }

  public func encode(to encoder: any Encoder) throws {
    // ISO8601FormatStyle のミリ秒は、Foundation の版により切り捨てか四捨五入になる。どちらでも同じ文字になるよう、0.25 ミリ秒を足す。
    let date = Date(timeIntervalSince1970: (Double(milliseconds) + 0.25) / 1000)
    var container = encoder.singleValueContainer()
    try container.encode(Self.format.format(date))
  }
}
