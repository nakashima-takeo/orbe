import Foundation
import OrbeEditorCore

/// 面の縦の並び——文書の行と、行の境ごとの差し込みの塊（差し込んだ行の列か、絵の差し込みか、相手と同じ高さの空き）と、
/// 折り返す面の折り返しの状態（→ `Wrapping`）。行 ↔ y の式はここにだけあり、描画・スクロールの範囲・面のスクロール
/// 操作・当たり・IME の矩形・ドラッグ・俯瞰がどれもこれを呼ぶ。
///
/// 文書の行と差し込んだ行（項目）は 1 つ以上の段からなり（折り返さない行と、何も指さない差し込んだ行は 1 段）、段の高さは
/// 行高。項目の高さは、行高を 1 として、段の数以上の整数（→ `LineWraps`）。縦の位置は高さで、字は段で引く——
/// 文書の行 `r` の上端は `（r より上の行の高さの合計）× 行高 + （r より上の塊の高さの合計）`。差し込んだ行の列の塊の
/// 高さは、その行の高さの合計 × 行高。塊は境の昇順に並び、高さの累積を持つので、行 ↔ y は塊の数の対数（と折り返しの木の
/// 深さ）で引ける。差し込みも折り返しも無ければどの式も `行 × 行高` と同じ浮動小数の計算になり、折り返さない面の
/// 差し込んだ行の列の塊は `行の数 × 行高`（折り返さない面の位置と画素は変わらない）。
///
/// 文書の行の区間の見え方（行の型と、2 列の面の左の列の「もう一方の番号」）と畳み（→ `RowLayout+Folds`）も並びと一緒に持ち、
/// 差し込みの境と同じ規則で面自身の編集に追従させる。畳んだ行は高さ 0 で、空でない畳みは帯の高さ（`bandHeight`。帯を
/// 出さない面は 0）を占める。行 ↔ y の式はどれも畳んだ行を高さ 0 とし、帯を数えて答える。
///
/// 値は main だけが作り変え（置く・面自身の編集でずらす・絵の差し込みを測り直す・相手と同じ高さの空きを揃える）、描く
/// 材料と一緒に描画スレッドへ渡す。描画スレッドは引き取った材料の版の並びで描く。
///
/// y を返す式は `scale` を取り、装置の画素（pt × 倍率）でも同じ式で引ける（描画スレッドは px で、main は pt で引く）。
struct RowLayout: Sendable {
  /// 塊の中身（差し込んだ行の列か、絵の差し込みか、相手と同じ高さの空き）。絵の差し込みは載せる側の値の同一性で持ち、
  /// 絵の差し込みそのものと、それが返した絵（`ZonePicture`）は main だけが持つ（描く材料は材料の箱の `zones`）。
  enum Content: Sendable {
    case lines([InsertedLine])
    case zone(ObjectIdentifier)
    /// 相手の面の絵の差し込み（同一性）と同じ高さの空き。
    case gap(ObjectIdentifier)
    /// 行の境に置く非インタラクティブな全幅の飾り帯（`SurfacePresentation.rowBands` の番号）。
    case rowBand(Int)
  }

  let lineHeight: Double
  /// 塊の境（文書の行 `boundaries[i]` の前——行 `boundaries[i]`−1 の後。昇順）・高さ（pt）・中身。
  private(set) var boundaries: [Int] = []
  private(set) var heights: [Double] = []
  private(set) var contents: [Content] = []
  /// 塊 `i` より前の差し込んだ行の数（塊をまたいで上から数えた、塊の最初の差し込んだ行の番号）と、差し込んだ行の合計。
  private(set) var insertedStarts: [Int] = []
  private(set) var insertedCount = 0
  /// 塊 `i` より前の塊の高さの合計（`prefix[i]`。要素は塊の数 + 1）。
  private(set) var prefix: [Double] = [0]
  /// 絵の差し込み・相手と同じ高さの空き・行の境の飾り帯を持つか。
  private(set) var hasZones = false
  private(set) var hasGaps = false
  private(set) var hasRowBands = false
  /// 行の頭の印を出せる行（区間か差し込んだ行）を持つか。
  private(set) var hasLeadingMarks = false
  /// 行番号選択できる行（区間か差し込んだ行）を持つか。
  private(set) var hasNumberSelect = false
  /// 絵の差し込みの同一性 → 塊の番号。
  private var zoneBlocks: [ObjectIdentifier: Int] = [:]
  /// 文書の行の区間（始まりの行の昇順）。
  private(set) var spans: [LineSpan] = []
  /// 差し込んだ行が指す出どころの行の番号と、最後の区間より前の区間の行のもう一方の番号の、最も大きいもの（無ければ 0）。最後の区間は
  /// 行数で決まるので、問われたときに足す（→ `otherNumberMax`）。
  private var settledNumberMax = 0
  /// 折り返しの状態（折り返さない面は nil）。
  private(set) var wrapping: Wrapping?
  /// 作り変えるたびに進む（並びから作るキャッシュの鍵）。
  private(set) var version = 0
  /// 畳み（→ `Folds`）と、空でない畳み 1 つが占める帯の高さ（pt。帯を出さない面は 0）。
  private(set) var folds = Folds()
  private(set) var bandHeight = 0.0
  /// 行の中へ差し込む字。
  private(set) var insertedCharacters = PlacedInsertedCharacters()

