import AppKit
import OrbeEditorCore
import os

/// 面の並びの置き場の材料——区画の列の変化・左右の面の区画の割り方・並びの view の大きさ・倍率・描く色空間・見えているか・
/// 並びが描く絵（見出しと絵だけの区画）の材料とその文の選択の地・色・つまみの操作の状態。main の出す 1 か所が置き場の箱に書き、描画スレッドが
/// コマごとに読む。
struct PlaceMaterial: @unchecked Sendable {
  /// 版（書くたびに 1 進む。スクロールの箱は、この版と対で位置を覚える）。
  var revision = 0
  /// 描画スレッドがまだ引き取っていない区画の列の変化——列を丸ごと置き換える列と、その後に置き直した区画（番号で引く。同じ
  /// 区画を何度置き直しても最後の 1 つだけを持つので、引き取られない間も列の長さを超えて溜まらない）。描画スレッドは引き取った
  /// 変化を自分の持つ列へ当てる（→ `PlaceSlot.receive`）。
  var replacedSections: [PlaceSection]?
  var placedSections: [Int: PlaceSection] = [:]
  /// 左右の面の区画の、左の面の幅と、右の面の左端（pt）。
  var split: (left: Double, right: Double) = (0, 0)
  /// 左右の面の間の境の様式と、リサイズ強調を出すか（main の当たり判定 1 か所で決める）。
  var dividerStyle = StackLayout.Divider.Style.line
  var dividerHighlighted = false
  var size = CGSize.zero
  var scale: CGFloat = 2
  var space = FrameMaterial.defaultSpace
  var visible = false
  /// 絵だけの区画の絵と、見出しの絵（区画の番号で引く。見出しは見えている区画の近くの分だけ）。
  var pictures: [Int: ZoneMaterial] = [:]
  var headers: [Int: ZoneMaterial] = [:]
  var textSelection: StackTextSelection?
  var palette: StackPalette?
  /// つまみの操作の状態（ポインタが並びの上か・つまみの上の点・つまみを引いているか）。
  var thumb = OverviewInput()
  /// 動きを減らす設定（帯とつまみのフェード時間を 0 にする）。
  var reduceMotion = false
  /// 俯瞰の出し方。
  var overview = StackOverview.thumbs

  /// 区画の列の変化 `change` を、描画スレッドがまだ引き取っていない変化に足す（丸ごと置き換えれば、それより前の変化は捨てる）。
  mutating func place(_ change: PlaceSectionsChange) {
    switch change {
    case .whole(let list):
      replacedSections = list
      placedSections = [:]
    case .changed(let changed):
      for (index, section) in changed { placedSections[index] = section }
    }
  }
}

/// 出す 1 回で描画スレッドへ渡す区画の列の変化——列を丸ごとか、置き直した区画だけ（番号の順）。
enum PlaceSectionsChange {
  case whole([PlaceSection])
  case changed([(index: Int, section: PlaceSection)])
}

/// 区画 1 つ——上端の帯の高さ（見出しの高さ。文書の形の区画は上端の余白）・見出しの影の出し方（見出しが無ければ nil）・
/// 中身。中身は、面（描画スレッドの面の番号。高さは面の材料の縦の並びから読む）・左右の面（高さは高い方）・絵（高さ）・
/// 空き（高さ）・無し。高さは pt。
struct PlaceSection: Sendable {
  enum Body: Sendable {
    case none
    case picture(Double)
    case surface(Int)
    case pair(Int, Int)
    case space(Double)
  }

  var band: Double
  var header: StackHeaderShadow?
  var body: Body

  /// 区画の高さ（帯の高さ + 中身の高さ）。面の縦の並びの高さは `surface`（面の番号で引く）から読む。
  func height(surface: (Int) -> Double) -> Double {
    let body =
      switch body {
      case .none: 0.0
      case .picture(let height), .space(let height): height
      case .surface(let id): surface(id)
      case .pair(let left, let right): max(surface(left), surface(right))
      }
    return band + body
  }

  /// 面を持つ（高さが面の縦の並びとともに変わる）。
  var holdsSurface: Bool {
    switch body {
    case .surface, .pair: true
    case .none, .picture, .space: false
    }
  }
}

