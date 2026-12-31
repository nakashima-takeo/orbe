import Foundation

public struct RemoteTimestamp: Hashable, Sendable {
  public let milliseconds: Int64

  public init(_ date: Date) {
    milliseconds = Int64((date.timeIntervalSince1970 * 1000).rounded())
  }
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
    // ISO8601FormatStyle はミリ秒より下を切り捨てる。Date の誤差で 1 ミリ秒前の文字にならないよう、0.5 ミリ秒を足す。
    let date = Date(timeIntervalSince1970: (Double(milliseconds) + 0.5) / 1000)
    var container = encoder.singleValueContainer()
    try container.encode(Self.format.format(date))
  }
}
