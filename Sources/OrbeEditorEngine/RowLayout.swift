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
/// 文書の行の区間の見え方（行の型と、2 列の面の左の列の「もう一方の番号」）も並びと一緒に持ち、差し込みの境と同じ規則で
/// 面自身の編集に追従させる。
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
    /// スクロールを共にする相手の面の絵の差し込み（同一性）と同じ高さの空き。
    case gap(ObjectIdentifier)
  }

  /// 縦の位置にあるもの——文書の行（と、その行の上端から何段下か。行の高さより小さく、段の数以上になりうる——字を引く
  /// ときは `textSegment` で止める）か、塊。
  enum Item: Equatable {
    case line(Int, segment: Int)
    case block(Int)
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
  /// 絵の差し込みを持つか・相手と同じ高さの空きを持つか。
  private(set) var hasZones = false
  private(set) var hasGaps = false
  /// 行の頭の印を出せる行（区間か差し込んだ行）を持つか。
  private(set) var hasLeadingMarks = false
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

  init(lineHeight: Double) {
    self.lineHeight = lineHeight
  }

  /// 項目と段の境のわずかに上を境とみなす許容（行高に対する割合）。
  static let slack = 1e-9

  /// 塊 1 つ——境（文書の行 `line` の前）・中身・高さ（pt。絵の差し込みと空きの高さ。差し込んだ行の列の高さは、並びが
  /// 行の高さの合計から出すので渡さない）。
  struct Block {
    var line: Int
    var content: Content
    var height: Double = 0
  }

  /// 塊の列（境の昇順）と文書の行の区間（始まりの昇順）で並びを置き直す。`wrapping` は置いた後の折り返しの状態（nil なら
  /// 折り返さない）——折り返すなら、その差し込んだ行の木は新しい塊の列の差し込んだ行のもの。
  mutating func replace(_ blocks: [Block], spans: [LineSpan], wrapping: Wrapping?) {
    self.spans = spans
    boundaries = blocks.map(\.line)
    heights = blocks.map(\.height)
    contents = blocks.map(\.content)
    insertedStarts = []
    insertedStarts.reserveCapacity(blocks.count)
    var inserted = 0
    for content in contents {
      insertedStarts.append(inserted)
      if case .lines(let lines) = content { inserted += lines.count }
    }
    insertedCount = inserted
    precondition(
      wrapping.map { $0.inserted.lineCount == inserted } ?? true, "差し込んだ行の木は塊の列の差し込んだ行のもの")
    self.wrapping = wrapping
    settleHeights()
    zoneBlocks = [:]
    for (index, content) in contents.enumerated() {
      if case .zone(let id) = content { zoneBlocks[id] = index }
    }
    hasZones = !zoneBlocks.isEmpty
    hasGaps = contents.contains {
      if case .gap = $0 { return true }
      return false
    }
    hasLeadingMarks =
      spans.contains { $0.markGroup != nil }
      || contents.contains {
        guard case .lines(let lines) = $0 else { return false }
        return lines.contains { $0.markGroup != nil && $0.line != nil }
      }
    settleNumbers()
    version += 1
  }

  /// 塊の数。
  var count: Int { boundaries.count }

  var isEmpty: Bool { boundaries.isEmpty }

  // MARK: - 行 ↔ y

  /// 境が `line` 以下の塊の数（文書の行 `line` より上にある塊の数）。
  func blocks(above line: Int) -> Int { Self.count(boundaries, atOrBelow: line) }

  /// 文書の行 `line` より上の行の高さの合計（行高を 1 とする。折り返しが無ければ行の数）。
  func height(before line: Int) -> Int { wrapping?.lines.height(before: line) ?? line }

  /// 文書の行 `line` の高さ（行高を 1 とする。段の数以上）。
  func height(ofLine line: Int) -> Int { wrapping?.lines.height(ofLine: line) ?? 1 }

  /// 文書の行 `line` の段の数。
  func segments(ofLine line: Int) -> Int { wrapping?.lines.segments(ofLine: line) ?? 1 }

  /// 字の無い段（項目の高さのうち、段の数を超える分）を持つ項目が在る。
  var hasBlankSegments: Bool {
    wrapping.map { $0.lines.hasBlankSegments || $0.inserted.hasBlankSegments } ?? false
  }

  /// 文書の行 `line` の、字の無い段の数。
  func blankSegments(ofLine line: Int) -> Int { wrapping?.lines.blankSegments(ofLine: line) ?? 0 }

  /// 文書の行 `line` の上端から `segment` 段下の所の字を引く段（行の段の数で止める）。
  func textSegment(_ segment: Int, line: Int) -> Int {
    min(max(0, segment), segments(ofLine: line) - 1)
  }

  /// 文書の行 `line` の折り返し（1 段の行なら nil）。
  func wrap(ofLine line: Int) -> WrappedLine? { wrapping?.lines.wrap(ofLine: line) }

  /// 文書の行 `line` の上端。
  func y(ofLine line: Int, scale: Double = 1) -> Double {
    Double(height(before: line)) * (lineHeight * scale) + prefix[blocks(above: line)] * scale
  }

  /// 文書の行 `line` の上端から `segment` 段下の所の上端。
  func y(ofSegment segment: Int, line: Int, scale: Double = 1) -> Double {
    y(ofLine: line, scale: scale) + Double(segment) * (lineHeight * scale)
  }

  /// 塊 `index` の上端。
  func top(ofBlock index: Int, scale: Double = 1) -> Double {
    Double(height(before: boundaries[index])) * (lineHeight * scale) + prefix[index] * scale
  }

  /// 文書の行 `line` の上端（表示の単位——行高を 1 とする縦の位置）。
  func unit(ofLine line: Int) -> Double {
    Double(height(before: line)) + prefix[blocks(above: line)] / lineHeight
  }

  /// 塊 `index` の上端（表示の単位）。
  func unit(ofBlock index: Int) -> Double {
    Double(height(before: boundaries[index])) + prefix[index] / lineHeight
  }

  /// y にある項目。文書の行は範囲に収めない——先頭より上は負の行、最後の項目より下は行数以上の行（どちらも段 0）。項目と
  /// 段の上端のわずかに上は、その項目・段とみなす——上端に置いた y が、行と y の間の丸め（表示の単位との行き来・端数の
  /// 高さの累積）で上の項目に化けない。y から項目・行・位置を引く道はどれもここを通る。
  func item(atY y: Double, scale: Double = 1) -> Item {
    let y = y + lineHeight * scale * Self.slack
    var low = 0
    var high = boundaries.count
    while low < high {
      let mid = (low + high) / 2
      if top(ofBlock: mid, scale: scale) <= y { low = mid + 1 } else { high = mid }
    }
    if low > 0, y < top(ofBlock: low - 1, scale: scale) + heights[low - 1] * scale {
      return .block(low - 1)
    }
    let unit = Int(((y - prefix[low] * scale) / (lineHeight * scale)).rounded(.down))
    guard let wraps = wrapping?.lines else { return .line(unit, segment: 0) }
    let found = wraps.line(atHeight: unit)
    return .line(found.line, segment: found.offset)
  }

  // MARK: - 面自身の編集

  /// 面自身の編集の束 `edits`（どれも編集前の本文 `before` の座標で、重ならない）の後の行へ、境と区間の始まりをずらす。境 r
  /// （r ≥ 1）は「行 r−1 の後」で、行 r−1 の中身の終わり（改行の手前）に付く——付き先から始まる編集では動かず、付き先を消した
  /// 編集では消した区間の始まりの行の後へ寄り、付き先より前の編集の行の増減だけずれる。境 0（文書の先頭）は動かない。区間の
  /// 始まり r も「行 r−1 の後」の境として同じに動く。値の変わった境か区間の始まりがあったときだけ版を進める——行の数を変えない
  /// 打鍵では何も動かないので、差し込みの多い並びでも列をなめず、書き換えもしない。
  ///
  /// 折り返す面では、編集が掛かる行の折り返しを 1 段の行に置き換え、その行（編集の後の行）を折り返しを待つ行として返す——
  /// 束を当てた後の本文で `rewrap` に渡して計算し直す。折り返さない面では nil。
  mutating func shift(_ edits: [TextEdit], in before: TextRope) -> Unwrapped? {
    guard !boundaries.isEmpty || !spans.isEmpty || wrapping != nil, !edits.isEmpty else {
      return nil
    }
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
    guard !boundaries.isEmpty || !spans.isEmpty else { return unwrapped }
    let shift = LineShift(changes: changes, before: before)
    var moved = shift.apply(to: &boundaries)
    if shift.apply(to: &spans) {
      settleNumbers()
      moved = true
    }
    if moved { version += 1 }
    return unwrapped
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

  /// 最後の区間を除く区間と差し込んだ行の番号の最大を出し直す。
  private mutating func settleNumbers() {
    var result = 0
    for content in contents {
      guard case .lines(let lines) = content else { continue }
      for line in lines { result = max(result, line.line.map { $0 + 1 } ?? 0) }
    }
    for (span, next) in zip(spans, spans.dropFirst()) {
      guard let number = span.otherNumber, next.line > span.line else { continue }
      result = max(result, number + next.line - 1 - span.line)
    }
    settledNumberMax = result
  }
}

/// 折り返しの状態を置く・面自身の編集に追従させる（→ `RowLayout.shift`）・絵の差し込みと空きの高さを置き直す。
extension RowLayout {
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

  /// 折り返しの状態を置く（nil なら折り返さない。折り返すなら、差し込んだ行の木は今の塊の列の差し込んだ行のもの）。
  mutating func setWrapping(_ wrapping: Wrapping?) {
    precondition(
      wrapping.map { $0.inserted.lineCount == insertedCount } ?? true,
      "差し込んだ行の木は塊の列の差し込んだ行のもの")
    self.wrapping = wrapping
    settleHeights()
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
  /// （塊をまたいで上から数えた番号）の、区間と、その区間のどの項目にも置く数。どちらも昇順で重ならない。差し込んだ行に
  /// 書いた塊は、高さを出し直し、そこから下の高さの累積だけを直す。
  mutating func setBlankSegments(
    lines: [(lines: Range<Int>, blank: Int)], inserted: [(lines: Range<Int>, blank: Int)]
  ) {
    guard wrapping != nil, !lines.isEmpty || !inserted.isEmpty else { return }
    wrapping?.lines.setBlankSegments(lines)
    version += 1
    guard let first = inserted.first, let last = inserted.last else { return }
    wrapping?.inserted.setBlankSegments(inserted)
    guard let wraps = wrapping?.inserted else { return }
    // 差し込んだ行 j を持つ塊は、塊より前の差し込んだ行の数が j 以下の、最後の塊。
    let start = Self.count(insertedStarts, atOrBelow: first.lines.lowerBound) - 1
    var block = start
    while block < contents.count, insertedStarts[block] < last.lines.upperBound {
      if case .lines(let run) = contents[block] {
        let head = insertedStarts[block]
        heights[block] =
          Double(wraps.height(before: head + run.count) - wraps.height(before: head)) * lineHeight
      }
      block += 1
    }
    for index in start..<heights.count { prefix[index + 1] = prefix[index] + heights[index] }
  }

  /// どの項目の高さも、段の数に戻す。
  mutating func resetItemHeights() {
    guard wrapping != nil else { return }
    wrapping?.lines.resetHeights()
    wrapping?.inserted.resetHeights()
    settleHeights()
    version += 1
  }

  /// 差し込んだ行の列の塊の高さを、行の高さの合計 × 行高（折り返さなければ行の数 × 行高）にし、高さの累積を出し直す。
  private mutating func settleHeights() {
    var heightBefore = 0
    for index in contents.indices {
      guard case .lines(let lines) = contents[index] else { continue }
      guard let inserted = wrapping?.inserted else {
        heights[index] = Double(lines.count) * lineHeight
        continue
      }
      // 塊の頭までの高さは前の塊の終わりまでの高さと同じなので、木は塊ごとに 1 度だけ引く。
      let end = inserted.height(before: insertedStarts[index] + lines.count)
      heights[index] = Double(end - heightBefore) * lineHeight
      heightBefore = end
    }
    settlePrefix()
  }

  private mutating func settlePrefix() {
    prefix = [0]
    prefix.reserveCapacity(heights.count + 1)
    for height in heights { prefix.append(prefix[prefix.count - 1] + height) }
  }

  /// 編集 `changes`（編集前の本文 `before` の座標。昇順）が掛かる行を 1 段の行に置き換え、折り返しを待つ行として返す。同じ
  /// 行に掛かる編集は 1 つにまとめる。1 段の行だけに掛かり行の数を変えない編集（打鍵の多く）は、木を変えない。本文と
  /// 食い違う折り返しは捨てて nil を返す（取引の確定で全部を計算し直す）。木は持ち場で書き換える——手元に写しを持つと、
  /// 木の経路を写し直す。
  private mutating func unwrap(_ changes: [LineChange], in before: TextRope) -> Unwrapped? {
    guard let lineCount = wrapping?.lines.lineCount else { return nil }
    guard lineCount == before.lineCount else {
      setWrapping(nil)
      return nil
    }
    var unwrapped = Unwrapped()
    var edits: [(lines: Range<Int>, with: [WrappedLine?])] = []
    planUnwrap(changes, in: before, into: &unwrapped, &edits)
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
    wrapping?.lines.replace(edits)
    wrapping?.version = version
    if unwrapped.changed || !edits.isEmpty { self.version += 1 }
  }
}
