public enum AgentSessionId {
  public static func isSafe(_ sessionId: String) -> Bool {
    !sessionId.isEmpty
      && !sessionId.hasPrefix("-")
      && sessionId.allSatisfy {
        $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "."
      }
  }
}
