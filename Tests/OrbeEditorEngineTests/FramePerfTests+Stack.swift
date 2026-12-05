import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// 面の並びの計測（`FramePerfTests` と同じ場で、`ORBE_EDITOR_PERF=1` のときだけ走る）。並びは区画 5,000（うち面を載せた区画
/// 16、ほかは空き）で、面は 200KB の Swift を分けた本文に、16 行ごとに 10 行を畳んだ差分の構成。場面は、スクロールのコマ・
/// 並びの中の面への打鍵・区画の列の置き直し・画面の外の面の高さが変わるコマ・面を作る時間。関門はスクロールと打鍵の場面と
/// 同じで、区画の列の置き直しは main の CPU 時間の p99 が 1ms 以下、面を作る時間は記録だけ。
extension FramePerfTests {
  /// 区画の数と、面を載せた区画の数。
  private static let stackSections = 5_000
  private static let stackSurfaces = 16

  func testStackScrolling() throws {
    let scene = try makeStackScene()
    let surface = scene.surfaces[0].surface
    for loaded in [false, true] {
      let name = loaded ? "main-load" : "no-load"
      if loaded { startLoad() }
      reset(surface)
      let main = (runDrag([surface], seconds: 3, speed: 2400) + runFlick(surface, peak: 6000))
        .sorted()
      waitUntilIdle(surface)
      report("stack", name, totals(surface))
      print(
        "PERF-FRAMES stack", name, "scroll event main CPU p50", Self.ms(Self.quantile(main, 0.5)),
        "p99", Self.ms(Self.quantile(main, 0.99)))
      load?.invalidate()
      load = nil
    }
    withExtendedLifetime(scene) {}
  }

  func testTypingInAStackedSurface() throws {
    let scene = try makeStackScene()
    let opened = scene.surfaces[0]
    scene.stack.keySurface = opened.surface
    _ = gateStrokes(opened, scenario: "stack typing", label: "stack", stroke: Self.type)
    withExtendedLifetime(scene) {}
  }

  /// 空きの区画 1 つを面に替える・面の区画 1 つを空きに替える、を交互に繰り返し、置き直し 1 回の main の CPU 時間を測る。
  func testReplacingStackSections() throws {
    let scene = try makeStackScene()
    let spare = try openForStack(Self.swiftSource(bytes: 20_000))
    let index = Self.stackSections / 2 + 1
    var durations: [Double] = []
    for k in 0..<60 {
      var sections = scene.sections
      if k % 2 == 0 {
        sections[index] = StackSection(id: sections[index].id, body: .surface(spare.surface))
      }
      let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
      scene.stack.setSections(sections, layout: StackLayout())
      durations.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e9)
      RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
    let sorted = durations.sorted()
    print(
      "PERF-FRAMES stack replace sections main CPU p50", Self.ms(Self.quantile(sorted, 0.5)), "p99",
      Self.ms(Self.quantile(sorted, 0.99)), "max", Self.ms((sorted.last ?? 0) * 1000))
    XCTAssertLessThanOrEqual(Self.quantile(sorted, 0.99), 1, "区画の列の置き直し 1 回の main の仕事")
    withExtendedLifetime((scene, spare)) {}
  }

  /// スクロールの間に、載っているが見えていない面の畳みを 100ms ごとに開く・畳む。
  func testOffscreenSurfaceHeightChangeWhileScrolling() throws {
    let scene = try makeStackScene()
    let surface = scene.surfaces[0].surface
    let hidden = scene.surfaces[Self.stackSurfaces - 1]
    let folds = Self.stackFolds(lineCount: hidden.document.text.lineCount)
    var opened = false
    let timer = Timer(timeInterval: 0.1, repeats: true) { _ in
      MainActor.assumeIsolated {
        opened.toggle()
        hidden.surface.setRows(SurfaceRows(folds: opened ? [] : folds))
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    reset(surface)
    runDrag([surface], seconds: 3, speed: 2400)
    timer.invalidate()
    waitUntilIdle(surface)
    report("stack", "offscreen height change", totals(surface))
    withExtendedLifetime(scene) {}
  }

  /// 面を作る時間（view を作らない面。記録だけ）。
  func testCreatingSurfaces() throws {
    var durations: [Double] = []
    var surfaces: [MetalTextSurface] = []
    for _ in 0..<Self.stackSurfaces {
      let began = CACurrentMediaTime()
      surfaces.append(MetalTextSurface(style: Self.style(), omittedLabel: { "+\($0)" }))
      durations.append(CACurrentMediaTime() - began)
    }
    let sorted = durations.sorted()
    print(
      "PERF-FRAMES stack create surface p50", Self.ms(Self.quantile(sorted, 0.5)), "max",
      Self.ms((sorted.last ?? 0) * 1000))
    withExtendedLifetime(surfaces) {}
  }

  /// 16 行ごとに 10 行の畳み。
  private static func stackFolds(lineCount: Int) -> [Range<Int>] {
    stride(from: 3, to: lineCount - 13, by: 16).map { $0..<($0 + 10) }
  }

  /// 並びの場面——並びと、載せた面と、置いた区画の列。
  struct StackScene {
    let stack: MetalSurfaceStack
    let surfaces: [Opened]
    let sections: [StackSection]
  }

  /// 区画 5,000 の並びを作り、描画スレッドを計測の刻みに結ぶ。面の区画は列に等しい間隔で置き、先頭の区画は面にする。
  private func makeStackScene() throws -> StackScene {
    let size = CGSize(width: 800, height: 600)
    let lines = Self.swiftSource(bytes: 200_000).components(separatedBy: "\n")
    let chunk = lines.count / Self.stackSurfaces
    var presentation = Self.diffPresentation(columns: 2)
    presentation.foldBand = Self.foldBand(labeled: true)
    let surfaces = try (0..<Self.stackSurfaces).map { index in
      let text = lines[(index * chunk)..<((index + 1) * chunk)].joined(separator: "\n")
      let opened = try open(text, size: size, placed: false)
      opened.surface.setPresentation(
        presentation,
        rows: SurfaceRows(folds: Self.stackFolds(lineCount: opened.document.text.lineCount)))
      return opened
    }
    let every = Self.stackSections / Self.stackSurfaces
    let sections = (0..<Self.stackSections).map { index in
      index % every == 0 && index / every < Self.stackSurfaces
        ? StackSection(id: index, body: .surface(surfaces[index / every].surface))
        : StackSection(id: index, body: .space(estimatedHeight: 40))
    }
    let stack = MetalSurfaceStack(style: Self.style(), overview: .thumbs)
    stack.view.appearance = NSAppearance(named: .darkAqua)
    stack.viewStateDidChange(
      size: size, scale: 2, space: FrameMaterial.defaultSpace, visible: true)
    stack.setSections(sections, layout: StackLayout())
    driver.bind(stack.place.id)
    let id = stack.place.id
    RenderThread.shared.performAndWait { $0.place(id)?.recorder.keepsTotals = true }
    waitUntilIdle(surfaces[0].surface)
    print("PERF-FRAMES stack sections", sections.count, "surfaces", surfaces.count)
    return StackScene(stack: stack, surfaces: surfaces, sections: sections)
  }
}
