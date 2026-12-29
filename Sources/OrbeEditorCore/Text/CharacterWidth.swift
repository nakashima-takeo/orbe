public enum CharacterWidth {
  @inlinable public static func isFullWidth(_ codePoint: UInt32) -> Bool {
    (0x2E80...0xD7AF).contains(codePoint) || (0xF900...0xFAFF).contains(codePoint)
      || (0xFF01...0xFF5E).contains(codePoint) || (0xFFE0...0xFFE6).contains(codePoint)
  }

  public static func isEmoji(_ codePoint: UInt32) -> Bool {
    (0x1F1E6...0x1F1FF).contains(codePoint) || codePoint == 8986 || codePoint == 8987
      || codePoint == 9200 || codePoint == 9203 || (9728...10175).contains(codePoint)
      || codePoint == 11088 || codePoint == 11093 || (127744...128591).contains(codePoint)
      || (128640...128764).contains(codePoint) || (128992...129008).contains(codePoint)
      || (129280...129535).contains(codePoint) || (129648...129782).contains(codePoint)
  }

  public static func columns(_ codePoint: UInt32) -> Int {
    isFullWidth(codePoint) || isEmoji(codePoint) ? 2 : 1
  }
}