  init(lineHeight: Double) {
    self.lineHeight = lineHeight
  }

  /// 項目と段の境のわずかに上を境とみなす許容（行高に対する割合）。
  static let slack = 1e-9

  /// 塊の列（境の昇順）と文書の行の区間（始まりの昇順）と畳み（昇順で重ならない）で並びを置き直す。`wrapping` は置いた後の
  /// 折り返しの状態（nil なら折り返さない）——折り返すなら、その差し込んだ行の木は新しい塊の列の差し込んだ行のもの。
  /// 折り返すかどうかが置く前と同じで、折り返すなら版・幅・タブの刻みも置く前と同じなら、文書の行の折り返しは置く前の
  /// もの（置き直しは文書の行の折り返しを変えない）とみなし、行の範囲が同じまま置く前の先頭と末尾に続く畳みの高さを
  /// 引き継ぐ。
  mutating func replace(
    _ blocks: [Block], spans: [LineSpan], folds: [Range<Int>] = [], wrapping: Wrapping?
  ) {
    let keepsLines =
      wrapping.map { next in
        self.wrapping.map {
          $0.version == next.version && $0.width == next.width && $0.tabWidth == next.tabWidth
        } ?? false
      } ?? (self.wrapping == nil)
    self.spans = spans
    boundaries = []
    heights = []
    contents = []
    insertedStarts = []
    boundaries.reserveCapacity(blocks.count)
    heights.reserveCapacity(blocks.count)
    contents.reserveCapacity(blocks.count)
    insertedStarts.reserveCapacity(blocks.count)
    var inserted = 0
    zoneBlocks = [:]
    hasGaps = false
    hasRowBands = false
    for (index, block) in blocks.enumerated() {
      boundaries.append(block.line)
      heights.append(block.height)
      contents.append(block.content)
      insertedStarts.append(inserted)
      switch block.content {
      case .lines(let lines): inserted += lines.count
      case .zone(let id): zoneBlocks[id] = index
      case .gap: hasGaps = true
      case .rowBand: hasRowBands = true
      }
    }
    insertedCount = inserted
    hasZones = !zoneBlocks.isEmpty
    precondition(
      wrapping.map { $0.inserted.lineCount == inserted } ?? true, "差し込んだ行の木は塊の列の差し込んだ行のもの")
    self.wrapping = wrapping
    settleHeights()
    hasLeadingMarks =
      spans.contains { $0.markGroup != nil }
      || contents.contains {
        guard case .lines(let lines) = $0 else { return false }
        return lines.contains { $0.markGroup != nil && $0.line != nil }
      }
    hasNumberSelect =
      spans.contains { $0.numberSelectGroup != nil }
      || contents.contains {
        guard case .lines(let lines) = $0 else { return false }
        return lines.contains { $0.numberSelectGroup != nil && $0.line != nil }
      }
    settleNumbers()
    let lines = self.wrapping?.lines
    self.folds.replace(folds, inherits: keepsLines) { lines?.height(before: $0) ?? $0 }
    version += 1
  }

  /// 空でない畳み 1 つが占める帯の高さを置く（pt。帯を出さない面は 0）。
  mutating func setBandHeight(_ height: Double) {
    guard height != bandHeight else { return }
    bandHeight = height
    version += 1
  }

  /// 塊の数。
  var count: Int { boundaries.count }

