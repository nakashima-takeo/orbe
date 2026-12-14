import QuartzCore
import simd

/// スクロールの状態——物理と、範囲・出来事・材料の版に組む位置。
struct ScrollState: Sendable {
  var physics = ScrollPhysics()
  var revision = 0
  var gesture = 0
  /// 範囲（見えている大きさ・最も長い行・縦の端）。
  var limits = ScrollPhysics.Limits()
  var pendingEvents: [Double] = []
  /// 最も長い行を測り直す（この版以降の写しを描いたコマの幅で置き直す）。
  var remeasureFrom: Int?
  /// 最も長い行をまだ一度も測っていない。
  var unmeasured = true
  /// 横の範囲の基準を取り直した測定の回数。
  var baselines = 0
  /// 材料の版ごとに組む位置（版の昇順。描画スレッドがまだ引き取っていない版の分だけ）。
  var pairs: [Pair] = []

  /// 版 `version` を置く直前に見せていた位置と範囲——`version` より前の材料に組む。
  struct Pair: Sendable {
    var position: SIMD2<Double>
    var limits: ScrollPhysics.Limits
    var version: Int
  }

  /// 範囲が変わった。物理の範囲を合わせる（止まっていれば範囲に収める）。
  mutating func syncLimits() {
    if limits != physics.limits { physics.setLimits(limits) }
  }

  /// main か描画スレッドが位置か範囲を置き直した。
  mutating func moved() {
    revision += 1
  }

  /// 出す 1 か所の置くものを置く。位置か範囲が変われば、材料を書くなら、その版より前の材料に組む位置として前の位置を
  /// 残す。ずらし・範囲・位置の順に当てる（範囲は止まっていれば位置を収め、置く位置はその後。動きを添えた位置へは送る）。
  mutating func commit(_ commit: ScrollBox.Commit) {
    if let from = commit.remeasure { remeasureFrom = from }
    guard changes(commit) else { return }
    let now = CACurrentMediaTime()
    if let material = commit.material {
      pairs.append(Pair(position: physics.shown(at: now), limits: limits, version: material))
    }
    if commit.shift != 0 { physics.shift(by: commit.shift) }
    commit.limits?.apply(to: &limits)
    syncLimits()
    if let p = commit.position {
      if let glide = commit.glide {
        physics.glide(to: p, glide, at: now)
      } else {
        physics.place(p)
      }
    } else if let y = commit.retargetGlideY {
      if !physics.retargetGlide(toY: y), !physics.isActive {
        physics.place(SIMD2(physics.shown(at: now).x, y))
      }
    }
    moved()
  }

  /// `commit` がずらし・範囲・位置を変えるか。
  private func changes(_ commit: ScrollBox.Commit) -> Bool {
    guard commit.shift == 0, commit.position == nil, commit.retargetGlideY == nil else {
      return true
    }
    guard let update = commit.limits else { return false }
    var updated = limits
    update.apply(to: &updated)
    return updated != limits
  }
}
