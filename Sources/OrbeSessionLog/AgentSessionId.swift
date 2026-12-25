public enum AgentSessionId {
  public static func isSafe(_ sessionId: String) -> Bool {
    guard let first = sessionId.unicodeScalars.first, first != "-" else { return false }
    return sessionId.allSatisfy {
      $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "."
    }
  }
}
