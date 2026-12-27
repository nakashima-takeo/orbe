import Foundation

extension LinkDetector {
  private enum MailtoSegmentStop {
    case comma
    case suffix
    case end
    case invalid
  }

  private enum MailtoDomainLiteralState {
    case beforeAt
    case plainDomain
    case bracketLiteral
    case percentLiteral
    case afterLiteral
    case trailingPunctuationAfterColon
    case invalid

    var isInDomainLiteral: Bool {
      self == .bracketLiteral || self == .percentLiteral
    }
  }

  static func scanMailtoBodyEnd(
    in text: String, from start: String.Index, schemes: Schemes
  ) -> String.Index {
    var cursor = start
    var brackets = BracketDepths()
    var lastValidEnd: String.Index?
    while cursor < text.endIndex {
      let segStart = cursor
      let stop = scanMailtoSegment(
        in: text, cursor: &cursor, brackets: &brackets,
        abortOnInvalid: lastValidEnd != nil, schemes: schemes)
      let segment = text[segStart..<cursor]
      switch stop {
      case .invalid:
        return lastValidEnd ?? cursor
      case .suffix:
        if let lastValidEnd, !isValidMailtoRecipient(segment.unicodeScalars) {
          let trimmed = trimmingTrailingASCIIPunctuation(segment)
          guard isValidMailtoRecipient(trimmed.unicodeScalars),
            let suffixEnd = trailingPunctuationOnlySuffixEnd(
              in: text, from: cursor, brackets: brackets)
          else {
            return lastValidEnd
          }
          return suffixEnd
        }
        return scanMailtoSuffixEnd(in: text, from: cursor, brackets: brackets)
      case .comma:
        let trimmed = trimmingTrailingASCIIPunctuation(segment)
        let validAsEnd = isValidMailtoRecipient(trimmed.unicodeScalars)
        if validAsEnd {
          lastValidEnd = cursor
        }
        let canContinue =
          trimmed.endIndex == segment.endIndex
          ? validAsEnd
          : isValidMailtoRecipient(segment.unicodeScalars)
        guard canContinue else { return lastValidEnd ?? cursor }
        cursor = text.index(after: cursor)
      case .end:
        let trimmed = trimmingTrailingASCIIPunctuation(segment)
        return isValidMailtoRecipient(trimmed.unicodeScalars) ? cursor : (lastValidEnd ?? cursor)
      }
    }
    return lastValidEnd ?? cursor
  }

  static func hasMailtoRecipient(_ body: Substring) -> Bool {
    let scalars = body.unicodeScalars
    let suffixStart = scalars.firstIndex { $0 == "?" || $0 == "#" } ?? scalars.endIndex
    let recipients = scalars[..<suffixStart]
    guard !recipients.isEmpty else { return false }
    return recipients.split(separator: ",", omittingEmptySubsequences: false)
      .allSatisfy(isValidMailtoRecipient)
  }

  private static func scanMailtoSegment(
    in text: String,
    cursor: inout String.Index,
    brackets: inout BracketDepths,
    abortOnInvalid: Bool,
    schemes: Schemes
  ) -> MailtoSegmentStop {
    let segStart = cursor
    var state: MailtoDomainLiteralState = .beforeAt
    while cursor < text.endIndex {
      if let nested = schemeEnd(text, at: cursor, schemes: schemes),
        shouldStopMailto(
          at: nested, cursor: cursor, in: text, state: state, brackets: brackets)
      {
        rewindOpenASCIIBrackets(in: text, from: segStart, cursor: &cursor, brackets: &brackets)
        return .end
      }
      let character = text[cursor]
      switch character {
      case ",": return .comma
      case ";": return .end
      default:
        if let firstScalar = character.unicodeScalars.first,
          firstScalar == "?" || firstScalar == "#"
        {
          return .suffix
        }
      }
      guard brackets.advance(character, nonASCIIBrackets: .none) else {
        return .end
      }
      if !advanceMailtoSegmentState(&state, in: text, at: cursor, segStart: segStart) {
        if abortOnInvalid {
          return .invalid
        }
        state = .invalid
      }
      cursor = text.index(after: cursor)
    }
    return .end
  }

