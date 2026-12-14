import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 概要の一覧の計測——fixture の PR（`PrFixtures`。未解決のスレッドの付いた概要の見本）の、先頭に概
/// 要の絵の区画を置いた 50 区画と 5,000 区画の一覧（足りない分は、一覧の前の方にどれも同じ 60 行の本
/// 文の偽のファイルを足す。PR の全変更ファイルは終わりの方）を、幅 1100 の窓の PR の画面に開く。記
/// 録するのは main のスレッドの CPU 時間——開く 1 回（見えている区画が出るまで）、スクロールの 1 歩
/// （区画 1 つぶん）の中央値、1 ファイルの確認済みの印を変えて畳みを追従させる 1 回の中央値、概要の
/// 絵をホバーで描き直す 1 回の中央値、先頭から終わりのファイルのスレッドへなめらかに送って強調が出
/// るまでの 1 回。初めて開くときだけの準備が記録に入らないよう、初めに 50 区画を 1 回、
/// 慣らしとして測って捨てる。
/// 5,000 と 50 の差を出すだけで、判定しない。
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

  /// 概要の一覧の 1 つの大きさで測った main のスレッドの CPU 時間（ms）。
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

  /// 概要の「説明を表示」にポインタを出し入れして、絵を描き直して出す 1 回の main のスレッドの CPU 時間（ms）の中央値。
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

  /// 見えている区画（絵の区画を除く）の差分が全部出ている。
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
