import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 一覧の差分の並びの計測——差分 1 つを作る関数を差し替え、偽の出どころ（両側とも 60 行の版の本文で、30 行目を書き換えた
/// もの）で作った 50 ファイルと 5,000 ファイルの一覧を、窓 1200（インライン）の Changes の本体に開く。測るのは、開く 1 回
/// （並びを作って見せ、見えている区画の差分が出るまで）、スクロールの 1 歩（区画 1 つぶん進み、近くの区画を用意し直し終える
/// まで）、ファイルの集合が変わる 1 回（1 ファイルが抜けた列へ替えて出すまで）の main のスレッドの CPU 時間。最初の面を作る
/// 仕事は小さな一覧を 1 回開いて閉じて済ませ、50 ファイルと 5,000 ファイルを同じプロセスの中で交互に数回測り、回の最小どうしを
/// 比べる。関門は、5,000 ファイルの値が 50 ファイルの値に対して、開く 1 回は + 8ms 以内、1 歩は + 1ms 以内、集合が変わる 1 回は
/// + 8ms 以内。測る回とは別にファイル数ごとに 1 回、5,000 ファイルの一覧を端から端までスクロールする間（途中で見えている区画の
/// 帯を開いても）、用意している差分の数が、近くの区画の数 + キーの行き先の区画 + 見せる頼みの宛先の区画を超えないことを確かめる。
/// Changes の画面は変更が 1 件も無いと保持した一覧を閉じるので、作業ツリーに変更 1 件を置いて読ませてから一覧を開く。
extension EditorDiffPerfTests {
  /// 一覧 1 つを測った値（ms）——開く 1 回、1 歩の中央値、集合が変わる 1 回の中央値。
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

  /// 開いた一覧——一覧・並び・ファイルの識別の列・開く 1 回の main の CPU 時間（ms）。
  private struct OpenedList {
    let list: EditorDiffList
    let stack: MetalSurfaceStack
    let keys: [EditorDiff.Key]
    let cpu: Double
    let wall: Double
  }

  /// `count` ファイルの一覧を開き、見えている区画の差分が出て近くを用意し終えるまで main を回す。前に保持していた一覧
  /// （閉じた後に Changes が出し直した既定の一覧）は、測る前に手放す。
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

  /// `count` ファイルの一覧を開いて、開く 1 回・1 歩・集合が変わる 1 回の main の CPU 時間（ms）を返す。1 歩は先頭から 20 歩
  /// 送った中央値、集合が変わる 1 回は末尾のファイルが抜けた列へ替えて出す 1 回（間に元の列へ戻す）を 5 回測った中央値。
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

  /// `count` ファイルの一覧を開き、全部の区画を 1 歩ずつではなく約 50 か所に分けて端まで送り、送るたびに（5 か所ごとに
  /// 見えている区画の帯を開いて）用意している差分の数を上限と比べる。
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

  /// 並びの頭を区画 `key` の頭へ送り、近くの区画を用意し直し終えるまで main を回す。
  private static func move(
    _ list: EditorDiffList, _ stack: MetalSurfaceStack, to key: EditorDiff.Key
  ) {
    stack.scroll(toSection: AnyHashable(key))
    stack.place.flush()
    pumpMain(until: { !list.preparingScheduled && visibleReady(list) }, timeout: 60, "近くを用意する")
  }

  /// 見えている区画の差分が全部出ている。
  private static func visibleReady(_ list: EditorDiffList) -> Bool {
    let visible = list.stack.visibleSections.compactMap { $0.base as? EditorDiff.Key }
    return !visible.isEmpty && visible.allSatisfy { list.diff(of: $0)?.content == .ready }
  }

  private static func firstVisible(_ list: EditorDiffList) -> EditorDiff.Key? {
    list.stack.visibleSections.first?.base as? EditorDiff.Key
  }
}
