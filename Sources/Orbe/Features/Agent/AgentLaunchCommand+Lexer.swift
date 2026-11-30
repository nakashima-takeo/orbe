import Foundation

/// 対話エージェントのカスタム起動コマンド文字列の POSIX sh 1 パス字句スキャナ。
extension AgentLaunchCommand {
  struct WordToken: Equatable {
    let raw: String
    /// 展開を含まない語について引用符・エスケープを解いた値。展開を含む場合は nil。
    let staticValue: String?
    let hasQuotesOrExpansion: Bool
    let isAssignment: Bool

    var isPlain: Bool { !hasQuotesOrExpansion }
  }

  enum Token: Equatable {
    case word(WordToken)
    case controlOp(String)
    case redirectOp(String)
    case lparen
    case rparen
  }

  struct Lexer {
    let scalars: [Unicode.Scalar]
    var index = 0

    init(_ text: String) { scalars = Array(text.unicodeScalars) }
    var isAtEnd: Bool { index >= scalars.count }
    var current: Unicode.Scalar { scalars[index] }

    func peek(_ offset: Int = 1) -> Unicode.Scalar? {
      index + offset < scalars.count ? scalars[index + offset] : nil
    }

    mutating func tokenize() -> Result<[Token], SyntaxError> {
      var tokens: [Token] = []
      do throws(SyntaxError) {
        while !isAtEnd {
          while !isAtEnd, current == " " { index += 1 }
          guard !isAtEnd else { break }
          if current == "#" { throw .comment }
          if let op = try readOperator() {
            tokens.append(op)
          } else {
            tokens.append(try readWordOrFdRedirect())
          }
        }
        return .success(tokens)
      } catch {
        return .failure(error)
      }
    }

    private mutating func readOperator() throws(SyntaxError) -> Token? {
      switch current {
      case "(":
        index += 1
        return .lparen
      case ")":
        index += 1
        return .rparen
      case "&":
        if peek() == "&" {
          index += 2
          return .controlOp("&&")
        }
        index += 1
        return .controlOp("&")
      case "|":
        if peek() == "|" {
          index += 2
          return .controlOp("||")
        }
        index += 1
        return .controlOp("|")
      case ";":
        if peek() == ";" {
          index += 2
          return .controlOp(";;")
        }
        index += 1
        return .controlOp(";")
      case "<", ">":
        return try readRedirect(prefix: "")
      default:
        return nil
      }
    }

    private mutating func readRedirect(prefix: String) throws(SyntaxError) -> Token {
      let first = current
      let second = peek()
      if first == "<", second == "<" { throw .heredoc }
      if let second,
        (first == ">" && (second == ">" || second == "&" || second == "|"))
          || (first == "<" && (second == "&" || second == ">"))
      {
        index += 2
        return .redirectOp(prefix + String(first) + String(second))
      }
      index += 1
      return .redirectOp(prefix + String(first))
    }

    private mutating func readWordOrFdRedirect() throws(SyntaxError) -> Token {
      var i = index
      while i < scalars.count, isASCIIDigit(scalars[i]) { i += 1 }
      if i > index, i < scalars.count, scalars[i] == "<" || scalars[i] == ">" {
        let prefix = String(String.UnicodeScalarView(scalars[index..<i]))
        index = i
        return try readRedirect(prefix: prefix)
      }
      return .word(try readWord())
    }

    private mutating func readWord() throws(SyntaxError) -> WordToken {
      let start = index
      var decoded: [Unicode.Scalar] = []
      var hasQuotes = false
      var hasExpansion = false
      var unquotedEqualsIndex: Int?
      while !isAtEnd, !isWordDelimiter(current) {
        switch current {
        case "'":
          hasQuotes = true
          try scanSingleQuoted(into: &decoded)
        case "\"":
          hasQuotes = true
          if try scanDoubleQuoted(into: &decoded) { hasExpansion = true }
        case "\\":
          hasQuotes = true
          index += 1
          guard !isAtEnd else { throw .trailingBackslash }
          decoded.append(current)
          index += 1
        case "$":
          hasExpansion = true
          try scanDollar(inDoubleQuote: false)
        case "`":
          hasExpansion = true
          try scanBackquote()
        default:
          if current == "=", unquotedEqualsIndex == nil, !hasQuotes, !hasExpansion {
            unquotedEqualsIndex = index
          }
          decoded.append(current)
          index += 1
        }
      }
      let raw = String(String.UnicodeScalarView(scalars[start..<index]))
      let isAssignment = unquotedEqualsIndex.map { isValidIdentifier(scalars[start..<$0]) } ?? false
      let staticValue = hasExpansion ? nil : String(String.UnicodeScalarView(decoded))
      return WordToken(
        raw: raw, staticValue: staticValue, hasQuotesOrExpansion: hasQuotes || hasExpansion,
        isAssignment: isAssignment)
    }
  }
}

private extension AgentLaunchCommand.Lexer {
  mutating func scanSingleQuoted(into decoded: inout [Unicode.Scalar])
    throws(AgentLaunchCommand.SyntaxError)
  {
    index += 1
    while !isAtEnd {
      if current == "'" {
        index += 1
        return
      }
      decoded.append(current)
      index += 1
    }
    throw .unclosedSingleQuote
  }

