import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 一覧の差分の並びの計測——差分 1 つを作る関数を差し替え、偽の出どころ（両側とも 60 行の版の本文で、30 行目を書き換えた
/// もの）で作った 50 ファイルと 5,000 ファイルの一覧を、窓 1200（インライン）の Changes の本体に開く。記録するのは、開く 1 回
/// （並びを作って見せ、見えている区画の差分が出るまで）の main のスレッドの CPU 時間と、スクロールの 1 歩（区画 1 つぶん
/// 進み、近くの区画を用意し直し終えるまで）の main のスレッドの CPU 時間の中央値。目標（5,000 ファイルの値が、50 ファイルの値に
/// 対して、開く 1 回は + 4ms 以内、1 歩は + 1ms 以内）は比べた値を出すだけで、判定しない。確かめるのは、5,000 ファイルの一覧を
/// 端から端までスクロールする間（途中で見えている区画の帯を開いても）、用意している差分の数が、近くの区画の数 + キーの行き先の
/// 区画 + 見せる頼みの宛先の区画を超えないこと。
extension EditorDiffPerfTests {
  func testDiffListScaling() throws {
    let repo = try TempGitRepo()
    let (tab, window) = diffWindow(repo, width: 1200)
    defer {
      tab.group.editor.closeDiff(on: .changes)
      window.orderOut(nil)
      window.contentView = nil
    }
    var measured: [Int: (open: Double, step: Double)] = [:]
    for count in [50, 5_000] {
      measured[count] = try measureList(tab, repo, count: count)
    }
    guard let small = measured[50], let large = measured[5_000] else { return }
    print(
      "PERF diff list 5000 vs 50 open +", String(format: "%.2f", large.open - small.open),
      "ms (target 4) step +", String(format: "%.2f", large.step - small.step), "ms (target 1)")
  }

  /// `count` ファイルの一覧を開いて、開く 1 回と 1 歩の main の CPU 時間（ms）を返す。続けて、全部の区画を 1 歩ずつではなく
  /// 約 50 か所に分けて端まで送り、送るたびに（5 か所ごとに見えている区画の帯を開いて）用意している差分の数を上限と比べる。
  private func measureList(_ tab: TerminalTab, _ repo: TempGitRepo, count: Int) throws -> (
    open: Double, step: Double
  ) {
    let editor = tab.group.editor
    let pane = tab.group.view.editor
    editor.selectScreen(.changes)
    let keys = (0..<count).map {
      EditorDiff.Key(root: repo.root, path: String(format: "f%05d.swift", $0), kind: .staged)
    }
    let surfaces = editor.surfaces
    let texts = Self.listTexts
    var opened: EditorDiffList?
    let open = try mainTime {
      let list = try EditorDiffList(
        shape: .files, files: keys, surfaces: surfaces,
        documentStack: { editor.documentStack(of: $0) },
        makeDiff: { key in
          EditorDiff(id: key, source: ListPerfSource(texts), surfaces: surfaces)
        })
      editor.changesHeldList = (.section(.staged), list)
      editor.onChange?()
      pane.layoutSubtreeIfNeeded()
      pumpMain(until: { Self.visibleReady(list) }, timeout: 60, "\(count) files: 見えている区画が出る")
      opened = list
    }
    let list = try XCTUnwrap(opened)
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    pumpMain(until: { !list.preparingScheduled }, timeout: 60, "\(count) files: 近くを用意し終える")

    var steps: [Double] = []
    for index in 1...min(20, count - 1) {
      steps.append(try mainTime { Self.move(list, stack, to: keys[index]) }.cpu)
    }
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
    let sorted = steps.sorted()
    let step = sorted[sorted.count / 2]
    print(
      "PERF diff list", count, "files open cpu", String(format: "%.1f", open.cpu), "ms wall",
      String(format: "%.1f", open.wall), "ms step cpu p50", String(format: "%.2f", step), "ms max",
      String(format: "%.2f", sorted.last ?? 0), "ms prepared max", most)
    editor.closeDiff(on: .changes)
    return (open.cpu, step)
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

  /// 一覧の区画の両側——60 行の本文と、その 30 行目を書き換えたもの。
  private static let listTexts: EditorDiff.SideTexts = {
    let lines = (0..<60).map { "let value\($0) = compute(\($0))" }
    var changed = lines
    changed[30] = "let value30 = compute(30) + 1"
    return EditorDiff.SideTexts(
      old: lines.joined(separator: "\n") + "\n", new: changed.joined(separator: "\n") + "\n")
  }()
}

/// 両側とも決まった版の本文を返す出どころ（git を読まない）。
@MainActor
private final class ListPerfSource: EditorDiffSource {
  var onChange: ((EditorDiff.SourceChange) -> Void)?
  private let texts: EditorDiff.SideTexts

  init(_ texts: EditorDiff.SideTexts) {
    self.texts = texts
  }

  func resolve() -> EditorDiff.Resolution { .revisions(texts) }

  var isCaughtUp: Bool { true }
}