  private static func shouldStopMailto(
    at nested: (body: String.Index, kind: SchemeKind),
    cursor: String.Index,
    in text: String,
    state: MailtoDomainLiteralState,
    brackets: BracketDepths
  ) -> Bool {
    guard nested.kind == .mailto else { return true }
    guard !state.isInDomainLiteral else { return false }
    guard isMailtoDomainContinuation(in: text, at: cursor, state: state) else {
      return true
    }
    return hasStandaloneMailtoBody(in: text, at: nested.body, brackets: brackets)
  }

  private static func isMailtoDomainContinuation(
    in text: String,
    at cursor: String.Index,
    state: MailtoDomainLiteralState
  ) -> Bool {
    guard state == .plainDomain, cursor > text.startIndex else { return false }
    let prevByte = text.utf8[text.utf8.index(before: cursor)]
    if prevByte == 0x40 { return true }
    guard prevByte >= 0x80 else { return false }
    let prevChar = text[text.index(before: cursor)]
    return prevChar.isLetter || prevChar.isNumber
  }

  private static func hasStandaloneMailtoBody(
    in text: String, at body: String.Index, brackets: BracketDepths
  ) -> Bool {
    var cursor = body
    var sawQuery = false
    while cursor < text.endIndex {
      let character = text[cursor]
      guard character.unicodeScalars.count == 1,
        let firstScalar = character.unicodeScalars.first,
        isTrailingPunctuation(firstScalar)
      else {
        break
      }
      if !sawQuery {
        if firstScalar == "," || firstScalar == ";" { return false }
        if firstScalar == "?" { sawQuery = true }
      }
      cursor = text.index(after: cursor)
    }
    guard cursor < text.endIndex else { return false }
    var probe = brackets
    return probe.advance(text[cursor], nonASCIIBrackets: .none)
  }

  private static func rewindOpenASCIIBrackets(
    in text: String,
    from segStart: String.Index,
    cursor: inout String.Index,
    brackets: inout BracketDepths
  ) {
    while cursor > segStart {
      let previous = text.index(before: cursor)
      guard brackets.rewindOpenASCIIBracket(text[previous]) else { break }
      cursor = previous
    }
  }

  private static func scanMailtoSuffixEnd(
    in text: String, from start: String.Index, brackets: BracketDepths
  ) -> String.Index {
    var end = start
    var brackets = brackets
    while end < text.endIndex {
      guard brackets.advance(text[end], nonASCIIBrackets: .none) else { break }
      end = text.index(after: end)
    }
    return end
  }

  private static func trailingPunctuationOnlySuffixEnd(
    in text: String, from start: String.Index, brackets: BracketDepths
  ) -> String.Index? {
    var end = start
    while end < text.endIndex {
      let character = text[end]
      guard character.unicodeScalars.count == 1,
        let firstScalar = character.unicodeScalars.first,
        isTrailingPunctuation(firstScalar)
      else {
        var probe = brackets
        return probe.advance(character, nonASCIIBrackets: .none) ? nil : end
      }
      end = text.index(after: end)
    }
    return end
  }