  /// ANSI-C クォート（`$'...'`）を走査する。`\'`・`\\` 等の `\` エスケープを 2 文字単位で読み飛ばす。
  mutating func scanDollarSingleQuoted() throws(AgentLaunchCommand.SyntaxError) {
    index += 1
    while !isAtEnd {
      if current == "'" {
        index += 1
        return
      }
      if current == "\\" {
        index += 1
        guard !isAtEnd else { throw .unclosedSingleQuote }
        index += 1
        continue
      }
      index += 1
    }
    throw .unclosedSingleQuote
  }

  mutating func scanDoubleQuoted(into decoded: inout [Unicode.Scalar])
    throws(AgentLaunchCommand.SyntaxError) -> Bool
  {
    index += 1
    var hasExpansion = false
    while !isAtEnd {
      switch current {
      case "\"":
        index += 1
        return hasExpansion
      case "\\":
        index += 1
        guard !isAtEnd else { throw .unclosedDoubleQuote }
        if current == "\"" || current == "\\" || current == "$" || current == "`" {
          decoded.append(current)
        } else {
          decoded.append("\\")
          decoded.append(current)
        }
        index += 1
      case "$":
        hasExpansion = true
        try scanDollar(inDoubleQuote: true)
      case "`":
        hasExpansion = true
        try scanBackquote()
      default:
        decoded.append(current)
        index += 1
      }
    }
    throw .unclosedDoubleQuote
  }

  mutating func scanDollar(inDoubleQuote: Bool) throws(AgentLaunchCommand.SyntaxError) {
    index += 1
    guard !isAtEnd else { return }
    if current == "(" {
      try scanCommandSubstitution()
    } else if current == "{" {
      try scanParameterExpansion()
    } else if !inDoubleQuote, current == "'" {
      try scanDollarSingleQuoted()
    }
  }

  mutating func scanCommandSubstitution() throws(AgentLaunchCommand.SyntaxError) {
    index += 1
    var parenDepth = 1
    var atWordStart = true
    var scratch: [Unicode.Scalar] = []
    while !isAtEnd {
      switch current {
      case " ":
        atWordStart = true
        index += 1
      case "#" where atWordStart:
        index = scalars.count
      case "(":
        parenDepth += 1
        atWordStart = true
        index += 1
      case ")":
        parenDepth -= 1
        index += 1
        if parenDepth == 0 { return }
        atWordStart = false
      case "'":
        try scanSingleQuoted(into: &scratch)
        atWordStart = false
      case "\"":
        _ = try scanDoubleQuoted(into: &scratch)
        atWordStart = false
      case "\\":
        index += 1
        guard !isAtEnd else { throw .unclosedSubstitution("$(") }
        index += 1
        atWordStart = false
      case "$":
        try scanDollar(inDoubleQuote: false)
        atWordStart = false
      case "`":
        try scanBackquote()
        atWordStart = false
      case "<" where peek() == "<":
        throw .heredoc
      case "|", "&", ";", ">", "<":
        atWordStart = true
        index += 1
      default:
        atWordStart = false
        index += 1
      }
    }
    throw .unclosedSubstitution("$(")
  }

  mutating func scanParameterExpansion() throws(AgentLaunchCommand.SyntaxError) {
    index += 1
    var scratch: [Unicode.Scalar] = []
    while !isAtEnd {
      switch current {
      case "}":
        index += 1
        return
      case "'":
        try scanSingleQuoted(into: &scratch)
      case "\"":
        _ = try scanDoubleQuoted(into: &scratch)
      case "\\":
        index += 1
        guard !isAtEnd else { throw .unclosedSubstitution("${") }
        index += 1
      case "$":
        try scanDollar(inDoubleQuote: false)
      case "`":
        try scanBackquote()
      default:
        index += 1
      }
    }
    throw .unclosedSubstitution("${")
  }

  mutating func scanBackquote() throws(AgentLaunchCommand.SyntaxError) {
    index += 1
    while !isAtEnd {
      if current == "`" {
        index += 1
        return
      }
      if current == "\\" {
        index += 1
        guard !isAtEnd else { throw .unclosedSubstitution("`") }
        index += 1
        continue
      }
      index += 1
    }
    throw .unclosedSubstitution("`")
  }

  func isWordDelimiter(_ s: Unicode.Scalar) -> Bool {
    s == " " || s == "|" || s == "&" || s == ";" || s == "<" || s == ">" || s == "(" || s == ")"
  }

  func isASCIIDigit(_ s: Unicode.Scalar) -> Bool {
    s.value >= 0x30 && s.value <= 0x39
  }

  func isValidIdentifier(_ slice: ArraySlice<Unicode.Scalar>) -> Bool {
    guard let first = slice.first, isIdentifierStart(first) else { return false }
    return slice.dropFirst().allSatisfy { isIdentifierStart($0) || isASCIIDigit($0) }
  }

  func isIdentifierStart(_ s: Unicode.Scalar) -> Bool {
    (s.value >= 0x41 && s.value <= 0x5A) || (s.value >= 0x61 && s.value <= 0x7A) || s == "_"
  }
}
