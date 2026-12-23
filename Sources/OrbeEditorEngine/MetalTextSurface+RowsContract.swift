import OrbeEditorCore

/// 並びの契約（→ `SurfaceRows`）の検査。
extension MetalTextSurface {
  /// 並び `rows` の契約を検査し、絵の差し込みの一覧を返す。差し込みの境・差し込んだ行が指す行・飾り帯の番号・絵の差し込みの
  /// 重なりは、差し込みの列を 1 度なめて確かめる。`lineCount` は置く時点の文書の写しの行数、`sourceLines` は出どころの写しの
  /// 行数、`rowBands` は表示の構成の飾り帯の数。
  static func zones(
    validating rows: SurfaceRows, lineCount: Int, sourceLines: [Int], rowBands: Int
  ) throws(RowsViolation) -> [SurfaceZone] {
    guard spansAreValid(rows.spans, lineCount: lineCount) else { throw .spans }
    guard foldsAreValid(rows.folds, lineCount: lineCount) else { throw .folds }
    var zones: [SurfaceZone] = []
    var zoneIDs = Set<ObjectIdentifier>()
    var previous = Int.min
    for insertion in rows.insertions {
      guard previous <= insertion.line, (0...lineCount).contains(insertion.line) else {
        throw .boundaries
      }
      previous = insertion.line
      switch insertion.content {
      case .lines(let lines):
        for inserted in lines {
          guard let line = inserted.line else { continue }
          guard sourceLines.indices.contains(inserted.source),
            (0..<sourceLines[inserted.source]).contains(line)
          else { throw .insertedLines }
        }
      case .zone(let zone):
        guard zoneIDs.insert(ObjectIdentifier(zone)).inserted else { throw .repeatedZone }
        zones.append(zone)
      case .rowBand(let index):
        guard (0..<rowBands).contains(index) else { throw .rowBands }
      case .gap:
        break
      }
    }
    return zones
  }

  /// 区間の始まりが重複なく昇順に並び、どれも 0..<`lineCount` に収まる。
  private static func spansAreValid(_ spans: [LineSpan], lineCount: Int) -> Bool {
    var previous = Int.min
    for span in spans {
      guard previous < span.line, (0..<lineCount).contains(span.line) else { return false }
      previous = span.line
    }
    return true
  }

  /// 畳みがどれも空でなく、重ならずに昇順に並び、0..<`lineCount` に収まる。
  private static func foldsAreValid(_ folds: [Range<Int>], lineCount: Int) -> Bool {
    var previous = 0
    for fold in folds {
      guard !fold.isEmpty, fold.lowerBound >= previous, fold.upperBound <= lineCount else {
        return false
      }
      previous = fold.upperBound
    }
    return true
  }
}

/// 並びの契約に背くところ（→ `MetalTextSurface.zones(validating:lineCount:sourceLines:rowBands:)`・
/// 字の範囲と、行の中へ差し込む字の `MetalTextSurface.validate`）。
enum RowsViolation: Error, Equatable {
  case boundaries
  case spans
  case folds
  case insertedLines
  case rowBands
  case repeatedZone
  case characterRows
  case characterColumns
  case characterStyles
  case insertedCharacterRows
  case insertedCharacterSources
  case insertedCharacterColumns
  case insertedCharacterStyles

  var message: String {
    switch self {
    case .boundaries: "差し込みの境は昇順で、置く時点の文書の写しの行の範囲（0...行数）に収める"
    case .spans: "区間の始まりは重ならない昇順で、置く時点の文書の写しの行の範囲（0..<行数）に収める"
    case .folds: "畳みは空でなく、重ならない昇順で、置く時点の文書の写しの行の範囲（0..<行数）に収める"
    case .insertedLines: "差し込んだ行が指す行は、出どころの写しの行の範囲（0..<行数）に収める"
    case .rowBands: "飾り帯の番号は表示の構成の rowBands の範囲に収める"
    case .repeatedZone: "同じ絵の差し込みは並びに 1 度だけ置く"
    case .characterRows: "字の範囲の行は重ならない昇順で、文書か出どころの写しの行の範囲（0..<行数）に収める"
    case .characterColumns: "行の中の字の範囲は交わらない昇順に並べる"
    case .characterStyles: "字の範囲の見え方の番号は表示の構成の characterStyles の範囲に収める"
    case .insertedCharacterRows: "行の中へ差し込む字の行は重ならない昇順で、文書か出どころの写しの行の範囲（0..<行数）に収める"
    case .insertedCharacterSources: "行の中へ差し込む字を取る行は、出どころの写しの行の範囲（0..<行数）に収める"
    case .insertedCharacterColumns: "行の中の付き先は交わらず始まりの重ならない昇順に、字を取る範囲は交わらない昇順に並べる"
    case .insertedCharacterStyles: "行の中へ差し込む字の見え方の番号は表示の構成の characterStyles の範囲に収める"
    }
  }
}
