import AppKit
import Metal
import QuartzCore
import os

final class RenderThread: @unchecked Sendable {
  static let device: MTLDevice? = MTLCreateSystemDefaultDevice()

  static let shared = RenderThread()

  private let thread: Thread
  private var runLoop: CFRunLoop?
  private var renderer: Renderer?

  private init() {
    let ready = DispatchSemaphore(value: 0)
    let box = ThreadBox()
    thread = Thread {
      box.owner?.run(ready: ready)
    }
    thread.name = "orbe.editor.render"
    thread.qualityOfService = .userInteractive
    box.owner = self
    thread.start()
    ready.wait()
  }

  private func run(ready: DispatchSemaphore) {
    runLoop = CFRunLoopGetCurrent()
    renderer = Renderer(device: Self.device!)
    RunLoop.current.add(Port(), forMode: .default)
    ready.signal()
    while true { CFRunLoopRun() }
  }

  func perform(_ work: @escaping @Sendable (Renderer) -> Void) {
    guard let runLoop else { return }
    CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) { [self] in
      work(renderer!)
    }
    CFRunLoopWakeUp(runLoop)
  }

  func performAndWait<T: Sendable>(_ work: @escaping @Sendable (Renderer) -> T) -> T {
    if Thread.current === thread { return work(renderer!) }
    let done = DispatchSemaphore(value: 0)
    let result = OSAllocatedUnfairLock<T?>(initialState: nil)
    perform { renderer in
      let value = work(renderer)
      result.withLock { $0 = value }
      done.signal()
    }
    done.wait()
    return result.withLock { $0! }
  }

  static let frameComputation = 0.002

  static func adopt(framePeriod period: Double) {
    var timebase = mach_timebase_info_data_t()
    mach_timebase_info(&timebase)
    func ticks(_ seconds: Double) -> UInt32 {
      UInt32(seconds * 1e9 * Double(timebase.denom) / Double(timebase.numer))
    }
    let constraint = max(period - FrameRecorder.commitMargin, frameComputation)
    var policy = thread_time_constraint_policy_data_t(
      period: ticks(period), computation: ticks(frameComputation), constraint: ticks(constraint),
      preemptible: 1)
    let count = mach_msg_type_number_t(
      MemoryLayout<thread_time_constraint_policy_data_t>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &policy) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        thread_policy_set(
          mach_thread_self(), thread_policy_flavor_t(THREAD_TIME_CONSTRAINT_POLICY), $0, count)
      }
    }
    if result != KERN_SUCCESS {
      log.fault("描画スレッドを時間制約つきにできなかった: \(result, privacy: .public)")
    }
  }

  private static let log = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "dev.orbe", category: "editor-render")

  func onThread(_ body: (Renderer) -> Void) {
    precondition(Thread.current === thread, "描画スレッドの外から持ち物に触れた")
    body(renderer!)
  }

  private final class ThreadBox: @unchecked Sendable {
    var owner: RenderThread?
  }
}

struct Transfer<Value>: @unchecked Sendable {
  let value: Value
}

final class PipelineGate: Sendable {
  struct Pipelines: @unchecked Sendable {
    let mono: MTLRenderPipelineState
    let color: MTLRenderPipelineState
    let shape: MTLRenderPipelineState
    let minimap: MTLRenderPipelineState
    let layer: MTLRenderPipelineState
    let box: MTLRenderPipelineState
  }

  private let state = OSAllocatedUnfairLock<Pipelines?>(initialState: nil)
  private let done = DispatchGroup()

  init(device: MTLDevice, onReady: @escaping @Sendable () -> Void) {
    done.enter()
    let transfer = Transfer(value: device)
    DispatchQueue.global(qos: .userInitiated).async { [state, done] in
      let pipelines = Self.compile(transfer.value)
      state.withLock { $0 = pipelines }
      done.leave()
      onReady()
    }
  }

  var ready: Pipelines? { state.withLock { $0 } }

  func wait() -> Pipelines? {
    done.wait()
    return ready
  }

  private static let log = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "dev.orbe", category: "editor-render")

  private static func compile(_ device: MTLDevice) -> Pipelines? {
    do {
      return try makePipelines(device)
    } catch {
      log.fault("シェーダのコンパイルに失敗した: \(String(describing: error), privacy: .public)")
      assertionFailure("シェーダのコンパイルに失敗した: \(error)")
      return nil
    }
  }

  private static func makePipelines(_ device: MTLDevice) throws -> Pipelines {
    let library = try device.makeLibrary(source: Shaders.source, options: nil)
    func pipeline(_ vertex: String, _ fragment: String) throws -> MTLRenderPipelineState {
      let descriptor = MTLRenderPipelineDescriptor()
      descriptor.vertexFunction = library.makeFunction(name: vertex)
      descriptor.fragmentFunction = library.makeFunction(name: fragment)
      let attachment = descriptor.colorAttachments[0]!
      attachment.pixelFormat = .bgra8Unorm
      attachment.isBlendingEnabled = true
      attachment.sourceRGBBlendFactor = .one
      attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
      attachment.sourceAlphaBlendFactor = .one
      attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
      return try device.makeRenderPipelineState(descriptor: descriptor)
    }
    return Pipelines(
      mono: try pipeline("glyph_vertex", "mono_fragment"),
      color: try pipeline("glyph_vertex", "color_fragment"),
      shape: try pipeline("shape_vertex", "shape_fragment"),
      minimap: try pipeline("minimap_vertex", "minimap_fragment"),
      layer: try pipeline("glyph_vertex", "layer_fragment"),
      box: try pipeline("box_vertex", "box_fragment"))
  }
}
