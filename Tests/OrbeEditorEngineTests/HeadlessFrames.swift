import Metal
import OrbeTestSupport
import QuartzCore
import os

@testable import OrbeEditorEngine

final class HeadlessDriver: @unchecked Sendable {
  static let period = 1.0 / 120

  private struct Present {
    let at: Double
    let done: @Sendable (Double?) -> Void
  }

  private struct State {
    var paused: [Int: Bool] = [:]
    var presents: [Present] = []
    var ticks: [Int: Int] = [:]
    var running = true
  }

  private struct Step {
    let due: [Present]
    let ids: [Int]
    let running: Bool
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  func start() {
    let thread = Thread { [self] in run() }
    thread.qualityOfService = .userInteractive
    thread.start()
  }

  func stop() {
    state.withLock { $0.running = false }
  }

  @discardableResult
  func bind(_ id: Int, holdsPresents: Bool = false) -> OffscreenTarget {
    let clock = VirtualClock(id: id, driver: self)
    let target = OffscreenTarget(device: RenderThread.device!, driver: self, holds: holdsPresents)
    state.withLock { $0.paused[id] = false }
    RenderThread.shared.perform { renderer in
      renderer.bind(id, target: target, clock: clock)
    }
    return target
  }

  func ticks(_ id: Int) -> Int { state.withLock { $0.ticks[id] ?? 0 } }

  func setPaused(_ id: Int, _ paused: Bool) { state.withLock { $0.paused[id] = paused } }

  func isPaused(_ id: Int) -> Bool { state.withLock { $0.paused[id] ?? true } }

  func invalidate(_ id: Int) { state.withLock { $0.paused[id] = nil } }

  @MainActor
  func waitUntilStopped(_ surface: MetalTextSurface) -> Bool {
    let id = surface.placed.id
    surface.flush()
    RenderThread.shared.performAndWait { _ in }
    for _ in 0..<5 {
      guard waitUntil(5, { isPaused(id) }) else { return false }
      nextTurn()
      if RenderThread.shared.performAndWait({ _ in self.isPaused(id) }) { return true }
    }
    return false
  }

  private static func makeRealtime(_ timebase: mach_timebase_info_data_t) {
    func ticks(_ seconds: Double) -> UInt32 {
      UInt32(seconds * 1e9 * Double(timebase.denom) / Double(timebase.numer))
    }
    var policy = thread_time_constraint_policy_data_t(
      period: ticks(period), computation: ticks(0.001), constraint: ticks(0.002), preemptible: 1)
    let count = mach_msg_type_number_t(
      MemoryLayout<thread_time_constraint_policy_data_t>.size / MemoryLayout<integer_t>.size)
    _ = withUnsafeMutablePointer(to: &policy) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        thread_policy_set(
          mach_thread_self(), thread_policy_flavor_t(THREAD_TIME_CONSTRAINT_POLICY), $0, count)
      }
    }
  }

  fileprivate func schedulePresent(at time: Double, _ done: @escaping @Sendable (Double?) -> Void) {
    state.withLock { $0.presents.append(Present(at: time, done: done)) }
  }

  private func run() {
    var timebase = mach_timebase_info_data_t()
    mach_timebase_info(&timebase)
    Self.makeRealtime(timebase)
    var tick = (CACurrentMediaTime() / Self.period).rounded(.up) * Self.period
    while true {
      mach_wait_until(UInt64(tick * 1e9) * UInt64(timebase.denom) / UInt64(timebase.numer))
      let current = tick
      let step = state.withLock { s -> Step in
        let due = s.presents.filter { $0.at <= current + 1e-6 }
        s.presents.removeAll { $0.at <= current + 1e-6 }
        let ids = s.paused.filter { !$0.value }.map(\.key)
        for id in ids { s.ticks[id, default: 0] += 1 }
        return Step(due: due, ids: ids, running: s.running)
      }
      guard step.running else { return }
      for present in step.due { present.done(present.at) }
      let target = tick + Self.period
      for id in step.ids { RenderThread.shared.perform { $0.tick(id, target: target) } }
      tick += Self.period
      let now = CACurrentMediaTime()
      if now > tick { tick = (now / Self.period).rounded(.up) * Self.period }
    }
  }
}

final class VirtualClock: FrameClock {
  private let id: Int
  private let driver: HeadlessDriver

  init(id: Int, driver: HeadlessDriver) {
    self.id = id
    self.driver = driver
  }

  var isPaused: Bool {
    get { driver.isPaused(id) }
    set { driver.setPaused(id, newValue) }
  }

  var period: Double { HeadlessDriver.period }

  func nextTarget(after now: Double) -> Double {
    ((now / period).rounded(.down) + 1) * period
  }

  func invalidate() { driver.invalidate(id) }
}

final class ManualClock: FrameClock, @unchecked Sendable {
  private let lead: Double
  var isPaused = false
  var period: Double { HeadlessDriver.period }

  init(lead: Double = 0) {
    self.lead = lead
  }

  func nextTarget(after now: Double) -> Double { now + lead }

  func invalidate() {}
}

final class OffscreenTarget: FrameTarget, @unchecked Sendable {
  private let textures: [MTLTexture]
  private let driver: HeadlessDriver
  private let holds: Bool
  private var next = 0
  private let counts = OSAllocatedUnfairLock(initialState: (acquired: 0, settled: 0))

  var acquired: Int { counts.withLock { $0.acquired } }
  var settled: Int { counts.withLock { $0.settled } }

  init(device: MTLDevice, driver: HeadlessDriver, holds: Bool) {
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .bgra8Unorm, width: 1600, height: 1200, mipmapped: false)
    descriptor.usage = .renderTarget
    descriptor.storageMode = .private
    textures = (0..<3).map { _ in device.makeTexture(descriptor: descriptor)! }
    self.driver = driver
    self.holds = holds
  }

  var limit: Int { 1 }

  func acquire() -> AcquiredFrame? {
    let texture = textures[next % textures.count]
    next += 1
    counts.withLock { $0.acquired += 1 }
    let driver = driver
    let holds = holds
    let counts = counts
    return AcquiredFrame(texture: texture) { commands, shown in
      let done: @Sendable (Double?) -> Void = { time in
        counts.withLock { $0.settled += 1 }
        shown(time)
      }
      commands.addCompletedHandler { commands in
        guard !holds else { return }
        guard commands.status == .completed, commands.gpuEndTime > 0 else {
          done(nil)
          return
        }
        let period = HeadlessDriver.period
        driver.schedulePresent(at: (commands.gpuEndTime / period).rounded(.up) * period, done)
      }
    }
  }
}
