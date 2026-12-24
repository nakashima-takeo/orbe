import Foundation
import OrbeEditorCore

extension RowLayout {
  /// 塊 1 つ——境（文書の行 `line` の前）・中身・高さ（pt。絵の差し込みと空きの高さ。差し込んだ行の列の高さは、並びが
  /// 行の高さの合計から出すので渡さない）。
  struct Block {
    var line: Int
    var content: Content
    var height: Double = 0
  }

  /// 折り返しの状態——何に対して計算したか（折り返しの幅とタブの刻み（pt）と本文の写しの版）と、文書の行ごとの折り返しと、
  /// 差し込んだ行ごとの折り返し（塊をまたいで上から数えた番号で引く。何も指さない差し込んだ行は 1 段）。何に対して計算
  /// したかは、この値だけが持つ。本文と差し込んだ行の片方だけが折り返す並びは無い。
  struct Wrapping: Sendable {
    let width: Double
    let tabWidth: Double
    var version: Int
    var lines: LineWraps
    var inserted: LineWraps
  }
}

/// 行 ↔ y——文書の行と塊の上端と高さ（→ `RowLayout`）。どの式も畳んだ行を高さ 0 とし、帯を数えて答える。
extension RowLayout {
  /// 境が `line` 以下の塊の数（文書の行 `line` より上にある塊の数）。
  func blocks(above line: Int) -> Int { Self.count(boundaries, atOrBelow: line) }

  /// 文書の行 `line` より上の行の高さの合計（行高を 1 とする。折り返しも畳みも無ければ行の数）。
  func height(before line: Int) -> Int {
    let base = unfoldedHeight(before: line)
    return hasFolds ? base - foldedHeight(before: line) : base
  }

  /// 文書の行 `line` の高さ（行高を 1 とする。段の数以上。畳んだ行は 0）。
  func height(ofLine line: Int) -> Int {
    if hasFolds, fold(containing: line) != nil { return 0 }
    return wrapping?.lines.height(ofLine: line) ?? 1
  }

  /// 畳みを数えない、文書の行 `line` より上の行の高さの合計。
  func unfoldedHeight(before line: Int) -> Int { wrapping?.lines.height(before: line) ?? line }

  /// 文書の行 `line` の段の数。
  func segments(ofLine line: Int) -> Int { wrapping?.lines.segments(ofLine: line) ?? 1 }

  /// 文書の行 `line` の上端から `segment` 段下の所の字を引く段（行の段の数で止める）。
  func clampedTextSegment(_ segment: Int, line: Int) -> Int {
    min(max(0, segment), segments(ofLine: line) - 1)
  }

  /// 文書の行 `line` の折り返し（1 段の行なら nil）。
  func wrap(ofLine line: Int) -> WrappedLine? { wrapping?.lines.wrap(ofLine: line) }

  /// 文書の行 `line` の上端。
  func y(ofLine line: Int, scale: Double = 1) -> Double {
    Double(height(before: line)) * (lineHeight * scale)
      + (prefix[blocks(above: line)] + bandSpace(beforeLine: line)) * scale
  }

  /// 文書の行 `line` の上端から `segment` 段下の所の上端（畳んだ行は、段に依らず行の上端）。
  func y(ofSegment segment: Int, line: Int, scale: Double = 1) -> Double {
    let segment = hasFolds && fold(containing: line) != nil ? 0 : segment
    return y(ofLine: line, scale: scale) + Double(segment) * (lineHeight * scale)
  }

  /// 塊 `index` の上端。
  func top(ofBlock index: Int, scale: Double = 1) -> Double {
    let boundary = boundaries[index]
    return Double(height(before: boundary)) * (lineHeight * scale)
      + (prefix[index] + bandSpace(beforeBoundary: boundary)) * scale
  }

  /// 文書の行 `line` の上端（表示の単位——行高を 1 とする縦の位置）。
  func unit(ofLine line: Int) -> Double {
    Double(height(before: line))
      + (prefix[blocks(above: line)] + bandSpace(beforeLine: line)) / lineHeight
  }

  /// 塊 `index` の上端（表示の単位）。
  func unit(ofBlock index: Int) -> Double {
    let boundary = boundaries[index]
    return Double(height(before: boundary))
      + (prefix[index] + bandSpace(beforeBoundary: boundary)) / lineHeight
  }
}
