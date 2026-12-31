import Foundation

public enum AgentReportText {
  private static let limit = 1000

  public static func sanitized(_ text: String) -> String? { printable(text).flatMap(clipped) }

  // 制御文字も残す。見せる側が、見える形に書き直す。
  public static func clipped(_ text: String) -> String? {
    // 1 文字に結合文字をいくつでも付けられるので、文字の数では、大きさを抑えられない。
    let clipped = String(String.UnicodeScalarView(text.unicodeScalars.prefix(limit)))
    return clipped.allSatisfy(\.isWhitespace) ? nil : clipped
  }

  // 端末にもそのまま出力されるので、制御文字を除く。
  static func printable(_ text: String) -> String? {
    let printable = text.unicodeScalars.filter {
      $0.properties.generalCategory != .control || $0 == "\n" || $0 == "\t"
    }
    let trimmed = String(String.UnicodeScalarView(printable))
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }
}