/// 並びが描くものの色——つまみ（普段・上にポインタ・引いている間）と縦のつまみの幅・横のつまみの高さ（pt）と現れ・消える
/// 時間、見出しの下の影、境の線とその強調（色と幅。出さなければ nil）、絵の文の選択の地（焦点がある・無い）。
struct StackPalette: Sendable {
  var thumb: FrameColor
  var thumbHover: FrameColor
  var thumbActive: FrameColor
  var thumbThickness: (vertical: CGFloat, horizontal: CGFloat)
  var motion: SurfaceConfig.Overview
  var shadow: FrameColor
  var divider: FrameColor
  var highlight: (color: FrameColor, width: Double)?
  var selection: FrameColor
  var inactiveSelection: FrameColor

  @MainActor
  init(
    style: TextSurfaceStyle, divider: StackLayout.Divider, _ appearance: NSAppearance,
    _ space: CGColorSpace
  ) {
    let resolve = { (color: NSColor) in FrameColor(color, appearance: appearance, space: space) }
    thumb = resolve(style.overview.scrollbar.slider)
    thumbHover = resolve(style.overview.scrollbar.sliderHover)
    thumbActive = resolve(style.overview.scrollbar.sliderActive)
    thumbThickness = (style.overview.scrollbar.width, style.overview.scrollbar.horizontalHeight)
    motion = SurfaceConfig.Overview(style.overview)
    shadow = resolve(style.overview.topShadow)
    self.divider = resolve(divider.color)
    highlight = divider.highlight.map { (resolve($0.color), Double($0.width)) }
    selection = resolve(style.selectionColor)
    inactiveSelection = resolve(style.inactiveSelectionColor)
  }
}

/// 置き場の箱。置き場に 1 つの鍵を持つ。鍵を持ったまま、載っている面の材料の箱の鍵を取る（逆の順には取らない——main と
/// 描画スレッドが互いを待って止まらない）。
final class PlaceBox: Sendable {
  private let state = OSAllocatedUnfairLock(initialState: PlaceMaterial())

  var revision: Int { state.withLock { $0.revision } }

  /// 鍵の中で書き換えて版を進め、進めた後の版を返す。`body` の中で載っている面の材料の箱を書く。
  @discardableResult
  func update(_ body: (inout PlaceMaterial) -> Void) -> Int {
    state.withLockUnchecked { material in
      body(&material)
      material.revision += 1
      return material.revision
    }
  }

  /// 鍵の中で読む（`body` の中で載っている面の材料の箱を読み、引き取る）。
  func read<T>(_ body: (PlaceMaterial) -> T) -> T {
    state.withLockUnchecked { body($0) }
  }

  /// 鍵の中で読み、描画スレッドがまだ引き取っていない区画の列の変化を引き取る（版は進めない）。`body` の中で載っている面の
  /// 材料の箱を読み、引き取る。
  func take<T>(_ body: (inout PlaceMaterial) -> T) -> T {
    state.withLockUnchecked { body(&$0) }
  }
}

/// 区画の上端と全体の高さ（pt）。区画の高さを装置の画素の数に揃えて持ち、区画の上端は、上の区画の画素の数の和を倍率で
/// 割って出す（足す順に依らず同じ値になる）。main と描画スレッドが、それぞれの持つ高さから同じ式で出す。区画 1 つの高さを
/// 変えるのも、上端を引くのも、区画の数の対数時間で済む（画素の数の和は Fenwick 木で持つ）。
struct StackGeometry {
  let scale: Double
  /// 区画ごとの高さ（装置の画素の数）と、その和の Fenwick 木（1 始まり。添字 0 は使わない）。
  private var pixels: [Int]
  private var tree: [Int]

  init(heights: some Sequence<Double>, scale: Double) {
    self.scale = scale
    pixels = heights.map { Self.pixels($0, scale) }
    tree = [0] + pixels
    for index in tree.indices.dropFirst() {
      let parent = index + (index & -index)
      if parent < tree.count { tree[parent] += tree[index] }
    }
  }

  private static func pixels(_ height: Double, _ scale: Double) -> Int {
    Int((max(0, height) * scale).rounded())
  }

