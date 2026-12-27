import Foundation

extension LinkDetector {
  enum NonASCIIBracketMode {
    case none
    case host
    case path
  }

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
      nonASCIIBrackets mode: NonASCIIBracketMode
    ) -> Bool {
      var scalars = character.unicodeScalars.makeIterator()
      guard let scalar = scalars.next(), scalars.next() == nil else {
        return !character.isWhitespace
      }
      if scalar.value < 0x80 {
        return advanceASCII(scalar.value)
      }
      return advanceNonASCII(scalar, mode: mode)
    }

    mutating func rewindOpenASCIIBracket(_ character: Character) -> Bool {
      var scalars = character.unicodeScalars.makeIterator()
      guard let scalar = scalars.next(), scalars.next() == nil else {
        return false
      }
      switch scalar.value {
      case 0x28 where paren > 0:
        paren -= 1
        return true
      case 0x5B where square > 0:
        square -= 1
        return true
      case 0x7B where curly > 0:
        curly -= 1
        return true
      default:
        return false
      }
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
      mode: NonASCIIBracketMode
    ) -> Bool {
      if scalar.properties.isWhitespace || Self.nonASCIIQuoteTerminators.contains(scalar) {
        return false
      }
      if Self.nonASCIIPunctuation.contains(scalar) {
        return allowsNonASCIIPunctuation(scalar, mode: mode)
      }
      if let closer = Self.nonASCIIBracketOpeners[scalar] {
        guard mode != .none else { return false }
        if nonASCII == nil {
          nonASCII = [closer: 1]
        } else {
          nonASCII?[closer, default: 0] += 1
        }
        openNonASCII += 1
        return true
      }
      if Self.nonASCIIBracketClosers.contains(scalar) {
        guard mode != .none, let count = nonASCII?[scalar], count > 0 else { return false }
        nonASCII?[scalar] = count - 1
        openNonASCII -= 1
        return true
      }
      return true
    }

    private func allowsNonASCIIPunctuation(
      _ scalar: Unicode.Scalar,
      mode: NonASCIIBracketMode
    ) -> Bool {
      guard hasOpenBracket else { return false }
      switch mode {
      case .none: return false
      case .host: return scalar != "：" && scalar != "？"
      case .path: return true
      }
    }
  }
}
