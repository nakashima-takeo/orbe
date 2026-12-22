import OrbeEditorCore

/// 行の段 1 つの区間——始まりと、次の段の始まり（最後の段なら nil）。折り返さない行は、行全体の 1 段。
struct SegmentRange: Equatable {
  var start: ShownOffset
  var end: ShownOffset?

  /// 折り返し `wrap`（1 段の行なら nil）の行の段 `segment`。
  init(_ segment: Int, of wrap: WrappedLine?) {
    start = wrap?.start(of: segment) ?? 0
    end = wrap.flatMap { segment + 1 < $0.segments ? $0.start(of: segment + 1) : nil }
  }

  static let whole = SegmentRange(0, of: nil)

  /// 描く位置 `offset`（付き `upstream`）のキャレットをこの段に描くか——段の境の位置は、付きなら上の段の終わり、そうでなければ
  /// 下の段の頭。
  func holds(_ offset: ShownOffset, upstream: Bool) -> Bool {
    guard offset >= start, !(offset == start && start > 0 && upstream) else { return false }
    return end.map { offset < $0 || (offset == $0 && upstream) } ?? true
  }

  /// 描く単位の列 `shown` の中の、段の区間。
  func units(in shown: LineShaper.Displayed) -> Range<ShownOffset> { start..<(end ?? shown.end) }
}

/// 1 行の、文書の列と描く位置の対応。
struct ShownMap: Hashable {
  static let identity = ShownMap()

  /// 列 `column` の描く位置。
  func shown(ofColumn column: Int, upstream: Bool = false) -> ShownOffset { ShownOffset(column) }

  /// 描く位置 `offset` より前にある本文の字の数。
  func column(at offset: ShownOffset) -> Int { offset.index }

  /// 列の区間 `columns` の字のうち、段 `segment` に描く字の区間（位置は段の頭から）。
  func shown(ofColumns columns: Range<Int>, in segment: SegmentRange) -> [Range<ShownOffset>] {
    let lower = max(shown(ofColumn: columns.lowerBound), segment.start)
    let upper = shown(ofColumn: columns.upperBound, upstream: true)
    let end = segment.end.map { min(upper, $0) } ?? upper
    guard lower < end else { return [] }
    return [lower.relative(to: segment.start)..<end.relative(to: segment.start)]
  }

  /// 描く位置 `offset` に、段 `segment` の中で立つキャレットの列と付き。
  func caret(at offset: ShownOffset, in segment: SegmentRange) -> (column: Int, upstream: Bool) {
    (column(at: offset), offset == segment.end)
  }
}
