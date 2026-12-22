import AppKit

/// 字の範囲の見え方——範囲の地と、範囲の中の字の色と、字に重ねる取り消し線。色は名前つき（dynamic）の NSColor を渡し、外観は面が描くときに解く。
public struct CharacterStyle: Equatable {
  /// 範囲の地（範囲の字の幅だけ、段の高さいっぱい）。
  public var background: NSColor
  /// 範囲の中で、構文の色の代わりに使う役割の字の色。
  public var roleColors: [SyntaxRole: NSColor]
  /// 範囲の字の上に引く取り消し線の色（nil は引かない）。太さは面の様式が持つ。
  public var strikethrough: NSColor?

  public init(
    background: NSColor, roleColors: [SyntaxRole: NSColor] = [:], strikethrough: NSColor? = nil
  ) {
    self.background = background
    self.roleColors = roleColors
    self.strikethrough = strikethrough
  }
}

/// 行の中の、見え方を替える字の範囲（→ `SurfaceRows.characters`）。桁は行頭からの UTF-16 の位置で、行の長さを超える分は
/// 描かない。
public struct SurfaceCharacters: Equatable, Sendable {
  public typealias Rows = RowRanges<Row, Span>

  public struct Row: RangedRow {
    public var line: Int

    public init(line: Int) {
      self.line = line
    }
  }

  public struct Span: ColumnSpan {
    public var columns: Range<Int>
    /// 見え方（`SurfacePresentation.characterStyles` の番号）。
    public var style: Int

    public init(columns: Range<Int>, style: Int) {
      self.columns = columns
      self.style = style
    }

    public mutating func extend(through last: Span) {
      columns = columns.lowerBound..<last.columns.upperBound
    }
  }

  /// 文書の行の範囲。
  public var document: Rows
  /// 差し込んだ行が指す出どころの行の範囲（`SurfaceRows.sources` の添字ごと。範囲の無い後ろの出どころは省ける）。
  public var sources: [Rows]

  public init(document: Rows = Rows(), sources: [Rows] = []) {
    self.document = document
    self.sources = sources
  }
}

extension SurfaceCharacters.Rows {
  /// 対 `pairs` の側 `side` の変わった字を、見え方 `style` の範囲として後ろに足す。足すのは行が `lines` に入る対だけで、行は
  /// `offset` だけずらす。
  public mutating func append(
    _ pairs: LinePairs, _ side: LinePair.Side, in lines: Range<Int> = 0..<Int.max,
    movedBy offset: Int = 0, style: Int
  ) {
    let isOld = side == .old
    let line = { (pair: LinePair) in isOld ? pair.old : pair.new }
    for entry in pairs.entries[pairs.firstEntry { line($0) >= lines.lowerBound }...] {
      guard line(entry.row) < lines.upperBound else { break }
      append(
        SurfaceCharacters.Row(line: line(entry.row) + offset),
        pairs.spans[entry.spans].lazy.map {
          SurfaceCharacters.Span(columns: isOld ? $0.old : $0.new, style: style)
        })
    }
  }
}

/// 面が打鍵と描画のたびに呼ぶ口。`RowRanges` の操作は型の決まった関数でここに包む——モジュールの境を越えて呼ぶと、特殊化
/// されない。
extension SurfaceCharacters {
  /// 文書の行 `line` の範囲。
  public func spans(ofLine line: Int) -> ArraySlice<Span> { document.spans(of: line) }

  /// 出どころ `source` の行 `line` の範囲。
  public func spans(ofSource source: Int, line: Int) -> ArraySlice<Span> {
    sources.indices.contains(source) ? sources[source].spans(of: line) : []
  }

  /// 面の編集の束（束の前の本文 `text` の座標で、重ならない昇順）で、文書の行の範囲をずらす。文書が対をずらすのと同じ編集で
  /// ずらす（→ `EditSpan.applying`）ので、対から作り直した範囲と一致する。
  public mutating func track(through edits: [TextEdit], in text: TextRope) {
    document.track(through: EditSpan.applying(edits, to: text).lazy.map(\.span))
  }
}
