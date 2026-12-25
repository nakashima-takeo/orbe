import AppKit
import Metal
import QuartzCore

struct AcquiredFrame {
  let texture: MTLTexture
  let present: (MTLCommandBuffer, @escaping @Sendable (Double?) -> Void) -> Void
}

protocol FrameTarget: AnyObject {
  var limit: Int { get }
  func acquire() -> AcquiredFrame?
}

protocol FrameClock: AnyObject {
  var isPaused: Bool { get set }
  var period: Double { get }
  func nextTarget(after now: Double) -> Double
  func invalidate()
}

final class LayerTarget: FrameTarget, @unchecked Sendable {
  private let layer: CAMetalLayer

  init(layer: CAMetalLayer) {
    self.layer = layer
  }

  var limit: Int { layer.maximumDrawableCount - 1 }

  func acquire() -> AcquiredFrame? {
    guard let drawable = layer.nextDrawable() else { return nil }
    return AcquiredFrame(texture: drawable.texture) { commands, done in
      drawable.addPresentedHandler { shown in
        done(shown.presentedTime > 0 ? shown.presentedTime : nil)
      }
      commands.present(drawable)
    }
  }
}

final class DisplayLinkClock: FrameClock {
  private let link: CADisplayLink

  init(link: CADisplayLink) {
    self.link = link
    link.add(to: .current, forMode: .default)
  }

  var isPaused: Bool {
    get { link.isPaused }
    set { link.isPaused = newValue }
  }

  var period: Double { link.duration > 0 ? link.duration : 1.0 / 120 }

  func nextTarget(after now: Double) -> Double {
    let last = link.targetTimestamp
    guard last > 0 else { return now + period }
    return last > now ? last : last + ((now - last) / period).rounded(.down) * period + period
  }

  func invalidate() { link.invalidate() }
}

final class DisplayLinkTarget: NSObject {
  private let id: Int

  init(id: Int) {
    self.id = id
  }

  @objc func step(_ link: CADisplayLink) {
    let target = link.targetTimestamp
    RenderThread.shared.onThread { $0.tick(id, target: target) }
  }
}
