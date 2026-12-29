import SwiftUI

@MainActor
@Observable
final class HomeScreenModel {
  enum Phase: Equatable {
    case presented
    case leaving(HomeExitOrigin)
  }

  fileprivate(set) var phase = Phase.presented
  private(set) var isShown = false
  @ObservationIgnored private(set) var hasBeenShown = false
  var tip: HomeTip
  var heldExitElapsed: Double?

  @ObservationIgnored fileprivate var onFinishLeaving: (() -> Void)?
  @ObservationIgnored private let tips: HomeTipRotation

  init(tips: HomeTipRotation) {
    self.tips = tips
    tip = tips.next()
  }

  var isPresented: Bool { phase == .presented }

  var exitOrigin: HomeExitOrigin? {
    if case .leaving(let origin) = phase { return origin }
    return nil
  }

  func showNextTip() { tip = tips.next() }

  func show(changesTip: Bool) {
    if hasBeenShown, changesTip { showNextTip() }
    hasBeenShown = true
    isShown = true
  }

  func hide() { isShown = false }
}

extension HarnessStreamModel {
  func leaveHome(
    sending input: HarnessHumanInput?, animated: Bool, onFinish: @escaping () -> Void = {}
  ) {
    guard let home else { return }
    guard animated, let card = popoverAnchorHost.rects[.card] else {
      self.home = nil
      onFinish()
      return
    }
    home.phase = .leaving(
      HomeExitOrigin(
        card: card,
        inputScroll: input?.origin == .composer
          ? HomeInputScroll(focusCoordinator.composerTextView) : nil))
    home.onFinishLeaving = onFinish
    guard home.heldExitElapsed == nil else { return }
    Task { [weak self] in
      try? await Task.sleep(for: .seconds(Theme.Motion.homeExit))
      if let self, self.home === home { self.finishLeavingHome() }
    }
  }

  func finishLeavingHome() {
    guard let home, home.exitOrigin != nil else { return }
    self.home = nil
    home.onFinishLeaving?()
  }
}
