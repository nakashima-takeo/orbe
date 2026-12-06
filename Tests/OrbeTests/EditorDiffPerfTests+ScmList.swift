import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 区分の一覧を本体に出した Changes の、区分の中身が替わるときの計測——本物の git の場（全ファイルを書き換えた「変更」の区分）
/// を窓 1200 の Changes に出し、自動で出た「変更」の一覧（50 ファイルと 5,000 ファイル）で、(a) ファイルの集合が変わらない
/// 区分の中身の差し替え（同じ status から組み直す）、(b) 1 ファイルが抜ける差し替え（1 ファイルをステージする）、(c) 絞り込みの
/// 1 打鍵、を各 5 回測る。記録するのは、起こしてから当て終わり、配置し直すまでの main のスレッドの CPU 時間と、そのうち pane の
/// 追従（`onChangesDidApply`）の CPU 時間の中央値。値は出すだけで、判定しない。
extension EditorDiffPerfTests {
  func testScmListChanges() throws {
    for count in [50, 5_000] {
      try measureScmList(count: count)
    }
  }

  /// `count` ファイル（60 行の本文）をコミットし、全ファイルの 30 行目を書き換えた場。
  private func scmListRepo(count: Int) throws -> (repo: TempGitRepo, paths: [String]) {
    let repo = try TempGitRepo()
    let paths = (0..<count).map { String(format: "f%05d.swift", $0) }
    let lines = (0..<60).map { "let value\($0) = compute(\($0))" }
    var changed = lines
    changed[30] = "let value30 = compute(30) + 1"
    for path in paths { try repo.write(path, lines.joined(separator: "\n") + "\n") }
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "base"]).isSuccess)
    for path in paths { try repo.write(path, changed.joined(separator: "\n") + "\n") }
    return (repo, paths)
  }

  private func measureScmList(count: Int) throws {
    let (repo, paths) = try scmListRepo(count: count)
    let (tab, window) = diffWindow(repo, width: 1200)
    defer {
      tab.group.editor.closeDiff(on: .changes)
      window.orderOut(nil)
      window.contentView = nil
    }
    let pane = tab.group.view.editor
    pane.switchScreen(.changes)
    let scm = pane.scm
    pumpMain(until: { pane.diffList?.files.count == count }, timeout: 60, "\(count): 一覧が出る")
    pane.openScmList(.section(.changes), .browse)
    pumpMain(until: { pane.shownScmList == .section(.changes) }, timeout: 60, "\(count): 変更一覧が出る")

    var applied = 0
    var follows: [Double] = []
    let follow = scm.onChangesDidApply
    scm.onChangesDidApply = { previous, emptied in
      follows.append(self.mainTime { follow(previous, emptied) }.cpu)
      applied += 1
    }
    defer { scm.onChangesDidApply = follow }

    /// `trigger` から、当て終わる（`done` が真になる）まで main を回し、配置し直すまでの main の時間を 5 回測る。
    func measure(_ name: String, _ trigger: (Int) -> Void, done: (Int) -> Bool) {
      var times: [(cpu: Double, wall: Double)] = []
      var paneTimes: [Double] = []
      for index in 0..<5 {
        let before = follows.count
        times.append(
          mainTime {
            trigger(index)
            pumpMain(until: { done(index) }, timeout: 60, "\(count) \(name): 当て終わる")
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            pane.layoutSubtreeIfNeeded()
          })
        paneTimes.append(follows[before...].reduce(0, +))
      }
      reportTimes("scm list \(count) files \(name)", times)
      print(
        "PERF diff scm list", count, "files", name, "pane follow CPU ms",
        paneTimes.map { String(format: "%.2f", $0) }, "median",
        String(format: "%.2f", paneTimes.sorted()[paneTimes.count / 2]))
    }

    measure(
      "(a) same files",
      { _ in
        applied = 0
        scm.statusDidChange()
      }, done: { _ in applied > 0 })
    measure(
      "(b) one file leaves",
      { index in _ = repo.git(["add", paths[index]]) },
      done: { index in pane.diffList?.files.count == count - index - 1 })
    let keystrokes = ["f", "f0", "f00", "f004", "f0049"]
    measure(
      "(c) filter keystroke",
      { index in
        applied = 0
        scm.setFilter(keystrokes[index])
      }, done: { _ in applied > 0 })
  }
}
