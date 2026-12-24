import AppKit

/// 整形表示の面が中身を描き終えるのを待つ時限。
///
/// 画面に見えている面は、フレームが届いて初めて描き終える。ディスプレイのスリープ中など、画面が更新されない間はフレームも
/// 届かないので、その時間は数えない。画面に見えていない面は、フレームを待たずに応えるので、過ぎた時間をそのまま数える。
@MainActor
final class RenderedDeadline: NSObject {
  private static let step: TimeInterval = 0.25

  private weak var view: NSView?
  private let limit: TimeInterval
  private let onExpire: () -> Void
  private var elapsed: TimeInterval = 0
  private var timer: Timer?
  private var link: CADisplayLink?
  /// 前に数えてから、画面が更新された。
  private var isRefreshed = false

  init(of view: NSView, limit: TimeInterval, onExpire: @escaping () -> Void) {
    self.view = view
    self.limit = limit
    self.onExpire = onExpire
  }

  /// 0 から数え始める。
  func start() {
    stop()
    let timer = Timer(timeInterval: Self.step, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.count() }
    }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
  }

  func stop() {
    timer?.invalidate()
    timer = nil
    link?.invalidate()
    link = nil
    isRefreshed = false
    elapsed = 0
  }

  private func count() {
    if isRefreshed || !isOnScreen { elapsed += Self.step }
    guard elapsed < limit else {
      stop()
      onExpire()
      return
    }
    awaitRefresh()
  }

  /// WebKit が、面を見えていると判定する条件。
  private var isOnScreen: Bool {
    guard let view else { return false }
    return view.window?.occlusionState.contains(.visible) == true
      && !view.isHiddenOrHasHiddenAncestor
  }

  /// 次に画面が更新されるのを待つ。
  private func awaitRefresh() {
    isRefreshed = false
    if link == nil {
      link = view?.displayLink(target: self, selector: #selector(didRefresh))
      link?.add(to: .main, forMode: .common)
    }
    link?.isPaused = false
  }

  @objc private func didRefresh(_ link: CADisplayLink) {
    isRefreshed = true
    link.isPaused = true
  }
}
