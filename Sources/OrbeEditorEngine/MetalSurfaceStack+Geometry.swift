import AppKit
import OrbeEditorCore
import simd

/// 区画の上端と高さの覚えを合わせたときの鍵——区画の列・倍率・絵の高さの版と、載っている面それぞれの縦の並びの版と行の数
/// （閉じた面の版は -1）。
struct MeasuredKey {
  let sections: Int
  let surfaces: [(version: Int, lineCount: Int)]
}

/// 区画の高さと、その上端と高さの覚え。覚えは並びが 1 つだけ持ち、合わせ直すときは置き直した区画と載っている面の区画の高さ
/// だけをその場で書き換える（区画の列を丸ごと置いたときと倍率が変わったときは、全部を測り直す）。最後に出したときの覚えは
/// 写さず、書き換える前の高さだけを覚えて重ねる（→ `CommittedGeometry`）。
extension MetalSurfaceStack {
  /// 区画 `index` の中身の高さ（見出しを除く。閉じた面は 0）。
  func bodyHeight(of index: Int) -> Double {
    bodyHeight(sections[index].body)
  }

  /// 中身 `body` の高さ（閉じた面は 0）。
  private func bodyHeight(_ body: Body) -> Double {
    switch body {
    case .none: 0
    case .picture(let entry): Double(max(0, entry.picture.height))
    case .surface(let surface): height(of: surface)
    case .pair(let left, let right): max(height(of: left), height(of: right))
    case .space(let height): height
    }
  }

  /// 面の縦の並びの全体の高さ（閉じた面は 0）。
  func height(of surface: MetalTextSurface) -> Double {
    guard !surface.isClosed else { return 0 }
    return surface.rows.totalHeight(lineCount: surface.currentContent?.text.lineCount ?? 1)
  }

  /// 今の区画の上端と高さ。覚えた鍵（→ `MeasuredKey`）が今と同じ間は、覚えたものを使う。
  var geometry: StackGeometry {
    if let measured, isMeasured { return measured }
    let previous = measured.take()
    let geometry: StackGeometry
    if let unmeasured, var kept = previous {
      for index in unmeasured.union(indexBySurface.values) {
        let before = kept.setHeight(sectionHeight(of: index), of: index)
        if before != kept.pixels(of: index) {
          committed?.geometry.noteChange(of: index, from: before)
        }
      }
      geometry = kept
    } else {
      if let previous { committed?.geometry.keep(previous) }
      var heights: [Double] = []
      heights.reserveCapacity(sections.count)
      for section in sections { heights.append(section.band + bodyHeight(section.body)) }
      geometry = StackGeometry(heights: heights, scale: Double(scale))
    }
    measured = geometry
    measuredKey = MeasuredKey(sections: sectionsRevision, surfaces: mounted.map(Self.shape(of:)))
    unmeasured = []
    geometryVersion += 1
    return geometry
  }

  /// 覚えた区画の上端と高さが今も合っているか（鍵を作らず、覚えた鍵と今の値を順に比べる）。
  private var isMeasured: Bool {
    guard let measuredKey, measuredKey.sections == sectionsRevision,
      measuredKey.surfaces.count == mounted.count
    else { return false }
    for (surface, shape) in zip(mounted, measuredKey.surfaces)
    where Self.shape(of: surface) != shape {
      return false
    }
    return true
  }

  /// 面 `surface` の高さを決める値——縦の並びの版（閉じた面は -1）と行の数。
  private static func shape(of surface: MetalTextSurface) -> (version: Int, lineCount: Int) {
    (surface.isClosed ? -1 : surface.rows.version, surface.currentContent?.text.lineCount ?? 1)
  }

  /// 区画 `index` の高さ（帯の高さ + 中身の高さ）。
  private func sectionHeight(of index: Int) -> Double {
    sections[index].band + bodyHeight(of: index)
  }

  /// 範囲の値——縦の端は、最後の区画の中身が面なら、その最後の項目の上端が、上端に留まった見出しのすぐ下に来る位置（末尾の
  /// 余白）、それ以外なら並びの下端が見えている下端に来る位置。
  func limits() -> LimitsUpdate {
    let geometry = geometry
    let height = Double(size.height)
    var lastTop = geometry.total - height
    if let last = sections.last, let surface = last.anchorSurface, !surface.isClosed {
      let lineCount = surface.currentContent?.text.lineCount ?? 1
      lastTop = geometry.top(sections.count - 1) + surface.rows.lastTop(lineCount: lineCount)
    }
    let cell = mounted.first.map { Double($0.config.cell) } ?? 7
    return LimitsUpdate(
      lastTop: lastTop, lineHeight: Double(style.lineHeight),
      viewport: SIMD2(Double(size.width), height), cell: cell,
      wraps: mounted.allSatisfy { $0.rows.wrapping != nil })
  }

  /// 区画の上端（面が載っていなければ nil）。
  func top(of surface: MetalTextSurface) -> Double? {
    indexBySurface[ObjectIdentifier(surface)].map { geometry.top($0) }
  }
}

/// 最後に出したときの区画の上端と高さ。区画の列を丸ごと置き直したか倍率が変わった後は、そのときの覚えそのもの（`whole`）。
/// それ以外は、今の覚えに、出した後に高さを変えた区画の出したときの高さ（装置の画素の数）を重ねて引く——引く仕事は高さを
/// 変えた区画の数に比例し、区画の数に依らない。
struct CommittedGeometry {
  private(set) var whole: StackGeometry?
  /// 出した後に高さを変えた区画の番号と、出したときの高さ（番号の順）。
  private var changes: [(index: Int, pixels: Int)] = []

  /// 今の覚えの区画 `index` の高さを変えた——出したときの高さ `pixels` を覚える（最初に変えたときだけ）。
  mutating func noteChange(of index: Int, from pixels: Int) {
    guard whole == nil else { return }
    let at = changes.firstIndex { $0.index >= index } ?? changes.endIndex
    guard at == changes.endIndex || changes[at].index != index else { return }
    changes.insert((index, pixels), at: at)
  }

  /// 今の覚え `now` を測り直す前に、出したときの覚えをそのまま持つ（既に持っていれば何もしない）。
  mutating func keep(_ now: StackGeometry) {
    guard whole == nil else { return }
    var kept = now
    for change in changes { kept.setPixels(change.pixels, of: change.index) }
    whole = kept
    changes = []
  }

  /// 縦の位置 `y` に掛かる区画（下端が `y` 以下の区画の数）。`now` は今の覚え。高さを変えた区画で区切った範囲ごとに、
  /// 範囲より上で変えた高さの和を引いて数え、下の範囲から、答えが範囲の中に在る最初の範囲を探す。
  func section(at y: Double, now: StackGeometry) -> Int {
    if let whole { return whole.count(endingAtOrAbove: y) }
    var offset = changes.reduce(0) { $0 + now.pixels(of: $1.index) - $1.pixels }
    var upper = now.count
    for change in changes.reversed() {
      let found = min(upper, now.count(endingAtOrAbove: y, offset: offset))
      if found > change.index { return found }
      upper = change.index
      offset -= now.pixels(of: change.index) - change.pixels
    }
    return min(upper, now.count(endingAtOrAbove: y, offset: offset))
  }

  /// 区画 `index` の上端。`now` は今の覚え。
  func top(_ index: Int, now: StackGeometry) -> Double {
    if let whole { return whole.top(index) }
    var below = now.sum(below: index)
    for change in changes where change.index < index {
      below -= now.pixels(of: change.index) - change.pixels
    }
    return Double(below) / now.scale
  }
}