  var isEmpty: Bool { boundaries.isEmpty }

  // MARK: - 面自身の編集

  /// 面自身の編集の束 `edits`（どれも編集前の本文 `before` の座標で、重ならない）の後の行へ、境と区間の始まりをずらす。境 r
  /// （r ≥ 1）は「行 r−1 の後」で、行 r−1 の中身の終わり（改行の手前）に付く——付き先から始まる編集では動かず、付き先を消した
  /// 編集では消した区間の始まりの行の後へ寄り、付き先より前の編集の行の増減だけずれる。境 0（文書の先頭）は動かない。区間の
  /// 始まり r も「行 r−1 の後」の境として同じに動く。値の変わった境か区間の始まりがあったときだけ版を進める——行の数を変えない
  /// 打鍵では何も動かないので、差し込みの多い並びでも列を走査せず、書き換えもしない。行の中へ差し込む字も、付き先の範囲と一緒に
  /// ずらす（→ `InsertedCharacters.track`）。
  ///
  /// 折り返す面では、編集が掛かる行の折り返しを 1 段の行に置き換え、その行（編集の後の行）を折り返しを待つ行として返す——
  /// 束を当てた後の本文で `rewrap` に渡して計算し直す。折り返さない面では nil。
  mutating func shift(_ edits: [TextEdit], in before: TextRope) -> Unwrapped? {
    guard
      !boundaries.isEmpty || !spans.isEmpty || wrapping != nil || hasFolds
        || !insertedCharacters.characters.isEmpty, !edits.isEmpty
    else { return nil }
    let sorted = edits.sorted { $0.range.location < $1.range.location }
    // 編集の始まりと終わりの行を、本文を前から 1 度辿って引く（複数カーソルの打鍵で、編集ごとに木を引かない）。
    let ends = before.rows(
      ofAscending: sorted.flatMap { edit in
        [
          NSRange(location: edit.range.location, length: 0),
          NSRange(location: NSMaxRange(edit.range), length: 0),
        ]
      })
    let changes = sorted.enumerated().map { index, edit in
      let rows = ends[2 * index].lowerBound...ends[2 * index + 1].lowerBound
      return LineChange(
        start: edit.range.location, end: NSMaxRange(edit.range), rows: rows,
        delta: edit.replacement.reduce(0) { $1 == 0x0A ? $0 + 1 : $0 } - (rows.count - 1))
    }
    let unwrapped = wrapping != nil ? unwrap(changes, in: before) : nil
    var moved = insertedCharacters.track(through: sorted, in: before)
    defer { if moved { version += 1 } }
    guard !boundaries.isEmpty || !spans.isEmpty || hasFolds else { return unwrapped }
    let shift = LineShift(changes: changes, before: before)
    if shift.apply(to: &boundaries) { moved = true }
    if shift.apply(to: &spans) {
      settleNumbers()
      moved = true
    }
    if hasFolds {
      var touched = IndexSet()
      for change in changes {
        touched.insert(
          integersIn: folds.touching(change.rows.lowerBound...(change.rows.upperBound + 1)))
      }
      let lines = wrapping?.lines
      if folds.shift(shift, settling: touched, height: { lines?.height(before: $0) ?? $0 }) {
        moved = true
      }
    }
    return unwrapped
  }

  /// 行の中へ差し込む字を `update` で書き換える（変えたら true を返す）。高さは変えない——折り返す面では、変わった行の折り返しを
  /// `replaceWraps` で直す。
  mutating func updateInsertedCharacters(_ update: (inout PlacedInsertedCharacters) -> Bool) {
    if update(&insertedCharacters) { version += 1 }
  }

  // MARK: - 絵の差し込み

  /// 絵の差し込み `id` の塊の番号（無ければ nil）。
  func block(ofZone id: ObjectIdentifier) -> Int? { zoneBlocks[id] }

  // MARK: - 文書の行の見え方

  /// 2 列の面の左の列に描く番号の最も大きいもの（`lineCount` 行の文書。無ければ 0）。
  func otherNumberMax(lineCount: Int) -> Int {
    guard let last = spans.last, let number = last.otherNumber, lineCount > last.line else {
      return settledNumberMax
    }
    return max(settledNumberMax, number + lineCount - 1 - last.line)
  }

