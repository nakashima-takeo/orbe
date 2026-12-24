import SwiftUI

/// Home の画面の状態。固定のタブの間は `.presented`、送信で会話の画面へ移る間だけ `.leaving` で、移り終えたら
/// `HarnessStreamModel` から外れる。
@MainActor
@Observable
final class HomeScreenModel {
  enum Phase: Equatable {
    case presented
    /// `card` は動きの起点で、Home での入力カードの外枠（ハーネス画面の座標）。
    case leaving(card: CGRect)
  }

  fileprivate(set) var phase = Phase.presented
  /// Home の画面が見えているか。`WindowController` が描画のたびにそろえる。
  private(set) var isShown = false
  /// 1 度でも見えたか。
  @ObservationIgnored private(set) var hasBeenShown = false
  var tip: HomeTip
  /// 撮影のために動きを止める時点（送ってからの秒数）。本番では常に `nil`。
  var heldExitElapsed: Double?

  @ObservationIgnored fileprivate var onFinishLeaving: (() -> Void)?
  @ObservationIgnored private let tips: HomeTipRotation

  init(tips: HomeTipRotation) {
    self.tips = tips
    tip = tips.next()
  }

  var isPresented: Bool { phase == .presented }

  var exitOrigin: CGRect? {
    if case .leaving(let card) = phase { return card }
    return nil
  }

  func showNextTip() { tip = tips.next() }

  /// 見え始めた。`changesTip` なら、2 度目からは次の tip を出す。
  func show(changesTip: Bool) {
    if hasBeenShown, changesTip { showNextTip() }
    hasBeenShown = true
    isShown = true
  }

  func hide() { isShown = false }
}

extension HarnessStreamModel {
  /// 固定のタブではなくなった会話を、会話の画面へ移す。`animated` なら Home の画面から動かす。移り終えたら Home の状態を
  /// 外して `onFinish` を呼ぶ。動かさなかったときも、途中で打ち切ったときも呼ぶ。
  func leaveHome(animated: Bool, onFinish: @escaping () -> Void = {}) {
    guard let home else { return }
    guard animated, let card = popoverAnchorHost.rects[.card] else {
      self.home = nil
      onFinish()
      return
    }
    home.phase = .leaving(card: card)
    home.onFinishLeaving = onFinish
    guard home.heldExitElapsed == nil else { return }
    Task { [weak self] in
      try? await Task.sleep(for: .seconds(Theme.Motion.homeExit))
      if let self, self.home === home { self.finishLeavingHome() }
    }
  }

  /// 移る動きの途中なら、その場で移り終える。
  func finishLeavingHome() {
    guard let home, home.exitOrigin != nil else { return }
    self.home = nil
    home.onFinishLeaving?()
  }
}
