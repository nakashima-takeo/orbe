import OrbeEditorCore

/// 行の段 1 つに掛かる字の範囲——行の範囲の列と、段の始まり（行頭からの描く単位）。
struct SegmentCharacters {
  let spans: ArraySlice<SurfaceCharacters.Span>
  let base: Int

  /// 段の中の位置 `offset` と見え方が同じ字の続き——見え方の番号（範囲の外なら nil）と、段の中の区間。
  func run(at offset: Int) -> (style: Int?, range: Range<Int>) {
    let column = base + offset
    let index = first(endingAfter: column)
    let start = index > spans.startIndex ? spans[index - 1].columns.upperBound : 0
    guard index < spans.endIndex else { return (nil, (start - base)..<Int.max) }
    let span = spans[index]
    guard span.columns.lowerBound <= column else {
      return (nil, (start - base)..<(span.columns.lowerBound - base))
    }
    return (span.style, (span.columns.lowerBound - base)..<(span.columns.upperBound - base))
  }

  /// 段の中の区間 `window` に掛かる範囲。
  func slice(_ window: ClosedRange<Int>) -> ArraySlice<SurfaceCharacters.Span> {
    let low = first(endingAfter: base + window.lowerBound)
    var end = low
    while end < spans.endIndex, spans[end].columns.lowerBound <= base + window.upperBound {
      end += 1
    }
    return spans[low..<end]
  }

  /// 終わりが桁 `column` より後ろの最初の範囲の添字（二分探索。長い行は範囲を数千持つ）。
  private func first(endingAfter column: Int) -> Int {
    var (low, high) = (spans.startIndex, spans.endIndex)
    while low < high {
      let middle = (low + high) / 2
      if spans[middle].columns.upperBound <= column { low = middle + 1 } else { high = middle }
    }
    return low
  }
}

/// 字の範囲の地を描く。x は字を描いた行の組版から引き、長い行は横に見えている字の区間（`window`）に掛かる範囲だけを描く。
extension FrameBuilder {
  func drawCharacterGrounds(
    _ characters: SegmentCharacters, _ line: LaidOutLine, rowTop: Double,
    window: ClosedRange<Int>?, _ c: Context
  ) {
    guard let window, let carets = line.carets else { return }
    let base = characters.base
    for span in characters.slice(window) {
      Self.fill(
        span.columns.lowerBound - base..<span.columns.upperBound - base, in: (carets, rowTop),
        c.palette.characterStyles[span.style].background, to: &characterShapes, c)
    }
  }

  /// 段（位置と x の対応と、上端の y）の中の区間 `range` の字の幅だけ、段の高さいっぱいに塗る図形を `shapes` に足す。
  static func fill(
    _ range: Range<Int>, in segment: (carets: CaretMap, top: Double), _ color: FrameColor,
    to shapes: inout [ShapeInstance], _ c: Context
  ) {
    let g = c.g
    for extent in segment.carets.segments(from: range.lowerBound, to: range.upperBound) {
      let left = (c.originX + Double(extent.lowerBound) * g.scale).rounded()
      let right = (c.originX + Double(extent.upperBound) * g.scale).rounded()
      guard right > left else { continue }
      shapes.append(
        ShapeInstance(
          rect: SIMD4(
            Float(left), Float(segment.top), Float(right - left), Float(g.lineHeight.rounded())),
          color: color.packed, radius: 0, kind: 0))
    }
  }
}
