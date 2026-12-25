import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

extension FramePerfTests {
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

  func testStackScrollingUnderThePointer() throws {
    let scene = try makeStackScene(pointer: CGPoint(x: 400, y: 300))
    let surface = scene.surfaces[0].surface
    reset(surface)
    let main = (runDrag([surface], seconds: 3, speed: 2400) + runFlick(surface, peak: 6000))
      .sorted()
    waitUntilIdle(surface)
    report("stack pointer", "no-load", totals(surface))
    print(
      "PERF-FRAMES stack pointer scroll event main CPU p50", Self.ms(Self.quantile(main, 0.5)),
      "p99", Self.ms(Self.quantile(main, 0.99)))
    withExtendedLifetime(scene) {}
  }

  func testReplacingStackSections() throws {
    let scene = try makeStackScene()
    let spare = try openForStack(Self.swiftSource(bytes: 20_000))
    let index = Self.stackSections / 2 + 1
    let original = scene.sections[index]
    let replace = { (k: Int) in
      let body: StackSection.Body =
        k % 2 == 0 ? .surface(spare.surface) : .space(estimatedHeight: 40)
      scene.stack.updateSections(
        [StackSection(id: original.id, header: original.header, body: body)], layout: StackLayout())
    }
    for k in 0..<2 {
      replace(k)
      scene.stack.place.flush()
    }
    let updates = measureStackChanges(scene, replace)
    print(
      "PERF-FRAMES stack update sections main CPU p50", Self.ms(Self.quantile(updates, 0.5)), "p99",
      Self.ms(Self.quantile(updates, 0.99)), "max", Self.ms((updates.last ?? 0) * 1000))
    var dropped = scene.sections
    dropped.remove(at: index)
    let lists = measureStackChanges(scene) { k in
      scene.stack.setSections(k % 2 == 0 ? dropped : scene.sections, layout: StackLayout())
    }
    print(
      "PERF-FRAMES stack set sections main CPU p50", Self.ms(Self.quantile(lists, 0.5)), "p99",
      Self.ms(Self.quantile(lists, 0.99)), "max", Self.ms((lists.last ?? 0) * 1000))
    XCTAssertLessThanOrEqual(
      Self.quantile(updates, 0.99), 1, "区画 1 つを id で置き直して出す 1 回の main の仕事の p99")
    XCTAssertLessThanOrEqual(
      Self.quantile(lists, 0.5), 4, "区画の列を丸ごと置いて出す 1 回の main の仕事の中央値")
    withExtendedLifetime((scene, spare)) {}
  }

  private func measureStackChanges(_ scene: StackScene, _ change: (Int) -> Void) -> [Double] {
    var durations: [Double] = []
    for k in 0..<60 {
      let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
      change(k)
      scene.stack.place.flush()
      durations.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e9)
      RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
    scene.stack.setSections(scene.sections, layout: StackLayout())
    scene.stack.place.flush()
    return durations.sorted()
  }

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

  private static func stackFolds(lineCount: Int) -> [Range<Int>] {
    stride(from: 3, to: lineCount - 13, by: 16).map { $0..<($0 + 10) }
  }

  struct StackScene {
    let stack: MetalSurfaceStack
    let surfaces: [Opened]
    let sections: [StackSection]
  }

  private func makeStackScene(pointer: CGPoint? = nil) throws -> StackScene {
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
      let id = AnyHashable(StackSceneKey(index: index))
      let header = StackSection.Header(zone: StackHeaderZone(index: index), height: 32)
      return index % every == 0 && index / every < Self.stackSurfaces
        ? StackSection(id: id, header: header, body: .surface(surfaces[index / every].surface))
        : StackSection(id: id, header: header, body: .space(estimatedHeight: 40))
    }
    let stack = MetalSurfaceStack(style: Self.style(), overview: .thumbs)
    stack.view.appearance = NSAppearance(named: .darkAqua)
    if let pointer {
      let window = PointerWindow(
        contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.answersAsKey = true
      window.contentView = stack.place.view
      window.pointer = stack.place.view.convert(pointer, to: nil)
      pointerWindows.append(window)
    }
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

private struct StackSceneKey: Hashable {
  let root: String
  let path: String
  let kind: Int

  init(index: Int) {
    var root = "/Users/perf/work/repository"
    var path = String(format: "Sources/Module%02d/Feature/File%05d.swift", index % 37, index)
    root.makeContiguousUTF8()
    path.makeContiguousUTF8()
    self.root = root
    self.path = path
    kind = index % 3
  }
}

@MainActor
private final class StackHeaderZone: SurfaceZone {
  let index: Int

  init(index: Int) {
    self.index = index
  }

  func picture(width: CGFloat) -> ZonePicture {
    let label = ZoneText.laid(
      "path", ThreadZone.content(String(format: "Sources/Feature/File%05d.swift", index)),
      origin: CGPoint(x: 28, y: 21))
    return ZonePicture.single(
      height: 32,
      elements: [
        .box(ZoneBox(frame: CGRect(x: 0, y: 0, width: width, height: 32), fill: .darkGray)),
        .button(ZoneButton(id: "fold", frame: CGRect(x: 4, y: 6, width: 20, height: 20))),
      ],
      texts: [label])
  }

  func zone(_ event: ZoneEvent) {}
}