  /// 畳み `indices`（nil なら全部）の行の高さを、今の折り返しで読み直す（畳みごとに折り返しの木を 2 回引く）。
  private mutating func settleFolds(_ indices: IndexSet? = nil) {
    guard hasFolds else { return }
    let lines = wrapping?.lines
    folds.settle(indices ?? IndexSet(integersIn: 0..<folds.count)) {
      lines?.height(before: $0) ?? $0
    }
  }

  /// 文書の行の範囲 `lines` の高さが変わった——掛かるか接する畳みの高さを読み直す。
  private mutating func settleFolds(touching lines: ClosedRange<Int>) {
    guard hasFolds else { return }
    let touched = folds.touching(lines)
    if !touched.isEmpty { settleFolds(IndexSet(integersIn: touched)) }
  }

  /// 最後の区間を除く区間と差し込んだ行の番号の最大を出し直す。
  private mutating func settleNumbers() {
    settledNumberMax = Self.settledNumberMax(contents: contents, spans: spans)
  }
}

/// 折り返しの状態を置く・面自身の編集に追従させる（→ `RowLayout.shift`）・絵の差し込みと空きの高さを置き直す。
extension RowLayout {
  /// 折り返しの状態を置く（nil なら折り返さない。折り返すなら、差し込んだ行の木は今の塊の列の差し込んだ行のもの）。
  mutating func setWrapping(_ wrapping: Wrapping?) {
    precondition(
      wrapping.map { $0.inserted.lineCount == insertedCount } ?? true,
      "差し込んだ行の木は塊の列の差し込んだ行のもの")
    self.wrapping = wrapping
    settleHeights()
    settleFolds()
    version += 1
  }

  /// 絵の差し込みと空きの塊の高さを置き直す（塊の番号 → 高さ。差し込んだ行の列と折り返しは引き継ぐ）。
  mutating func setHeights(_ changed: [Int: Double]) {
    guard !changed.isEmpty else { return }
    for (index, height) in changed {
      if case .lines = contents[index] { preconditionFailure("差し込んだ行の列の高さは行の高さの合計で決まる") }
      heights[index] = height
    }
    settlePrefix()
    version += 1
  }

  /// 項目の字の無い段の数（項目の高さのうち、段の数を超える分）を書く——文書の行 `lines` と、差し込んだ行 `inserted`
  /// （塊をまたいで上から数えた番号）の区間を、それぞれの続きの列（上から。行の数の合計は区間の長さ）に置き換える。前と
  /// 違う項目が在れば版を進め、差し込んだ行が変わっていれば、その塊の高さを出し直して、そこから下の高さの累積を直す。
  mutating func setBlankSegments(
    lines: Range<Int>, _ lineRuns: [BlankRun], inserted: Range<Int>, _ insertedRuns: [BlankRun]
  ) {
    let changedLines = wrapping?.lines.setBlankSegments(lines, lineRuns) ?? false
    let changedInserted = wrapping?.inserted.setBlankSegments(inserted, insertedRuns) ?? false
    guard changedLines || changedInserted else { return }
    version += 1
    if changedLines { settleFolds(touching: lines.lowerBound...lines.upperBound) }
    guard changedInserted else { return }
    // 差し込んだ行 j を持つ塊は、塊より前の差し込んだ行の数が j 以下の、最後の塊。
    let start = Self.count(insertedStarts, atOrBelow: inserted.lowerBound) - 1
    let end = Self.count(insertedStarts, atOrBelow: inserted.upperBound - 1)
    settleLineHeights(ofBlocks: start..<end)
    for index in start..<heights.count { prefix[index + 1] = prefix[index] + heights[index] }
  }

  /// どの項目の高さも、段の数に戻す。
  mutating func resetItemHeights() {
    guard wrapping != nil else { return }
    wrapping?.lines.resetHeights()
    wrapping?.inserted.resetHeights()
    settleHeights()
    settleFolds()
    version += 1
  }

  /// 差し込んだ行の列の塊の高さを、行の高さの合計 × 行高（折り返さなければ行の数 × 行高）にし、高さの累積を出し直す。
  private mutating func settleHeights() {
    settleLineHeights(ofBlocks: 0..<contents.count)
    settlePrefix()
  }

