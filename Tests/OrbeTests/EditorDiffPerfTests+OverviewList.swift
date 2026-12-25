import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffPerfTests {
  func testOverviewListScaling() throws {
    let queries = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let scene = try PrFixtures.scene(queriesRoot: queries, in: TestScratch.caseDir)
    defer { scene.cleanup() }
    scene.review.showOverviewThreads()
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1100, height: 800), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.contentView = scene.pane
    defer { window.contentView = nil }
    scene.pane.configure(
      translucency: ChromeTranslucency(), localization: LocalizationStore(language: .ja),
      fontResolver: ChromeFontResolver(), sidebar: EditorSidebarState())
    scene.pane.layoutSubtreeIfNeeded()
    pumpMain(until: { scene.isReady }, timeout: 60, "PR の中身とレビュー・チェックの結果が揃う")
    scene.group.editor.selectScreen(.files)
    scene.group.editor.closeDiff(on: .pullRequest)
    _ = try measureOverviewList(scene, count: 50)
    var measured: [Int: OverviewListTimes] = [:]
    for count in [50, 5_000] {
      measured[count] = try measureOverviewList(scene, count: count)
    }
    guard let small = measured[50], let large = measured[5_000] else { return }
    let difference = { (path: KeyPath<OverviewListTimes, Double>) in
      String(format: "%+.2f", large[keyPath: path] - small[keyPath: path])
    }
    print(
      "PERF overview list 5000 vs 50 open", difference(\.open), "ms step", difference(\.step),
      "ms mark", difference(\.mark), "ms hover", difference(\.hover), "ms glide",
      difference(\.glide), "ms")
  }

  private struct OverviewListTimes {
    var open = 0.0
    var step = 0.0
    var mark = 0.0
    var hover = 0.0
    var glide = 0.0
  }

  private func measureOverviewList(_ scene: PrFixtures.Scene, count: Int) throws
    -> OverviewListTimes
  {
    let pane = scene.pane
    var times = OverviewListTimes()
    var opened: EditorDiffList?
    times.open = try mainTime {
      opened = try scene.openOverviewList(fileCount: count)
      pane.layoutSubtreeIfNeeded()
      pumpMain(
        until: { opened.map(Self.overviewReady) ?? true }, timeout: 60,
        "\(count) files: 見えている区画が出る")
    }.cpu
    let list = try XCTUnwrap(opened, "PR の中身が読めている")
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    let lead = try XCTUnwrap(list.lead as? PrOverviewZone)
    pumpMain(until: { !list.preparingScheduled }, timeout: 60, "\(count) files: 近くを用意し終える")
    list.followMarks { _ in false }

    times.hover = hoverTime(lead, stack)

    let readme = try XCTUnwrap(list.files.last { $0.path == "README.md" })
    times.glide =
      mainTime {
        list.reveal(
          .thread("T_ren", comment: "C_21", highlight: true), in: readme, motion: .editorSmooth)
        pumpMain(
          until: { list.diff(of: readme)?.comments?.zone(thread: "T_ren")?.isHighlighted == true },
          timeout: 60, "\(count) files: スレッドへ送って強調する")
      }.cpu

    var steps: [Double] = []
    for index in 1...20 {
      steps.append(
        mainTime {
          stack.scroll(toSection: AnyHashable(list.files[index]))
          stack.place.flush()
          pumpMain(
            until: { !list.preparingScheduled && Self.overviewReady(list) }, timeout: 60,
            "\(count) files: 近くを用意する")
        }.cpu)
    }
    times.step = Self.median(steps)

    var marks: [Double] = []
    let marked = list.files[3]
    for index in 0..<10 {
      let on = index.isMultiple(of: 2)
      marks.append(mainTime { list.followMarks { on && $0 == marked } }.cpu)
    }
    times.mark = Self.median(marks)
    list.followMarks { _ in false }

    print(
      "PERF overview list", count, "files open cpu", String(format: "%.1f", times.open),
      "ms step p50", String(format: "%.2f", times.step), "ms mark p50",
      String(format: "%.2f", times.mark), "ms hover p50", String(format: "%.2f", times.hover),
      "ms glide", String(format: "%.1f", times.glide), "ms")
    scene.group.editor.selectScreen(.files)
    scene.group.editor.closeDiff(on: .pullRequest)
    return times
  }

  private func hoverTime(_ lead: PrOverviewZone, _ stack: MetalSurfaceStack) -> Double {
    let control = AnyHashable(PrOverviewControl.description)
    let times = (0..<10).map { index in
      mainTime {
        lead.zone(index.isMultiple(of: 2) ? .entered(control) : .exited(control))
        stack.place.flush()
      }.cpu
    }
    return Self.median(times)
  }

  private static func overviewReady(_ list: EditorDiffList) -> Bool {
    let visible = list.stack.visibleSections.compactMap { $0.base as? EditorDiff.Key }
      .filter { !list.isCollapsed($0) }
    return visible.allSatisfy { list.diff(of: $0)?.content == .ready }
      && !list.stack.visibleSections.isEmpty
  }

  private static func median(_ values: [Double]) -> Double {
    let sorted = values.sorted()
    return sorted[sorted.count / 2]
  }
}