  private static func advanceMailtoSegmentState(
    _ state: inout MailtoDomainLiteralState,
    in text: String,
    at cursor: String.Index,
    segStart: String.Index
  ) -> Bool {
    guard state != .invalid else { return false }
    let scalars = text.unicodeScalars
    let nextCursor = text.index(after: cursor)
    var scalarIndex = cursor
    while scalarIndex < nextCursor {
      let scalar = scalars[scalarIndex]
      switch scalar {
      case "/", "\\", ",", "?", "#": return false
      default: break
      }
      if state == .trailingPunctuationAfterColon {
        guard isTrailingPunctuation(scalar) else { return false }
        scalarIndex = scalars.index(after: scalarIndex)
        continue
      }
      switch scalar {
      case "@":
        guard state == .beforeAt, scalarIndex > segStart else { return false }
        state = mailtoDomainLiteralState(in: scalars, afterAt: scalars.index(after: scalarIndex))
      case ":":
        switch state {
        case .beforeAt, .invalid: return false
        case .bracketLiteral, .percentLiteral: break
        case .plainDomain, .afterLiteral: state = .trailingPunctuationAfterColon
        case .trailingPunctuationAfterColon: break
        }
      case "]":
        if state == .bracketLiteral { state = .afterLiteral }
      case "%":
        if state == .percentLiteral,
          isPercentEncodedBracket(scalars[scalarIndex...].prefix(3), closing: true)
        {
          state = .afterLiteral
        }
      default: break
      }
      scalarIndex = scalars.index(after: scalarIndex)
    }
    return true
  }

  private static func mailtoDomainLiteralState(
    in scalars: String.UnicodeScalarView, afterAt index: String.UnicodeScalarView.Index
  ) -> MailtoDomainLiteralState {
    guard index < scalars.endIndex else { return .plainDomain }
    if scalars[index] == "[" { return .bracketLiteral }
    if isPercentEncodedBracket(scalars[index...].prefix(3), closing: false) {
      return .percentLiteral
    }
    return .plainDomain
  }

  private static func isValidMailtoRecipient(
    _ recipient: Substring.UnicodeScalarView
  ) -> Bool {
    var atIndex: String.UnicodeScalarView.Index?
    for index in recipient.indices {
      let scalar = recipient[index]
      if scalar == "/" || scalar == "\\" { return false }
      if scalar == "@" {
        guard atIndex == nil else { return false }
        atIndex = index
      } else if atIndex == nil, scalar == ":" {
        return false
      }
    }
    guard let atIndex, atIndex > recipient.startIndex else { return false }
    return isValidMailtoDomain(recipient[recipient.index(after: atIndex)...])
  }

  private static func isValidMailtoDomain(
    _ domain: Substring.UnicodeScalarView
  ) -> Bool {
    guard !domain.isEmpty else { return false }
    if domain.first == "[" {
      guard domain.last == "]" else { return false }
      let inner = domain.dropFirst().dropLast()
      return !inner.isEmpty && !containsLiteralBracket(inner)
    }
    if isPercentEncodedBracket(domain.prefix(3), closing: false) {
      let afterOpen = domain.dropFirst(3)
      guard isPercentEncodedBracket(afterOpen.suffix(3), closing: true) else { return false }
      let inner = afterOpen.dropLast(3)
      return !inner.isEmpty && !containsLiteralBracket(inner)
    }
    var hasNonPunctuation = false
    for scalar in domain {
      if scalar == ":" { return false }
      if !isTrailingPunctuation(scalar), scalar != ")", scalar != "]", scalar != "}" {
        hasNonPunctuation = true
      }
    }
    return hasNonPunctuation
  }

  private static func containsLiteralBracket(
    _ scalars: Substring.UnicodeScalarView
  ) -> Bool {
    var index = scalars.startIndex
    while index < scalars.endIndex {
      let scalar = scalars[index]
      if scalar == "[" || scalar == "]" { return true }
      if scalar == "%", isPercentEncodedBracket(scalars[index...].prefix(3)) { return true }
      index = scalars.index(after: index)
    }
    return false
  }

  private static func isPercentEncodedBracket(
    _ scalars: Substring.UnicodeScalarView, closing: Bool? = nil
  ) -> Bool {
    var iterator = scalars.makeIterator()
    guard iterator.next() == "%", iterator.next() == "5",
      let third = iterator.next(), iterator.next() == nil
    else { return false }
    switch (closing, third) {
    case (false, "B"), (false, "b"), (nil, "B"), (nil, "b"): return true
    case (true, "D"), (true, "d"), (nil, "D"), (nil, "d"): return true
    default: return false
    }
  }
}
