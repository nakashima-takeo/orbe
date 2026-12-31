import Foundation

public struct Passage: Equatable, Sendable {
  public static let byteLimit = 128 * 1024

  public let text: String
  public let truncated: Bool

  public init?(_ text: String, truncated: Bool = false) {
    guard let printable = AgentReportText.printable(text) else { return nil }
    self.text = Self.fitting(printable)
    self.truncated = truncated || self.text.utf8.count < printable.utf8.count
  }

  private static func fitting(_ text: String) -> String {
    let utf8 = text.utf8
    guard var end = utf8.index(utf8.startIndex, offsetBy: byteLimit, limitedBy: utf8.endIndex)
    else { return text }
    while end.samePosition(in: text.unicodeScalars) == nil { utf8.formIndex(before: &end) }
    return String(text[..<end])
  }
}

extension Passage: Codable {
  private enum CodingKeys: CodingKey {
    case text, truncated
  }

  public init(from decoder: any Decoder) throws {
    let content = try decoder.container(keyedBy: CodingKeys.self)
    guard
      let passage = Passage(
        try content.decode(String.self, forKey: .text),
        truncated: content.value(.truncated, or: false))
    else {
      throw DecodingError.dataCorruptedError(
        forKey: .text, in: content, debugDescription: "empty text")
    }
    self = passage
  }
}
