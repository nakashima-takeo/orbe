public enum AgentSessionId {
  // CLI は、会話の ID を、記録のファイル名に使う。
  private static let limit = 255

  public static func isSafe(_ sessionId: String) -> Bool {
    guard sessionId.utf8.count <= limit, sessionId != ".", sessionId != "..",
      let first = sessionId.unicodeScalars.first, first != "-"
    else { return false }
    return sessionId.allSatisfy {
      $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "."
    }
      && sessionId.unicodeScalars.allSatisfy { scalar in
        if scalar == "-" || scalar == "_" || scalar == "." { return true }
        if scalar.properties.isAlphabetic || scalar.properties.numericType != nil { return true }
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: return true
        default: return false
        }
      }
  }
}