  /// 塊 `blocks` のうち、差し込んだ行の列の塊の高さを出し直す。折り返していれば、差し込んだ行の木を、最初の塊の先頭から
  /// 順に 1 度走査する——ただし、行の数が `readLimit` を超える塊は、塊の末尾より上の行の高さの合計と、先頭より上の行の高さの
  /// 合計の差（木を 2 回引く）で出し、読む口（`LineWraps.Cursor`）を塊の末尾に置き直す（詰め物の行だけの塊のように、行ごとに字の
  /// 無い段の数が違う長い塊を、行ごとに走査しない）。
  private mutating func settleLineHeights(ofBlocks blocks: Range<Int>) {
    guard let first = blocks.first else { return }
    guard let inserted = wrapping?.inserted else {
      for index in blocks {
        if case .lines(let lines) = contents[index] {
          heights[index] = Double(lines.count) * lineHeight
        }
      }
      return
    }
    var cursor = LineWraps.Cursor(inserted, from: insertedStarts[first])
    for index in blocks {
      guard case .lines(let lines) = contents[index] else { continue }
      if lines.count > Self.readLimit {
        heights[index] = Double(height(inBlock: index, lines: lines.count)) * lineHeight
        cursor = LineWraps.Cursor(inserted, from: insertedStarts[index] + lines.count)
        continue
      }
      var (left, sum) = (lines.count, 0)
      while left > 0, cursor.count > 0 {
        let taken = min(left, cursor.count)
        sum += taken * cursor.height
        cursor.advance(taken)
        left -= taken
      }
      heights[index] = Double(sum) * lineHeight
    }
  }

  /// 塊の高さを、行を先頭から走査して出す行の数の上限——走査の 1 歩（約 170 命令）と、高さの合計を木から 2 回引き、
  /// 読む口を置き直す手間（約 5,000 命令）の比から決めた値。
  static let readLimit = 32

  private mutating func settlePrefix() {
    prefix = [0]
    prefix.reserveCapacity(heights.count + 1)
    for height in heights { prefix.append(prefix[prefix.count - 1] + height) }
  }

  private mutating func unwrap(_ changes: [LineChange], in before: TextRope) -> Unwrapped? {
    guard let lineCount = wrapping?.lines.lineCount else { return nil }
    if lineCount != before.lineCount {
      setWrapping(nil)
      return nil
    }
    var unwrapped = Unwrapped()
    var edits: [(lines: Range<Int>, with: [WrappedLine?])] = []
    planUnwrap(changes, in: before, into: &unwrapped, &edits)
    unwrapped.placements = insertedCharacters.placements
    wrapping?.lines.replace(edits)
    unwrapped.changed = !edits.isEmpty
    return unwrapped
  }

  /// 折り返しを待つ行 `unwrapped` を `wrap`（連続する文書の行と、前の折り返しの手がかり → 行ごとの折り返し。1 段の行は
  /// nil）で計算し直し、折り返しを本文の写しの版 `version` のものにする。行ごとの折り返しの木が変わっていれば（段の数が
  /// 同じでも、段の始まりが動いていれば）版を進める——描画スレッドへ並びを渡し直す。
  mutating func rewrap(
    _ unwrapped: Unwrapped, version: Int, _ wrap: (Range<Int>, LineWrap.Resume?) -> [WrappedLine?]
  ) {
    guard wrapping != nil else { return }
    var edits: [(lines: Range<Int>, with: [WrappedLine?])] = []
    for (range, resume) in zip(unwrapped.lines, unwrapped.resumes) {
      let lines = wrap(range, resume)
      if lines.contains(where: { $0 != nil }) { edits.append((range, lines)) }
    }
    wrapping?.version = version
    if unwrapped.changed || !edits.isEmpty { replaceWraps(lines: edits) }
  }

  /// 文書の行と、差し込んだ行（塊をまたいで上から数えた番号）の折り返しを、区間ごとに置き換える（どちらも昇順で重ならず、行の
  /// 数は変えない）。置き換えた行の高さは、段の数に戻る。
  mutating func replaceWraps(
    lines: [(lines: Range<Int>, with: [WrappedLine?])],
    inserted: [(lines: Range<Int>, with: [WrappedLine?])] = []
  ) {
    wrapping?.lines.replace(lines)
    for edit in lines { settleFolds(touching: edit.lines.lowerBound...edit.lines.upperBound) }
    if !inserted.isEmpty {
      wrapping?.inserted.replace(inserted)
      settleHeights()
    }
    version += 1
  }
}
