import Foundation

/// 行の中へ差し込む字（→ `SurfaceRows.insertedCharacters`）——文書の行か、行の間に差し込んだ行の途中に描く、その行に無い字。
/// 字は出どころの行の範囲で指し、差し込まれる行の範囲（付き先）の始まりの前に描く。桁は行頭からの UTF-16 の位置。
public struct InsertedCharacters: Equatable, Sendable {
  public typealias Rows = RowRanges<Row, Span>

  /// 差し込まれる行と、字を取る行。1 つの行へ差し込む字は、どれも同じ行から取る。
  public struct Row: RangedRow {
    public var line: Int
    /// 字を取る出どころ（`SurfaceRows.sources` の添字）。
    public var source: Int
    /// 字を取る、出どころの写しの行。
    public var sourceLine: Int

    public init(line: Int, source: Int, sourceLine: Int) {
      self.line = line
      self.source = source
      self.sourceLine = sourceLine
    }
  }

  public struct Span: ColumnSpan {
    /// 付き先——差し込まれる行の中の範囲。編集でずらし、始まりの前に字を描く。
    public var columns: Range<Int>
    /// 字を取る行の中の範囲。空なら何も描かない（隣の差し込みとまとまるときの端になる）。
    public var text: Range<Int>
    /// 見え方（`SurfacePresentation.characterStyles` の番号）。
    public var style: Int

    public init(columns: Range<Int>, text: Range<Int>, style: Int) {
      self.columns = columns
      self.text = text
      self.style = style
    }

    public mutating func extend(through last: Span) {
      columns = columns.lowerBound..<last.columns.upperBound
      text = text.lowerBound..<last.text.upperBound
    }
  }

  /// 文書の行へ差し込む字。
  public var document: Rows
  /// 行の間に差し込んだ行が指す、出どころの行へ差し込む字（`SurfaceRows.sources` の添字ごと。差し込みの無い後ろの出どころは
  /// 省ける）。
  public var sources: [Rows]

  public init(document: Rows = Rows(), sources: [Rows] = []) {
    self.document = document
    self.sources = sources
  }
}

extension InsertedCharacters.Rows {
  /// 対 `pairs` の側 `side` の行を、もう片方の側の行の変わった字を差し込む行として、後ろに足す。消えた字、増えた字の順に並ぶ
  /// ように、新しい側の行には範囲の始まりの前に消えた字を、古い側の行には範囲の終わりに増えた字を差し込む。差し込む字の無い
  /// 範囲も足す（編集で隣の範囲とまとまるときの端になる）。足すのは `side` の行が `lines` に入る対だけで、字を取る行は、出どころ
  /// `source` の、`offset` だけずらした行。
  public mutating func append(
    _ pairs: LinePairs, into side: LinePair.Side, in lines: Range<Int> = 0..<Int.max,
    from source: Int, movedBy offset: Int = 0, style: Int
  ) {
    let isOld = side == .old
    let line = { (pair: LinePair) in isOld ? pair.old : pair.new }
    for entry in pairs.entries[pairs.firstEntry { line($0) >= lines.lowerBound }...] {
      guard line(entry.row) < lines.upperBound else { break }
      append(
        InsertedCharacters.Row(
          line: line(entry.row), source: source,
          sourceLine: (isOld ? entry.row.new : entry.row.old) + offset),
        pairs.spans[entry.spans].lazy.map {
          InsertedCharacters.Span(
            columns: isOld ? $0.old.upperBound..<$0.old.upperBound : $0.new,
            text: isOld ? $0.new : $0.old, style: style)
        })
    }
  }
}

/// 面が打鍵と描画のたびに呼ぶ口（型の決まった関数で包む理由は `SurfaceCharacters` の同じ口と同じ）。差し込まれる行は、`source` が
/// nil なら文書の行、番号ならその出どころの行。
extension InsertedCharacters {
  /// 1 つの行へ差し込む字。
  public struct Line: Equatable, Sendable {
    public let row: Row
    public let spans: ArraySlice<Span>
  }

  public var isEmpty: Bool { document.isEmpty && sources.allSatisfy(\.isEmpty) }

  /// 行 `line` へ差し込む字（無ければ nil）。
  public func inserted(into line: Int, of source: Int?) -> Line? {
    guard let rows = rows(of: source) else { return nil }
    let index = rows.firstEntry(atOrAfter: line)
    guard index < rows.entries.count, rows.entries[index].row.line == line else { return nil }
    return Line(row: rows.entries[index].row, spans: rows.spans[rows.entries[index].spans])
  }

  /// 行の区間 `lines` のうち、差し込む字を持つ行（昇順）。
  public func insertedLines(in lines: Range<Int>, of source: Int?) -> [Int] {
    guard let rows = rows(of: source) else { return [] }
    return rows.entries[rows.firstEntry(atOrAfter: lines.lowerBound)...].lazy
      .map(\.row.line).prefix { $0 < lines.upperBound }.map { $0 }
  }

  /// 面の編集の束（束の前の本文 `text` の座標で、重ならない昇順）で、文書の行への差し込みをずらす。文書が対をずらすのと同じ
  /// 編集でずらす（→ `EditSpan.applying`）ので、対から作り直した差し込みと一致する。差し込みが変われば true。
  public mutating func track(through edits: [TextEdit], in text: TextRope) -> Bool {
    document.track(through: EditSpan.applying(edits, to: text).lazy.map(\.span))
  }

  /// 行 `line` への差し込みを行の中身に収める——付き先を、差し込まれる行の中身の長さ `length` に、字の範囲を、字を取る行の
  /// 中身の長さ `sourceLength` に。変われば true。
  public mutating func fit(
    _ line: Int, of source: Int?, length: Int, sourceLength: Int
  ) -> Bool {
    let fitted = { (span: inout Span) in
      span.columns = span.columns.clamped(to: 0..<length)
      span.text = span.text.clamped(to: 0..<sourceLength)
    }
    guard let source else { return document.updateSpans(of: line, fitted) }
    return sources[source].updateSpans(of: line, fitted)
  }

  private func rows(of source: Int?) -> Rows? {
    guard let source else { return document }
    return sources.indices.contains(source) ? sources[source] : nil
  }
}

/// 2 つの差し込みの違い。
extension InsertedCharacters {
  /// 差し込む字の違う行（どれも昇順）。
  public struct Changes: Equatable, Sendable {
    public var document: [Int]
    /// 出どころの添字ごとの、出どころの行。
    public var sources: [[Int]]

    public var isEmpty: Bool { document.isEmpty && sources.allSatisfy(\.isEmpty) }
  }

  /// 前の差し込み `old` と違う行——片方にしか無い行と、差し込みの中身の違う行と、`renewed` の出どころ（前と別のものに替わった
  /// 出どころの添字）から字を取る行。`renewed` の出どころの行は、差し込みを持つものを全部含める。
  public func changes(from old: InsertedCharacters, renewed: IndexSet = []) -> Changes {
    let isStale = { (row: Row) in !renewed.isEmpty && renewed.contains(row.source) }
    return Changes(
      document: document.changedLines(from: old.document, isStale: isStale),
      sources: (0..<max(sources.count, old.sources.count)).map { index in
        let isRenewed = renewed.contains(index)
        return (rows(of: index) ?? Rows()).changedLines(from: old.rows(of: index) ?? Rows()) {
          isRenewed || isStale($0)
        }
      })
  }
}