  var count: Int { pixels.count }

  /// 区画 `index` の上端（`index` が区画の数なら全体の高さ）。
  func top(_ index: Int) -> Double { Double(sum(below: index)) / scale }

  var total: Double { top(count) }

  func height(of index: Int) -> Double { Double(pixels[index]) / scale }

  /// 区画 `index` の高さ（装置の画素の数）。
  func pixels(of index: Int) -> Int { pixels[index] }

  /// 区画 `index` の高さを `height` にし、変える前の高さ（装置の画素の数）を返す。
  @discardableResult
  mutating func setHeight(_ height: Double, of index: Int) -> Int {
    let before = pixels[index]
    setPixels(Self.pixels(height, scale), of: index)
    return before
  }

  /// 区画 `index` の高さを、装置の画素の数 `count` にする。
  mutating func setPixels(_ count: Int, of index: Int) {
    let delta = count - pixels[index]
    guard delta != 0 else { return }
    pixels[index] = count
    var node = index + 1
    while node < tree.count {
      tree[node] += delta
      node += node & -node
    }
  }

  /// 区画 `index` より上の区画の画素の数の和。
  func sum(below index: Int) -> Int {
    var sum = 0
    var node = index
    while node > 0 {
      sum += tree[node]
      node -= node & -node
    }
    return sum
  }

  /// 縦の範囲 `from..<to` に掛かる区画（高さ 0 の区画は含めない）。始まりは、下端が `from` 以下の区画の数を木の上から
  /// 下へ数えて求める。
  func sections(from: Double, to: Double) -> Range<Int> {
    let low = count(endingAtOrAbove: from)
    var below = sum(below: low)
    var end = low
    while end < count, Double(below) / scale < to {
      below += pixels[end]
      end += 1
    }
    return low..<end
  }

  /// 下端が縦の位置 `y` 以下の区画の数——上の区画の画素の数の和から `offset` を引いた値で数える（→
  /// `CommittedGeometry`）。木の上から下へ数える。
  func count(endingAtOrAbove y: Double, offset: Int = 0) -> Int {
    var low = 0
    var below = -offset
    var step = count == 0 ? 0 : 1 << (Int.bitWidth - 1 - count.leadingZeroBitCount)
    while step > 0 {
      let node = low + step
      if node <= count, Double(below + tree[node]) / scale <= y {
        low = node
        below += tree[node]
      }
      step >>= 1
    }
    return low
  }
}

/// 区画 1 つの見出しと中身の置き方（view の pt）。main の当たりの判定と描画スレッドのコマが、同じ式（→
/// `StackGeometry.placement`）で出す。
struct StackPlacement: Equatable {
  /// 区画の上端と下端（最後の区画の下端は無限）。
  let top: Double
  let bottom: Double
  /// 見出しの上端（見出しが無ければ区画の上端）と、上端に留まっているか。
  let headerTop: Double
  let stuck: Bool
  /// 中身を見せる上端——区画の中身の上端・見出しの下端・見えている上端の大きい方。中身と境の線はここから区画の下端まで。
  let bodyTop: Double

  /// 縦の位置 `y`（view の pt）が、見出しが在る区画で見出しに当たるか（高さ `header`）。
  func hitsHeader(_ y: Double, header: Double) -> Bool {
    y >= headerTop && y < headerTop + header
  }
}

extension StackGeometry {
  /// 位置 `position` で、高さ `header` の見出し（無ければ 0）を持つ区画 `index` の置き方。見出しは、区画の上端と見えている
  /// 上端の大きい方に置き、区画の下端より下へは出さない（次の区画の見出しに押し出される）。最後の区画の下端は無限なので、
  /// 最後の区画の見出しは下から押し上げられない。
  func placement(of index: Int, header: Double, position: Double) -> StackPlacement {
    let top = self.top(index) - position
    let bottom = index == count - 1 ? Double.infinity : self.top(index + 1) - position
    let headerTop = min(max(top, 0), bottom - header)
    return StackPlacement(
      top: top, bottom: bottom, headerTop: headerTop, stuck: headerTop > top,
      bodyTop: max(0, top + header, headerTop + header))
  }
}
