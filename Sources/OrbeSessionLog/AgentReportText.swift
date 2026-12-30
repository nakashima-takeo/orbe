import Foundation

public enum AgentReportText {
  private static let limit = 1000

  // 端末にもそのまま出力されるので、制御文字を除く。
  public static func sanitized(_ text: String) -> String? {
    let printable = text.unicodeScalars.filter {
      $0.properties.generalCategory != .control || $0 == "\n" || $0 == "\t"
    }
    let trimmed = String(String.UnicodeScalarView(printable))
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    // 1 文字に結合文字をいくつでも付けられるので、文字の数では、大きさを抑えられない。
    return String(String.UnicodeScalarView(trimmed.unicodeScalars.prefix(limit)))
  }
}
