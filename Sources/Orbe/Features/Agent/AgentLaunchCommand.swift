import Foundation

enum AgentLaunchCommand {
  enum SyntaxError: Error, Equatable {
    case controlCharacter
    case empty
    case unclosedSingleQuote
    case unclosedDoubleQuote
    case unclosedSubstitution(String)
    case unclosedGroup(String)
    case heredoc
    case trailingBackslash
    case comment
    case consecutiveOperator(String)
    case trailingOperator(String)
    case trailingCompoundEnd(String)
    case noCommand
    case shellSyntax
  }

  enum Warning: Equatable {
    case missingRequiredArgument(String)
    case compoundCommand
  }

  struct Inspection: Equatable {
    let normalized: String
    let error: SyntaxError?
    let warnings: [Warning]
  }

  struct SimpleCommand: Equatable {
    let assignments: [WordToken]
    let words: [WordToken]
  }

  enum WordPart: Equatable {
    case literal(Unicode.Scalar)
    case variable(String, quoted: Bool)
    case home
    case dynamic
  }

  struct WordToken: Equatable {
    let raw: String
    let parts: [WordPart]
    let isAssignment: Bool

    var staticValue: String? { Self.literalValue(parts[...]) }
    var isPlain: Bool { raw == staticValue }

    static func literalValue(_ parts: ArraySlice<WordPart>) -> String? {
      var value = ""
      for part in parts {
        guard case .literal(let scalar) = part else { return nil }
        value.unicodeScalars.append(scalar)
      }
      return value
    }
  }

  static func defaultCommand(for command: String) -> String {
    guard let profile = AgentCatalog.profile(command) else { return command }
    return ([command] + profile.requiredArguments).joined(separator: " ")
  }

  static func resumeArgsHint(for command: String) -> String? {
    guard let profile = AgentCatalog.profile(command) else { return nil }
    return "\(profile.resumeFlag) <id>"
  }

  static func trimASCIISpaces(_ raw: String) -> String {
    let scalars = raw.unicodeScalars
    guard let start = scalars.firstIndex(where: { $0 != " " }),
      let end = scalars.lastIndex(where: { $0 != " " })
    else { return "" }
    return String(scalars[start...end])
  }

  static func containsControlCharacter(_ raw: String) -> Bool {
    raw.unicodeScalars.contains { $0.value < 0x20 || (0x7F...0x9F).contains($0.value) }
  }

  static func inspect(_ raw: String, agent: String) -> Inspection {
    let (normalized, result) = validatedTokens(raw)
    switch result {
    case .failure(let error):
      return Inspection(normalized: normalized, error: error, warnings: [])
    case .success(let tokens):
      let warnings = collectWarnings(tokens: tokens, agent: agent)
      return Inspection(normalized: normalized, error: nil, warnings: warnings)
    }
  }

  static func normalizeAndCheckSyntax(_ raw: String) -> Result<String, SyntaxError> {
    let (normalized, result) = validatedTokens(raw)
    return result.map { _ in normalized }
  }

  static func parseSimpleCommand(_ raw: String) -> Result<SimpleCommand?, SyntaxError> {
    let (_, result) = validatedTokens(raw)
    return result.map { tokens in
      var words: [WordToken] = []
      for token in tokens {
        guard case .word(let word) = token else { return nil }
        words.append(word)
      }
      guard let index = words.firstIndex(where: { !$0.isAssignment }) else { return nil }
      let command = words[index]
      guard !command.isPlain || !isShellReservedWord(command.raw) else { return nil }
      return SimpleCommand(assignments: Array(words[..<index]), words: Array(words[index...]))
    }
  }

  static func isShellReservedWord(_ word: String) -> Bool {
    commandPrefixWords.contains(word) || compoundEndReservedWords.contains(word)
      || ["for", "case", "in"].contains(word)
  }

  static func validateForSave(_ raw: String) -> Result<String, SyntaxError> {
    switch normalizeAndCheckSyntax(raw) {
    case .failure(let error):
      return .failure(error)
    case .success(let normalized):
      return checkShellSyntax(normalized) ? .success(normalized) : .failure(.shellSyntax)
    }
  }

  static func checkShellSyntax(_ normalized: String, timeout: TimeInterval = 2.0) -> Bool {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-n", "-c", "--", normalized + " \"$@\""]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    let done = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in done.signal() }
    do {
      try process.run()
    } catch {
      return false
    }
    if done.wait(timeout: .now() + timeout) == .timedOut {
      process.terminate()
      return false
    }
    return process.terminationStatus == 0
  }
}

private extension AgentLaunchCommand {
  static let compoundEndReservedWords: Set<String> = ["}", "fi", "done", "esac"]
  static let commandPrefixWords: Set<String> = [
    "!", "if", "while", "until", "then", "do", "else", "elif", "{",
  ]

  static func validatedTokens(_ raw: String) -> (String, Result<[Token], SyntaxError>) {
    if containsControlCharacter(raw) { return (raw, .failure(.controlCharacter)) }
    let normalized = trimASCIISpaces(raw)
    var lexer = Lexer(normalized)
    let result = lexer.tokenize().flatMap { tokens -> Result<[Token], SyntaxError> in
      if let error = validateTokens(tokens) { return .failure(error) }
      return .success(tokens)
    }
    return (normalized, result)
  }

