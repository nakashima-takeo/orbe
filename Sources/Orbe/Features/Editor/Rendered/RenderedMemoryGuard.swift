import Dispatch
import WebKit

/// 描画の子プロセスのメモリの見張り。上限を超えたら子プロセスを終わらせる。
///
/// 描き終えるのを待つ時限は、見せ終えた後に始まるメモリの増加（後から届く画像・途中から重くなる絵）を止められない。面を使っている
/// 間は、見えていなくても見張る。
@MainActor
final class RenderedMemoryGuard {
  /// 見る間隔（秒）の範囲。
  private static let intervals = 0.25...1.0
  /// 想定する最も速いメモリの増加速度（バイト毎秒）。重い SVG の実測は毎秒 1GB。
  private static let fastestGrowth = Double(2 << 30)

  private let limit: UInt64
  private let web: () -> WKWebView?
  private var timer: (any DispatchSourceTimer)?

  /// `web` は見張る面。面を使い終えたら nil を返し、見張りはそこで止まる。
  init(limit: UInt64, of web: @escaping () -> WKWebView?) {
    self.limit = limit
    self.web = web
  }

  /// 見張り始める。既に見張っていれば何もしない。
  func start() {
    guard timer == nil else { return }
    // `strict` は、窓が隠れて App Nap に入ったときに、間隔を延ばされないようにする。
    let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
    timer.setEventHandler { [weak self] in
      MainActor.assumeIsolated { self?.look() }
    }
    self.timer = timer
    schedule(after: Self.intervals.lowerBound)
    timer.activate()
  }

  private func look() {
    guard let web = web() else {
      timer?.cancel()
      timer = nil
      return
    }
    guard let process = RenderedProcess(of: web), let footprint = process.footprint else {
      return schedule(after: Self.intervals.upperBound)
    }
    guard footprint < limit else {
      NSLog("%@", "[editor] rendered view uses too much memory: \(footprint >> 20) MB")
      process.terminate()
      return schedule(after: Self.intervals.upperBound)
    }
    schedule(after: Double(limit - footprint) / Self.fastestGrowth)
  }

  /// 上限に届きうるまでの時間 `seconds` の後に、もう一度見る。
  private func schedule(after seconds: Double) {
    let interval = min(max(seconds, Self.intervals.lowerBound), Self.intervals.upperBound)
    timer?.schedule(deadline: .now() + interval, leeway: .milliseconds(50))
  }

  deinit {
    timer?.cancel()
  }
}
