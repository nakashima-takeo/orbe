import AppKit
import Metal
import OrbeEditorCore
import OrbeTestSupport
import XCTest
import os

@testable import OrbeEditorEngine

@MainActor
final class SurfaceZoneFramesTests: EngineTestCase {
  func testZonesStayInTheGapThroughAFlickAndABounce() throws {
    let lines = (0..<400).map { line in
      line % 20 == 19 || (line % 20 == 0 && line > 0)
        ? String(repeating: "\u{2588}", count: 8) : "let value\(line) = \(line)"
    }
    let opened = try open(
      lines.joined(separator: "\n") + "\n", size: CGSize(width: 500, height: 400))
    let surface = opened.surface
    surface.setPresentation(SurfacePresentation(showsMinimap: false), rows: SurfaceRows())
    let magenta = NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1)
    surface.setRows(
      SurfaceRows(
        insertions: stride(from: 20, to: 400, by: 20).map {
          RowInsertion(line: $0, content: .zone(BoxZone(height: 41, color: magenta)))
        }))
    surface.placeStateDidChange(size: CGSize(width: 500, height: 400), scale: 2, visible: true)
    let left = surface.surfaceLayout.text.minX
    let probe = FrameProbe(
      zoneX: Int((left + 100) * 2), markerX: Int((left + 10) * 2),
      top: Int((surface.config.topInset + 8) * 2))
    let id = surface.placed.id
    let target = CapturingTarget(device: try XCTUnwrap(RenderThread.device), probe: probe)
    let clock = ManualClock()
    RenderThread.shared.perform { $0.bind(id, target: target, clock: clock) }
    waitForPipelines()
    surface.scroll(toFirstLine: 10)
    surface.flush()
    var now = CACurrentMediaTime()
    flick(surface, peak: 6000, target: target, now: &now)
    flick(surface, peak: -6000, target: target, now: &now)
    flick(surface, peak: -6000, target: target, now: &now)
    let gaps = probe.gaps
    print(
      "[zone-frames] frames \(probe.frames), zones \(gaps.above.count)",
      "above \(gaps.above.min() ?? -1)...\(gaps.above.max() ?? -1)",
      "below \(gaps.below.min() ?? -1)...\(gaps.below.max() ?? -1)")
    XCTAssertGreaterThan(probe.frames, 60, "前提: スクロールの間のコマを読んだ")
    XCTAssertGreaterThan(gaps.above.count, 60, "前提: 絵の差し込みと上下の印の行を引けた")
    XCTAssertEqual(gaps.above.min(), gaps.above.max(), "絵の差し込みの上端と上の行の距離は、どのコマでも同じ")
    XCTAssertEqual(gaps.below.min(), gaps.below.max(), "絵の差し込みの下端と下の行の距離は、どのコマでも同じ")
    XCTAssertGreaterThan(gaps.above.min() ?? 0, 0, "絵の差し込みは上の行の字に重ならない")
    XCTAssertGreaterThan(gaps.below.min() ?? 0, 0, "絵の差し込みは下の行の字に重ならない")
  }

  private func flick(
    _ surface: MetalTextSurface, peak: Double, target: CapturingTarget, now: inout Double
  ) {
    typealias Planned = FramePerfTests.Planned
    let step = 0.0057
    var inputs = [Planned(at: 0, phase: .began)]
    let ramp = Int(0.08 / step)
    for k in 1...ramp {
      inputs.append(
        Planned(
          at: Double(k) * step, phase: .changed, dy: -peak * Double(k) / Double(ramp) * step))
    }
    var t = Double(ramp + 1) * step
    inputs.append(Planned(at: t, phase: .ended))
    var d = -peak * step
    inputs.append(Planned(at: t, momentum: .began, dy: d))
    while abs(d) > 0.5 {
      t += step
      d *= 0.95
      inputs.append(Planned(at: t, momentum: .changed, dy: d))
    }
    inputs.append(Planned(at: t + step, momentum: .ended))
    let start = now
    let end = start + inputs[inputs.count - 1].at + 0.3
    var next = 0
    while now < end {
      now += HeadlessDriver.period
      while next < inputs.count, start + inputs[next].at <= now {
        let input = inputs[next]
        surface.placed.scroll(
          ScrollInput(
            timestamp: start + input.at, delta: SIMD2(0, input.dy), precise: true,
            phase: input.phase, momentum: input.momentum))
        next += 1
      }
      tick(surface, at: now, target: target)
    }
  }

  private func tick(_ surface: MetalTextSurface, at now: Double, target: CapturingTarget) {
    surface.flush()
    let id = surface.placed.id
    let shown = now + HeadlessDriver.period
    RenderThread.shared.performAndWait { $0.tick(id, target: shown) }
    pumpMain(until: { target.delivered == target.acquired }, "描いたコマを読む")
  }
}

