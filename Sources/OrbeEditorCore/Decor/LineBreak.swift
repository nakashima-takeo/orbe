import Foundation

public enum LineBreak: Equatable, Sendable {
  case lf, crlf

  public var string: String { self == .lf ? "\n" : "\r\n" }

  public static func detect(in units: some Sequence<UInt16>) -> LineBreak {
    var crlf = 0
    var lf = 0
    var previous: UInt16 = 0
    for unit in units {
      if unit == 0x0A {
        if previous == 0x0D { crlf += 1 } else { lf += 1 }
      }
      previous = unit
    }
    return crlf > lf ? .crlf : .lf
  }

  public func normalize(_ string: String) -> String {
    guard string.utf16.contains(where: { $0 == 0x0A || $0 == 0x0D }) else { return string }
    var result = String.UnicodeScalarView()
    var scalars = string.unicodeScalars.makeIterator()
    var pending = scalars.next()
    while let scalar = pending {
      pending = scalars.next()
      switch scalar {
      case "\r":
        if pending == "\n" { pending = scalars.next() }
        result.append(contentsOf: self.string.unicodeScalars)
      case "\n":
        result.append(contentsOf: self.string.unicodeScalars)
      default:
        result.append(scalar)
      }
    }
    return String(result)
  }
}
