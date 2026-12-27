import Foundation

extension LinkDetector {
  struct BracketDepths {
    private static let nonASCIIPunctuation = Set<Unicode.Scalar>("、。，．！？：；｡､".unicodeScalars)
    private static let nonASCIIQuoteTerminators = Set<Unicode.Scalar>(
      "＂＇＜＞｀“”‘’〝〞〟".unicodeScalars)

    private static let nonASCIIBracketOpeners: [Unicode.Scalar: Unicode.Scalar] = [
      "（": "）", "「": "」", "『": "』", "【": "】", "〔": "〕", "〈": "〉",
      "《": "》", "［": "］", "｛": "｝", "｟": "｠", "｢": "｣",
    ]

    private static let nonASCIIBracketClosers = Set<Unicode.Scalar>(nonASCIIBracketOpeners.values)

    private var paren = 0
    private var square = 0
    private var curly = 0
    private var openNonASCII = 0
    private var nonASCII: [Unicode.Scalar: Int]?

    private var hasOpenBracket: Bool {
      paren > 0 || square > 0 || curly > 0 || openNonASCII > 0
    }

    mutating func advance(
      _ character: Character,
      allowsNonASCIIBrackets: Bool,
      allowsNonASCIIPunctuationInBrackets: Bool
    ) -> Bool {
      var scalars = character.unicodeScalars.makeIterator()
      guard let scalar = scalars.next(), scalars.next() == nil else {
        return !character.isWhitespace
      }
      if scalar.value < 0x80 {
        return advanceASCII(scalar.value)
      }
      return advanceNonASCII(
        scalar,
        allowsBrackets: allowsNonASCIIBrackets,
        allowsPunctuationInBrackets: allowsNonASCIIPunctuationInBrackets)
    }

    private mutating func advanceASCII(_ value: UInt32) -> Bool {
      switch value {
      case 0x09...0x0D, 0x20, 0x22, 0x3C, 0x3E, 0x60: return false
      case 0x28: paren += 1
      case 0x29:
        guard paren > 0 else { return false }
        paren -= 1
      case 0x5B: square += 1
      case 0x5D:
        guard square > 0 else { return false }
        square -= 1
      case 0x7B: curly += 1
      case 0x7D:
        guard curly > 0 else { return false }
        curly -= 1
      default: break
      }
      return true
    }

    private mutating func advanceNonASCII(
      _ scalar: Unicode.Scalar,
      allowsBrackets: Bool,
      allowsPunctuationInBrackets: Bool
    ) -> Bool {
      if scalar.properties.isWhitespace || Self.nonASCIIQuoteTerminators.contains(scalar) {
        return false
      }
      if Self.nonASCIIPunctuation.contains(scalar) {
        return allowsPunctuationInBrackets && hasOpenBracket
      }
      if let closer = Self.nonASCIIBracketOpeners[scalar] {
        guard allowsBrackets else { return false }
        if nonASCII == nil {
          nonASCII = [closer: 1]
        } else {
          nonASCII?[closer, default: 0] += 1
        }
        openNonASCII += 1
        return true
      }
      if Self.nonASCIIBracketClosers.contains(scalar) {
        guard allowsBrackets, let count = nonASCII?[scalar], count > 0 else { return false }
        nonASCII?[scalar] = count - 1
        openNonASCII -= 1
        return true
      }
      return true
    }
  }
}