  struct GroupScanState {
    var parenDepth = 0
    var braceDepth = 0
    var atCommandStart = true

    mutating func consumeWord(_ w: WordToken, afterRedirect: Bool) {
      guard !afterRedirect else { return }
      if atCommandStart, w.isPlain, w.raw == "{" {
        braceDepth += 1
      } else if atCommandStart, w.isPlain, w.raw == "}", braceDepth > 0 {
        braceDepth -= 1
        atCommandStart = true
      } else if atCommandStart, w.isPlain,
        commandPrefixWords.contains(w.raw) || compoundEndReservedWords.contains(w.raw)
      {
        atCommandStart = true
      } else if atCommandStart, w.isAssignment {
        atCommandStart = true
      } else {
        atCommandStart = false
      }
    }
  }

  static func validateTokens(_ tokens: [Token]) -> SyntaxError? {
    guard !tokens.isEmpty else { return .empty }
    if let opError = validateOperatorsAndGroups(tokens) { return opError }
    let trimmed = trimmingTrailingRedirects(tokens)
    if case .rparen = trimmed.last { return .trailingCompoundEnd(")") }
    return validateLastSimpleCommand(tokens)
  }

  static func trimmingTrailingRedirects(_ tokens: [Token]) -> ArraySlice<Token> {
    var end = tokens.count
    while end >= 2, case .word = tokens[end - 1], case .redirectOp = tokens[end - 2] {
      end -= 2
    }
    return tokens[..<end]
  }

  static func validateOperatorsAndGroups(_ tokens: [Token]) -> SyntaxError? {
    var state = GroupScanState()
    for i in tokens.indices {
      let prev = i > 0 ? tokens[i - 1] : nil
      if let error = stepOperatorOrGroup(tokens, at: i, prev: prev, state: &state) {
        return error
      }
    }
    if state.parenDepth > 0 { return .unclosedGroup("(") }
    if state.braceDepth > 0 { return .unclosedGroup("{") }
    return nil
  }

  static func stepOperatorOrGroup(
    _ tokens: [Token], at index: Int, prev: Token?, state: inout GroupScanState
  ) -> SyntaxError? {
    switch tokens[index] {
    case .controlOp(let op):
      if let error = validateControlOperator(op, at: index, count: tokens.count, prev: prev) {
        return error
      }
      state.atCommandStart = true
    case .redirectOp(let op):
      guard index + 1 < tokens.count, case .word = tokens[index + 1] else {
        return .trailingOperator(op)
      }
    case .lparen:
      state.parenDepth += 1
      state.atCommandStart = true
    case .rparen:
      state.parenDepth -= 1
      if state.parenDepth < 0 { return .shellSyntax }
      state.atCommandStart = true
    case .word(let w):
      let afterRedirect: Bool
      if case .redirectOp = prev { afterRedirect = true } else { afterRedirect = false }
      state.consumeWord(w, afterRedirect: afterRedirect)
    }
    return nil
  }

  static func validateControlOperator(
    _ op: String, at index: Int, count: Int, prev: Token?
  ) -> SyntaxError? {
    if op == ";;" { return .consecutiveOperator(op) }
    if index == 0 { return .consecutiveOperator(op) }
    if case .controlOp = prev { return .consecutiveOperator(op) }
    if case .lparen = prev { return .consecutiveOperator(op) }
    if index == count - 1 { return .trailingOperator(op) }
    return nil
  }

  static func validateLastSimpleCommand(_ tokens: [Token]) -> SyntaxError? {
    let words = lastSimpleCommandWords(from: tokens)
    if let first = words.first, first.isPlain, compoundEndReservedWords.contains(first.raw) {
      return .trailingCompoundEnd(first.raw)
    }
    if words.isEmpty { return .noCommand }
    return nil
  }

  static func lastSimpleCommandWords(from tokens: [Token]) -> [WordToken] {
    var start = 0
    for i in tokens.indices {
      switch tokens[i] {
      case .controlOp, .lparen, .rparen: start = i + 1
      case .word, .redirectOp: break
      }
    }
    var result: [WordToken] = []
    var i = start
    var seenCommandWord = false
    while i < tokens.count {
      switch tokens[i] {
      case .redirectOp:
        i += 2
        continue
      case .word(let w):
        if !seenCommandWord {
          if w.isPlain, commandPrefixWords.contains(w.raw) {
            i += 1
            continue
          }
          if w.isAssignment {
            i += 1
            continue
          }
          seenCommandWord = true
        }
        result.append(w)
      case .controlOp, .lparen, .rparen:
        break
      }
      i += 1
    }
    return result
  }

  static func collectWarnings(tokens: [Token], agent: String) -> [Warning] {
    var warnings: [Warning] = []
    let commandWords = lastSimpleCommandWords(from: tokens)
    if let profile = AgentCatalog.profile(agent) {
      for required in profile.requiredArguments
      where !commandWords.contains(where: { $0.staticValue == required }) {
        warnings.append(.missingRequiredArgument(required))
      }
    }
    if tokens.contains(where: { if case .controlOp = $0 { true } else { false } }) {
      warnings.append(.compoundCommand)
    }
    return warnings
  }
}
