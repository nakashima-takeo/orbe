import Foundation
import os

final class FrameRecorder {
  struct Drawn {
    var frame: Int
    var target: Double
    var cpu: Double
    var shaped: Bool
    var committed: Double
    var events: [Double]
    var keystrokes: [Double] = []
    var moving: Bool
    var gesture: Int
    var mismatch: Bool
  }

  struct Gesture: Equatable, Sendable {
    var id: Int
    var latencies: [Double] = []
    var presents: [Present] = []
    var mismatches = 0
  }

  struct Present: Equatable, Sendable {
    var time: Double
    var counts: Bool
  }

  struct Summary: Equatable, Sendable, CustomStringConvertible {
    var latencyMedian: Double
    var latencyP95: Double
    var latencyMax: Double
    var frames: Int
    var drops: Int
    var droppedPerSecond: Double
    var mismatches: Int

    var description: String {
      String(
        format:
          "event→present median %.1fms p95 %.1fms max %.1fms / frames %d / dropped %d %.1fms/s"
          + " / size mismatches %d",
        latencyMedian, latencyP95, latencyMax, frames, drops, droppedPerSecond, mismatches)
    }
  }

  struct Totals: Sendable {
    var cpu: [Double] = []
    var steadyCPU: [Double] = []
    var skipped = 0
    var lateCommits = 0
    var latePresents = 0
    var gestures: [Gesture] = []
    var typing: [Double] = []
  }

  struct Burst: Sendable {
    var id: Int
    var latencies: [Double] = []
    var last: Double
  }

  static let burstGap = 1.0

  static let commitMargin = 0.001

  private static let log = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "dev.orbe", category: "editor-frames")

  private var pending: [Int: (drawn: Drawn, counts: Bool)] = [:]
  private var current: Gesture?
  private var idleSince: Double?
  private var burst: Burst?
  private var bursts = 0
  var period = 1.0 / 120
  var keepsTotals = false
  private(set) var totals = Totals()

  private(set) var drawnCount = 0

  func drew(_ drawn: Drawn) {
    drawnCount += 1
    if keepsTotals {
      totals.cpu.append(drawn.cpu)
      if !drawn.shaped { totals.steadyCPU.append(drawn.cpu) }
    }
    if let current, current.id != drawn.gesture { flush() }
    if current == nil, drawn.moving || !drawn.events.isEmpty {
      current = Gesture(id: drawn.gesture)
    }
    if drawn.mismatch, current != nil { current?.mismatches += 1 }
    let counts = idleSince.map { idle in drawn.events.contains { $0 < idle } } ?? true
    pending[drawn.frame] = (drawn, counts)
    idleSince = nil
  }

  func idle(at time: Double) {
    if idleSince == nil { idleSince = time }
  }

  func resetTotals() { totals = Totals() }

  func skipped() {
    if keepsTotals { totals.skipped += 1 }
  }

  func presented(frame: Int, time: Double?) {
    guard let (record, counts) = pending.removeValue(forKey: frame), let time else { return }
    for keystroke in record.keystrokes { typed(keystroke, shownAt: time) }
    if keepsTotals {
      if record.committed > record.target - Self.commitMargin {
        totals.lateCommits += 1
      } else if time > record.target + period / 2 {
        totals.latePresents += 1
      }
    }
    guard current?.id == record.gesture else { return }
    current?.latencies.append(contentsOf: record.events.map { time - $0 })
    current?.presents.append(Present(time: time, counts: counts))
  }

  func flush() {
    guard let gesture = current else { return }
    current = nil
    if keepsTotals { totals.gestures.append(gesture) }
    guard let summary = Self.summary(gesture, period: period) else { return }
    Self.log.log("gesture \(gesture.id): \(summary.description, privacy: .public)")
  }

  var gesture: Int? { current?.id }

  private func typed(_ keystroke: Double, shownAt time: Double) {
    if let burst, keystroke - burst.last > Self.burstGap { flushTyping() }
    var current = burst ?? Burst(id: bursts + 1, last: keystroke)
    if burst == nil { bursts += 1 }
    current.latencies.append(time - keystroke)
    current.last = max(current.last, keystroke)
    burst = current
    if keepsTotals { totals.typing.append(time - keystroke) }
  }

  var lastKeystroke: Double? { burst?.last }

  func flushTyping() {
    guard let burst, !burst.latencies.isEmpty else {
      self.burst = nil
      return
    }
    self.burst = nil
    let sorted = burst.latencies.sorted()
    func quantile(_ q: Double) -> Double {
      sorted[min(sorted.count - 1, Int(Double(sorted.count) * q))] * 1000
    }
    let line = String(
      format: "keystroke→present median %.1fms p95 %.1fms max %.1fms / keys %d", quantile(0.5),
      quantile(0.95), (sorted.last ?? 0) * 1000, sorted.count)
    Self.log.log("typing \(burst.id): \(line, privacy: .public)")
  }

  static func summary(_ gesture: Gesture, period: Double) -> Summary? {
    guard !gesture.latencies.isEmpty || gesture.presents.count > 1 else { return nil }
    let latencies = gesture.latencies.sorted()
    func quantile(_ q: Double) -> Double {
      latencies.isEmpty
        ? 0 : latencies[min(latencies.count - 1, Int(Double(latencies.count) * q))] * 1000
    }
    let presents = gesture.presents
    var drops = 0
    var dropped = 0.0
    var span = 0.0
    for (a, b) in zip(presents, presents.dropFirst()) where b.counts {
      let interval = b.time - a.time
      span += interval
      guard interval > 1.5 * period else { continue }
      drops += 1
      dropped += interval - period
    }
    return Summary(
      latencyMedian: quantile(0.5), latencyP95: quantile(0.95),
      latencyMax: (latencies.last ?? 0) * 1000, frames: presents.count, drops: drops,
      droppedPerSecond: span > 0 ? dropped / span * 1000 : 0, mismatches: gesture.mismatches)
  }
}
