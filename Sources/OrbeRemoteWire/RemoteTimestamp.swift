import Foundation

public struct RemoteTimestamp: Codable, Hashable, Sendable {
  public let milliseconds: Int64

  public init(_ date: Date) {
    milliseconds = Int64((date.timeIntervalSince1970 * 1000).rounded())
  }

  public var date: Date { Date(timeIntervalSince1970: Double(milliseconds) / 1000) }

  private static let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

  public init(from decoder: any Decoder) throws {
    self.init(try Self.style.parse(decoder.singleValueContainer().decode(String.self)))
  }

  public func encode(to encoder: any Encoder) throws {
    // ISO8601FormatStyle は、ミリ秒より下を切り捨てる。
    let date = Date(timeIntervalSince1970: (Double(milliseconds) + 0.5) / 1000)
    var container = encoder.singleValueContainer()
    try container.encode(date.formatted(Self.style))
  }
}
