import Foundation

public enum MinimapLine {
  public static let glyphCount = 96
  public static let gutter = 8

  @inlinable public static func forEachCell(
    _ units: some Collection<UInt16>, tabSize: Int, columns: Int,
    _ body: (_ column: Int, _ glyph: Int, _ index: Int) -> Void
  ) {
    var column = 0
    var tabsDelta = 0
    var index = 0
    for unit in units {
      guard column < columns else { break }
      switch unit {
      case 0x09:
        let spaces = tabSize - (index + tabsDelta) % tabSize
        tabsDelta += spaces - 1
        column += spaces
      case 0x20:
        column += 1
      default:
        let glyph = glyph(of: unit)
        for _ in 0..<(CharacterWidth.isFullWidth(UInt32(unit)) ? 2 : 1) {
          guard column < columns else { break }
          body(column, glyph, index)
          column += 1
        }
      }
      index += 1
    }
  }

  @inlinable public static func decorationWidth(of unit: UInt16, tabSize: Int) -> Int {
    unit == 0x09 ? tabSize : CharacterWidth.isFullWidth(UInt32(unit)) ? 2 : 1
  }

  public static func columns(canvasWidth: Int, scale: Int) -> Int {
    guard scale > 0, canvasWidth >= gutter + scale else { return 0 }
    return (canvasWidth - scale - gutter) / scale + 1
  }

  @inlinable public static func glyph(of unit: UInt16) -> Int {
    let code = Int(unit) - 32
    return code >= 0 && code < glyphCount ? code : (code + glyphCount) % glyphCount
  }

}
