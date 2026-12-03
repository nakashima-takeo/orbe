import AppKit
import OrbeEditorCore
import os

/// 面の並びの置き場の材料——区画の列・左右の面の区画の割り方・並びの view の大きさ・倍率・描く色空間・見えているか・
/// 並びが描く絵（見出しと絵だけの区画）の材料・色・つまみの操作の状態。main の出す 1 か所が置き場の箱に書き、描画スレッドが
/// コマごとに読む。
struct PlaceMaterial: @unchecked Sendable {
  /// 版（書くたびに 1 進む。スクロールの箱は、この版と対で位置を覚える）。
  var revision = 0
  var sections: [PlaceSection] = []
  /// 左右の面の区画の、左の面の幅と、右の面の左端（pt）。
  var split: (left: Double, right: Double) = (0, 0)
  /// 境の当たりの、線の中央から左右への広がり（pt）と、境を引いているか。
  var dividerReach = 0.0
  var dividerDragging = false
  var size = CGSize.zero
  var scale: CGFloat = 2
  var space = FrameMaterial.defaultSpace
  var visible = false
  /// 絵だけの区画の絵と、見出しの絵（区画の番号で引く。見出しは見えている区画の近くの分だけ）。
  var pictures: [Int: ZoneMaterial] = [:]
  var headers: [Int: ZoneMaterial] = [:]
  var palette: StackPalette?
  /// つまみの操作の状態（ポインタが並びの上か・つまみの上の点・つまみを引いているか・動きを減らす設定）。
  var thumb = OverviewInput()
}

/// 区画 1 つ——見出し（高さと影の出し方）と中身。中身は、面（描画スレッドの面の番号。高さは面の材料の縦の並びから読む）・
/// 左右の面（高さは高い方）・絵（高さ）・空き（高さ）・無し。高さは pt。
struct PlaceSection: Sendable {
  struct Header: Sendable {
    var height: Double
    var shadow: StackHeaderShadow
  }

  enum Body: Sendable {
    case none
    case picture(Double)
    case surface(Int)
    case pair(Int, Int)
    case space(Double)
  }

  var header: Header?
  var body: Body
}

/// 並びが描くものの色——つまみ（普段・上にポインタ・引いている間）とその幅（pt）と現れ・消える時間、見出しの下の影、境の線と
/// その強調（色と幅。出さなければ nil）。
struct StackPalette: Sendable {
  var thumb: FrameColor
  var thumbHover: FrameColor
  var thumbActive: FrameColor
  var thumbWidth: Double
  var motion: SurfaceConfig.Overview
  var shadow: FrameColor
  var divider: FrameColor
  var highlight: (color: FrameColor, width: Double)?

  @MainActor
  init(
    style: TextSurfaceStyle, divider: StackLayout.Divider, _ appearance: NSAppearance,
    _ space: CGColorSpace
  ) {
    let resolve = { (color: NSColor) in FrameColor(color, appearance: appearance, space: space) }
    thumb = resolve(style.overview.scrollbar.slider)
    thumbHover = resolve(style.overview.scrollbar.sliderHover)
    thumbActive = resolve(style.overview.scrollbar.sliderActive)
    thumbWidth = Double(style.overview.scrollbar.width)
    motion = SurfaceConfig.Overview(style.overview)
    shadow = resolve(style.overview.topShadow)
    self.divider = resolve(divider.color)
    highlight = divider.highlight.map { (resolve($0.color), Double($0.width)) }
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
}

/// 区画の上端と全体の高さ（pt。区画の高さを装置の画素に揃えて上から足したもの）。main と描画スレッドが、それぞれの持つ
/// 高さから同じ式で出す。
struct StackGeometry {
  /// 区画ごとの上端と、末尾に全体の高さ（区画の数 + 1 個）。
  let tops: [Double]

  init(heights: some Sequence<Double>, scale: Double) {
    var tops = [0.0]
    var y = 0.0
    for height in heights {
      y += (max(0, height) * scale).rounded() / scale
      tops.append(y)
    }
    self.tops = tops
  }

  var total: Double { tops[tops.count - 1] }

  func height(of index: Int) -> Double { tops[index + 1] - tops[index] }

  /// 縦の範囲 `from..<to` に掛かる区画（高さ 0 の区画は含めない）。
  func sections(from: Double, to: Double) -> Range<Int> {
    let count = tops.count - 1
    var low = 0
    var high = count
    while low < high {
      let mid = (low + high) / 2
      if tops[mid + 1] <= from { low = mid + 1 } else { high = mid }
    }
    var end = low
    while end < count, tops[end] < to { end += 1 }
    return low..<end
  }
}
