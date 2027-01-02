import Foundation

extension AgentLaunchCommand {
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
      var decoded: [WordPart] = []
      var braceSeparators: [Bool] = []
      var equals: Int?
      while !isAtEnd, !isWordDelimiter(current) {
        switch current {
        case "'":
          try scanSingleQuoted(into: &decoded)
        case "\"":
          try scanDoubleQuoted(into: &decoded)
        case "\\":
          index += 1
          guard !isAtEnd else { throw .trailingBackslash }
          decoded.append(.literal(current))
          index += 1
        case "$":
          decoded.append(try scanDollar(inDoubleQuote: false))
        case "`":
          try scanBackquote()
          decoded.append(.dynamic)
        default:
          if current == "=", equals == nil { equals = index }
          let startsPath = index == start || equals == index - 1 || decoded.last == .literal(":")
          decoded.append(unquotedPart(startsPath: startsPath, braceSeparators: &braceSeparators))
          index += 1
        }
      }
      let raw = String(String.UnicodeScalarView(scalars[start..<index]))
      let isAssignment =
        equals.map { end in
          let name = scalars[start..<end]
          return isValidIdentifier(name.last == "+" ? name.dropLast() : name)
        } ?? false
      return WordToken(raw: raw, parts: decoded, isAssignment: isAssignment)
    }

    private func unquotedPart(startsPath: Bool, braceSeparators: inout [Bool]) -> WordPart {
      switch current {
      case "{":
        braceSeparators.append(false)
      case ",", ".":
        if !braceSeparators.isEmpty, current == "," || peek() == "." {
          braceSeparators[braceSeparators.count - 1] = true
        }
      case "}":
        if braceSeparators.popLast() == true { return .dynamic }
      case "~" where startsPath:
        let endsPrefix = peek().map { $0 == "/" || $0 == ":" || isWordDelimiter($0) } ?? true
        return endsPrefix ? .home : .dynamic
      case "*", "?", "[":
        return .dynamic
      default:
        break
      }
      return .literal(current)
    }
  }
}

private extension AgentLaunchCommand.Lexer {
  mutating func scanSingleQuoted(into decoded: inout [AgentLaunchCommand.WordPart])
    throws(AgentLaunchCommand.SyntaxError)
  {
    index += 1
    while !isAtEnd {
      if current == "'" {
        index += 1
        return
      }
      decoded.append(.literal(current))
      index += 1
    }
    throw .unclosedSingleQuote
  }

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

  mutating func scanDoubleQuoted(into decoded: inout [AgentLaunchCommand.WordPart])
    throws(AgentLaunchCommand.SyntaxError)
  {
    index += 1
    while !isAtEnd {
      switch current {
      case "\"":
        index += 1
        return
      case "\\":
        index += 1
        guard !isAtEnd else { throw .unclosedDoubleQuote }
        if current == "\"" || current == "\\" || current == "$" || current == "`" {
          decoded.append(.literal(current))
        } else {
          decoded.append(.literal("\\"))
          decoded.append(.literal(current))
        }
        index += 1
      case "$":
        decoded.append(try scanDollar(inDoubleQuote: true))
      case "`":
        try scanBackquote()
        decoded.append(.dynamic)
      default:
        decoded.append(.literal(current))
        index += 1
      }
    }
    throw .unclosedDoubleQuote
  }

  mutating func scanDollar(inDoubleQuote: Bool) throws(AgentLaunchCommand.SyntaxError)
    -> AgentLaunchCommand.WordPart
  {
    index += 1
    guard !isAtEnd else { return .dynamic }
    let name: ArraySlice<Unicode.Scalar>
    switch current {
    case "(":
      try scanCommandSubstitution()
      return .dynamic
    case "{":
      let start = index + 1
      try scanParameterExpansion()
      name = scalars[start..<(index - 1)]
      guard isValidIdentifier(name) else { return .dynamic }
    case "'" where !inDoubleQuote:
      try scanDollarSingleQuoted()
      return .dynamic
    case "$", "?", "!", "-", "@", "*", "#":
      index += 1
      return .dynamic
    case _ where isASCIIDigit(current):
      index += 1
      return .dynamic
    default:
      guard isIdentifierStart(current) else { return .dynamic }
      let start = index
      while !isAtEnd, isIdentifierStart(current) || isASCIIDigit(current) { index += 1 }
      name = scalars[start..<index]
    }
    return .variable(String(String.UnicodeScalarView(name)), quoted: inDoubleQuote)
  }

  mutating func scanCommandSubstitution() throws(AgentLaunchCommand.SyntaxError) {
    index += 1
    var parenDepth = 1
    var atWordStart = true
    var scratch: [AgentLaunchCommand.WordPart] = []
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
        try scanDoubleQuoted(into: &scratch)
        atWordStart = false
      case "\\":
        index += 1
        guard !isAtEnd else { throw .unclosedSubstitution("$(") }
        index += 1
        atWordStart = false
      case "$":
        _ = try scanDollar(inDoubleQuote: false)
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
    var scratch: [AgentLaunchCommand.WordPart] = []
    while !isAtEnd {
      switch current {
      case "}":
        index += 1
        return
      case "'":
        try scanSingleQuoted(into: &scratch)
      case "\"":
        try scanDoubleQuoted(into: &scratch)
      case "\\":
        index += 1
        guard !isAtEnd else { throw .unclosedSubstitution("${") }
        index += 1
      case "$":
        _ = try scanDollar(inDoubleQuote: false)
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
