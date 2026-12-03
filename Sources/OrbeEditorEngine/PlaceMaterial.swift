import AppKit
import os

/// 面の並びの置き場の材料——区画の列と、並びの view の大きさ・倍率・描く色空間・見えているか。main の出す 1 か所が置き場の
/// 箱に書き、描画スレッドがコマごとに読む。
struct PlaceMaterial: @unchecked Sendable {
  /// 版（書くたびに 1 進む。スクロールの箱は、この版と対で位置を覚える）。
  var revision = 0
  var sections: [PlaceSection] = []
  var size = CGSize.zero
  var scale: CGFloat = 2
  var space = FrameMaterial.defaultSpace
  var visible = false
}

/// 区画 1 つの中身——面（描画スレッドの面の番号。高さは面の材料の縦の並びから読む）か、空き（高さ。pt）。
enum PlaceSection: Sendable {
  case surface(Int)
  case space(Double)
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
