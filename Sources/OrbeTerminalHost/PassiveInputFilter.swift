import OrbeTerminalCore

struct CellSize: Equatable, Sendable {
  var width: UInt32
  var height: UInt32

  init(_ size: TerminalSize) {
    width = size.cellWidth
    height = size.cellHeight
  }
}

// 操作中でない側の描画の部品は、利用者が打たなくても、フォーカスや色の報告を書く。
// 画面のスクロールとマウスの報告だけでできた入力を通し、ほかは 1 通を丸ごと捨てる。
struct PassiveInputFilter {
  private static let escape: UInt8 = 0x1B
  private static let digits = UInt8(ascii: "0")...UInt8(ascii: "9")
  private static let digitLimit = 9
  private static let cellLimit: UInt32 = 4096

  let cell: CellSize?
  let terminalCell: CellSize
  let usesUTF8Mouse: Bool
  let usesPixelMouse: Bool
  let scrollsWithArrows: Bool

  func passing(_ input: [UInt8]) -> [UInt8]? {
    var rest = input[...]
    var passed: [UInt8] = []
    passed.reserveCapacity(input.count)
    while !rest.isEmpty {
      guard let sequence = takeSequence(from: &rest) else { return nil }
      passed += sequence
    }
    return passed
  }

  private func takeSequence(from rest: inout ArraySlice<UInt8>) -> ArraySlice<UInt8>? {
    let input = rest
    guard rest.popFirst() == Self.escape, let introducer = rest.popFirst() else { return nil }
    let isTaken: Bool
    switch (introducer, rest.first) {
    case (UInt8(ascii: "["), UInt8(ascii: "A")), (UInt8(ascii: "["), UInt8(ascii: "B")),
      (UInt8(ascii: "O"), UInt8(ascii: "A")), (UInt8(ascii: "O"), UInt8(ascii: "B")):
      rest.removeFirst()
      isTaken = scrollsWithArrows
    case (UInt8(ascii: "["), UInt8(ascii: "M")):
      rest.removeFirst()
      isTaken = (0..<3).allSatisfy { _ in takeMouseCharacter(from: &rest) }
    case (UInt8(ascii: "["), UInt8(ascii: "<")):
      rest.removeFirst()
      guard let report = takeSGRMouse(from: &rest) else { return nil }
      if usesPixelMouse { return converted(report) }
      isTaken = true
    case (UInt8(ascii: "["), _): isTaken = takeURXVTMouse(from: &rest)
    default: isTaken = false
    }
    return isTaken ? input[..<rest.startIndex] : nil
  }

  private func takeMouseCharacter(from rest: inout ArraySlice<UInt8>) -> Bool {
    guard let first = rest.popFirst(), first >= 32 else { return false }
    guard usesUTF8Mouse, first >= 0x80 else { return true }
    // 取り得る値は 2047 までなので、2 バイトで足りる。0xC0 と 0xC1 は、正しい UTF-8 に現れない。
    guard (0xC2...0xDF).contains(first), let second = rest.popFirst() else { return false }
    return (0x80...0xBF).contains(second)
  }

  private struct SGRMouse {
    let button: Int
    let x: Int
    let y: Int
    let action: UInt8
  }

  private func takeSGRMouse(from rest: inout ArraySlice<UInt8>) -> SGRMouse? {
    guard let button = takeNumber(from: &rest), takeSeparator(from: &rest),
      let x = takeNumber(from: &rest, allowsNegative: true), takeSeparator(from: &rest),
      let y = takeNumber(from: &rest, allowsNegative: true), let action = rest.popFirst(),
      action == UInt8(ascii: "M") || action == UInt8(ascii: "m")
    else { return nil }
    return SGRMouse(button: button, x: x, y: y, action: action)
  }

  private func takeURXVTMouse(from rest: inout ArraySlice<UInt8>) -> Bool {
    takeNumber(from: &rest) != nil && takeSeparator(from: &rest)
      && takeNumber(from: &rest) != nil && takeSeparator(from: &rest)
      && takeNumber(from: &rest) != nil && rest.popFirst() == UInt8(ascii: "M")
  }

  private func takeSeparator(from rest: inout ArraySlice<UInt8>) -> Bool {
    rest.popFirst() == UInt8(ascii: ";")
  }

  private func takeNumber(
    from rest: inout ArraySlice<UInt8>, allowsNegative: Bool = false
  ) -> Int? {
    let isNegative = allowsNegative && rest.first == UInt8(ascii: "-")
    if isNegative { rest.removeFirst() }
    let digits = rest.prefix { Self.digits.contains($0) }
    guard (1...Self.digitLimit).contains(digits.count) else { return nil }
    rest = rest.dropFirst(digits.count)
    let value = digits.reduce(0) { $0 * 10 + Int($1 - Self.digits.lowerBound) }
    return isNegative ? -value : value
  }

  private func converted(_ report: SGRMouse) -> ArraySlice<UInt8>? {
    guard let cell, let x = Self.converted(report.x, from: cell.width, to: terminalCell.width),
      let y = Self.converted(report.y, from: cell.height, to: terminalCell.height)
    else { return nil }
    return ArraySlice("\u{1B}[<\(report.button);\(x);\(y)".utf8) + [report.action]
  }

  // 切り捨てると、セルの端の画素も、同じセルの中に収まる。
  private static func converted(
    _ coordinate: Int, from source: UInt32, to target: UInt32
  ) -> Int32? {
    let sizes = 1...cellLimit
    guard sizes.contains(source), sizes.contains(target) else { return nil }
    let (quotient, remainder) = (coordinate * Int(target)).quotientAndRemainder(
      dividingBy: Int(source))
    return Int32(exactly: remainder < 0 ? quotient - 1 : quotient)
  }
}