private final class FrameProbe: Sendable {
  struct Gaps {
    var above: [Int] = []
    var below: [Int] = []
  }

  let zoneX: Int
  let markerX: Int
  let top: Int
  private let state = OSAllocatedUnfairLock(initialState: (frames: 0, gaps: Gaps()))

  init(zoneX: Int, markerX: Int, top: Int) {
    self.zoneX = zoneX
    self.markerX = markerX
    self.top = top
  }

  var frames: Int { state.withLock { $0.frames } }
  var gaps: Gaps { state.withLock { $0.gaps } }

  func read(_ bytes: [UInt8], width: Int, height: Int) {
    let pixel = { (x: Int, y: Int) -> (Int, Int) in
      let i = (y * width + x) * 4
      return (Int(bytes[i + 2]), Int(bytes[i + 1]))
    }
    let zone = { (y: Int) in pixel(self.zoneX, y) == (255, 0) }
    let bright = { (y: Int) in
      let (r, g) = pixel(self.markerX, y)
      return r > 120 && g > 120
    }
    var found = Gaps()
    var y = top
    while y < height {
      guard zone(y) else {
        y += 1
        continue
      }
      let first = y
      while y + 1 < height, zone(y + 1) { y += 1 }
      let last = y
      y += 1
      var a = first - 1
      while a > top, !bright(a) { a -= 1 }
      var c = last + 1
      while c < height - 1, !bright(c) { c += 1 }
      guard first > top + 1, last < height - 2, a > top, c < height - 1 else { continue }
      found.above.append(first - a)
      found.below.append(c - last)
    }
    let read = found
    state.withLock {
      $0.frames += 1
      $0.gaps.above += read.above
      $0.gaps.below += read.below
    }
  }
}

private final class CapturingTarget: FrameTarget, @unchecked Sendable {
  private let textures: [MTLTexture]
  private let probe: FrameProbe
  private var next = 0
  private let count = OSAllocatedUnfairLock(initialState: 0)

  var acquired: Int { count.withLock { $0 } }
  @MainActor private(set) var delivered = 0

  init(device: MTLDevice, probe: FrameProbe) {
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .bgra8Unorm, width: 1000, height: 800, mipmapped: false)
    descriptor.usage = .renderTarget
    descriptor.storageMode = .shared
    textures = (0..<3).map { _ in device.makeTexture(descriptor: descriptor)! }
    self.probe = probe
  }

  var limit: Int { 1 }

  func acquire() -> AcquiredFrame? {
    let texture = textures[next % textures.count]
    next += 1
    count.withLock { $0 += 1 }
    let probe = probe
    return AcquiredFrame(texture: texture) { commands, shown in
      commands.addCompletedHandler { _ in
        let width = texture.width
        let height = texture.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        texture.getBytes(
          &bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height),
          mipmapLevel: 0)
        probe.read(bytes, width: width, height: height)
        shown(CACurrentMediaTime())
        DispatchQueue.main.async { MainActor.assumeIsolated { self.delivered += 1 } }
      }
    }
  }
}
