import Dispatch
import WebKit
import os

@MainActor
final class RenderedMemoryGuard {
  private static let intervals = 0.25...1.0
  private static let fastestGrowth = Double(2 << 30)

  private let limit: UInt64
  private let web: () -> WKWebView?
  private var timer: (any DispatchSourceTimer)?

  init(limit: UInt64, of web: @escaping () -> WKWebView?) {
    self.limit = limit
    self.web = web
  }

  func start() {
    guard timer == nil else { return }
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
      Log.editor.warning("rendered view uses too much memory: \(footprint >> 20) MB")
      process.terminate()
      return schedule(after: Self.intervals.upperBound)
    }
    schedule(after: Double(limit - footprint) / Self.fastestGrowth)
  }

  private func schedule(after seconds: Double) {
    let interval = min(max(seconds, Self.intervals.lowerBound), Self.intervals.upperBound)
    timer?.schedule(deadline: .now() + interval, leeway: .milliseconds(50))
  }

  deinit {
    timer?.cancel()
  }
}
