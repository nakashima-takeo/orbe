import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffPerfTests {
  private struct ListTimes {
    var open: Double
    var step: Double
    var setFiles: Double

    func fastest(_ other: ListTimes) -> ListTimes {
      ListTimes(
        open: min(open, other.open), step: min(step, other.step),
        setFiles: min(setFiles, other.setFiles))
    }
  }

  func testDiffListScaling() throws {
    let repo = try TempGitRepo()
    try repo.write("changed.txt", "changed\n")
    let (tab, window) = diffWindow(repo, width: 1200)
    defer {
      tab.group.editor.closeDiff(on: .changes)
      window.orderOut(nil)
      window.contentView = nil
    }
    let pane = tab.group.view.editor
    pane.switchScreen(.changes)
    pumpMain(
      until: { !pane.scm.changesArePending && pane.diffList != nil }, timeout: 60,
      "前提: Changes が変更 1 件を読み、既定の一覧を出す")
    let warm = try openList(tab, repo, count: 5)
    tab.group.editor.closeDiff(on: .changes)
    withExtendedLifetime(warm) {}
    for count in [50, 5_000] {
      try checkPreparedBound(tab, repo, count: count)
    }
    var fastest: [Int: ListTimes] = [:]
    for round in 0..<3 {
      for count in round % 2 == 0 ? [50, 5_000] : [5_000, 50] {
        let times = try measureList(tab, repo, count: count)
        fastest[count] = fastest[count]?.fastest(times) ?? times
      }
    }
    let small = try XCTUnwrap(fastest[50])
    let large = try XCTUnwrap(fastest[5_000])
    let format = { (value: Double) in String(format: "%.2f", value) }
    print(
      "PERF diff list 5000 vs 50 open +", format(large.open - small.open), "ms (gate 8) step +",
      format(large.step - small.step), "ms (gate 1) setFiles +",
      format(large.setFiles - small.setFiles), "ms (gate 8)")
    XCTAssertLessThanOrEqual(large.open - small.open, 8, "一覧を開く 1 回の、ファイル数に比例する仕事")
    XCTAssertLessThanOrEqual(large.step - small.step, 1, "スクロールの 1 歩の、ファイル数に比例する仕事")
    XCTAssertLessThanOrEqual(
      large.setFiles - small.setFiles, 8, "1 ファイルが抜ける集合の差し替え 1 回の、ファイル数に比例する仕事")
  }

  private struct OpenedList {
    let list: EditorDiffList
    let stack: MetalSurfaceStack
    let keys: [EditorDiff.Key]
    let cpu: Double
    let wall: Double
  }

  private func openList(_ tab: WorkspaceTab, _ repo: TempGitRepo, count: Int) throws -> OpenedList {
    let editor = tab.group.editor
    let pane = tab.group.view.editor
    editor.selectScreen(.changes)
    let previous = editor.heldDiffList(in: .changes)?.list
    editor.setHeldList(nil, in: .changes)
    previous?.close()
    let keys = (0..<count).map {
      EditorDiff.Key(root: repo.root, path: String(format: "f%05d.swift", $0), kind: .staged)
    }
    let surfaces = editor.surfaces
    let texts = ListPerfSource.sample
    var opened: EditorDiffList?
    let open = try mainTime {
      let list = try EditorDiffList(
        shape: .files, files: keys, surfaces: surfaces,
        documentStack: { editor.documentStack(of: $0) },
        makeDiff: { key in
          EditorDiff(id: key, source: ListPerfSource(texts), surfaces: surfaces)
        })
      editor.setHeldList((.section(.staged), list), in: .changes)
      editor.onChange?()
      pane.layoutSubtreeIfNeeded()
      pumpMain(until: { Self.visibleReady(list) }, timeout: 60, "\(count) files: 見えている区画が出る")
      opened = list
    }
    let list = try XCTUnwrap(opened)
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    pumpMain(until: { !list.preparingScheduled }, timeout: 60, "\(count) files: 近くを用意し終える")
    return OpenedList(list: list, stack: stack, keys: keys, cpu: open.cpu, wall: open.wall)
  }

  private func measureList(_ tab: WorkspaceTab, _ repo: TempGitRepo, count: Int) throws
    -> ListTimes
  {
    let opened = try openList(tab, repo, count: count)
    let (list, stack, keys) = (opened.list, opened.stack, opened.keys)
    var steps: [Double] = []
    for index in 1...min(20, count - 1) {
      steps.append(mainTime { Self.move(list, stack, to: keys[index]) }.cpu)
    }
    let dropped = Array(keys.dropLast())
    var replaces: [Double] = []
    for _ in 0..<5 {
      replaces.append(
        mainTime {
          list.setFiles(dropped)
          stack.place.flush()
        }.cpu)
      pumpMain(until: { !list.preparingScheduled }, timeout: 60, "\(count) files: 抜けた後を用意する")
      list.setFiles(keys)
      stack.place.flush()
      pumpMain(until: { !list.preparingScheduled }, timeout: 60, "\(count) files: 戻した後を用意する")
    }
    let step = steps.sorted()[steps.count / 2]
    let replace = replaces.sorted()[replaces.count / 2]
    print(
      "PERF diff list", count, "files open cpu", String(format: "%.1f", opened.cpu), "ms wall",
      String(format: "%.1f", opened.wall), "ms step cpu p50", String(format: "%.2f", step),
      "ms max", String(format: "%.2f", steps.max() ?? 0), "ms setFiles cpu p50",
      String(format: "%.2f", replace), "ms")
    tab.group.editor.closeDiff(on: .changes)
    return ListTimes(open: opened.cpu, step: step, setFiles: replace)
  }

  private func checkPreparedBound(_ tab: WorkspaceTab, _ repo: TempGitRepo, count: Int) throws {
    let opened = try openList(tab, repo, count: count)
    let (list, stack, keys) = (opened.list, opened.stack, opened.keys)
    var most = 0
    let gap = max(1, count / 50)
    let walk = Array(stride(from: 0, to: count, by: gap)) + [count - 1]
    for (step, index) in walk.enumerated() {
      Self.move(list, stack, to: keys[index])
      if step % 5 == 0, let key = Self.firstVisible(list), let diff = list.diff(of: key),
        let surface = diff.shownSurfaces.first
      {
        diff.surface(surface, didPressFold: 0)
        stack.place.flush()
        pumpMain(until: { !list.preparingScheduled }, timeout: 60, "帯を開いた後の近くを用意する")
      }
      most = max(most, list.prepared.count)
      XCTAssertLessThanOrEqual(
        list.prepared.count, stack.nearbySections.count + 2,
        "\(count) files: 区画 \(index) で用意している差分の数")
    }
    print("PERF diff list", count, "files prepared max", most)
    tab.group.editor.closeDiff(on: .changes)
  }

  private static func move(
    _ list: EditorDiffList, _ stack: MetalSurfaceStack, to key: EditorDiff.Key
  ) {
    stack.scroll(toSection: AnyHashable(key))
    stack.place.flush()
    pumpMain(until: { !list.preparingScheduled && visibleReady(list) }, timeout: 60, "近くを用意する")
  }

  private static func visibleReady(_ list: EditorDiffList) -> Bool {
    let visible = list.stack.visibleSections.compactMap { $0.base as? EditorDiff.Key }
    return !visible.isEmpty && visible.allSatisfy { list.diff(of: $0)?.content == .ready }
  }

  private static func firstVisible(_ list: EditorDiffList) -> EditorDiff.Key? {
    list.stack.visibleSections.first?.base as? EditorDiff.Key
  }
}
