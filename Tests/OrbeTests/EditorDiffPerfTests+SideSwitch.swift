import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// diff の見せ方が替わる 1 回・diff から Files の同じ文書へ戻る 1 回・変更ファイルの一覧で次のファイルへ移る 1 回の main の
/// スレッドの CPU 時間（壁時計は参考。`testOpeningAWorkingTreeDiff` と同じ測り方）。本文は `testOpeningASideBySideDiff` と
/// 同じ（→ `sideDiffRepo`）。記録して、基準と比べる。
extension EditorDiffPerfTests {
  /// 並列で開いた diff の窓の幅を、本体の幅が並列の境の値の下（窓 1200。インライン）へ・上（窓 1400。並列）へ 1 回ずつ
  /// 変える 1 回と、並列の diff から Files の同じ文書へ画面を替える 1 回を、3 回ずつ測る（消したファイルは Files に無い）。
  func testSwitchingASideBySideDiff() throws {
    let (repo, files) = try sideDiffRepo()
    let (tab, window) = diffWindow(repo, width: 1400)
    defer {
      window.orderOut(nil)
      window.contentView = nil
    }
    let session = tab.group.editor
    for file in files {
      let path = file.path
      let name = "switch side \(file.label)"
      let document = path == "gone.swift" ? nil : try session.open(repo.url(path), as: .pinned)
      let diff = try session.openDiff(
        EditorDiff.Key(root: repo.root, path: path, kind: .workingTree), keeping: nil)
      settle(diff, name)
      if let document { XCTAssertTrue(pumpUntilCaughtUp(document)) }
      var toInline: [(cpu: Double, wall: Double)] = []
      var toSide: [(cpu: Double, wall: Double)] = []
      var toFiles: [(cpu: Double, wall: Double)] = []
      for _ in 0..<3 {
        toInline.append(mainTime { resize(window, width: 1200, diff, name) })
        XCTAssertEqual(diff.presented, .inline, "\(name): 前提: インラインになる")
        toSide.append(mainTime { resize(window, width: 1400, diff, name) })
        XCTAssertEqual(diff.presented, .side, "\(name): 前提: 並列になる")
        guard let document else { continue }
        toFiles.append(
          mainTime {
            session.selectScreen(.files)
            window.contentView?.layoutSubtreeIfNeeded()
            (document.surface as? MetalTextSurface)?.flush()
          })
        XCTAssertTrue(document.surface.placeView.window === window, "\(name): 前提: Files に文書が出る")
        XCTAssertTrue(pumpUntilCaughtUp(document))
        session.selectScreen(.changes)
        window.contentView?.layoutSubtreeIfNeeded()
        settle(diff, name)
      }
      reportTimes("\(name) to inline", toInline)
      reportTimes("\(name) to side", toSide)
      if !toFiles.isEmpty { reportTimes("\(name) to files", toFiles) }
      session.closeDiff(on: .changes)
      if let document { session.close(document.url) }
    }
  }

  /// 2 つのファイル（1MB の Swift と、1 行が数千字の日本語の段落）の作業ツリー diff を、交互に 6 回開き直す 1 回（前の diff を
  /// 外す分を含む）——並列（窓 1400）とインライン（窓 1200）で、前のファイルの文書が開いている文書の列に在るとき（先に
  /// Files の列に開いておく）と無いとき。
  func testMovingToTheNextFileOfADiff() throws {
    let (repo, _) = try sideDiffRepo()
    let paths = ["big.swift", "big.md"]
    for (mode, width) in [(EditorDiff.Mode.side, CGFloat(1400)), (.inline, 1200)] {
      for listed in [false, true] {
        let name = "next file \(mode) \(listed ? "listed" : "unlisted")"
        let (tab, window) = diffWindow(repo, width: width)
        let session = tab.group.editor
        if listed {
          for path in paths { try session.open(repo.url(path), as: .pinned) }
        }
        let key = { (k: Int) in
          EditorDiff.Key(root: repo.root, path: paths[k % 2], kind: .workingTree)
        }
        settle(try session.openDiff(key(0), keeping: nil), name)
        var times: [(cpu: Double, wall: Double)] = []
        for k in 1...6 {
          times.append(try mainTime { settle(try session.openDiff(key(k), keeping: nil), name) })
          XCTAssertEqual(session.diff(on: .changes)?.presented, mode, "\(name): 前提: 見せ方")
          if let document = session.diff(on: .changes)?.document {
            XCTAssertTrue(pumpUntilCaughtUp(document))
          }
        }
        reportTimes(name, times)
        session.closeDiff(on: .changes)
        window.orderOut(nil)
        window.contentView = nil
      }
    }
  }

  /// 窓の幅を `width` にして配置し（本体の幅が変わり、見せ方が決まり直す）、diff `diff` が並びを出し終えるまで main を回す。
  private func resize(_ window: NSWindow, width: CGFloat, _ diff: EditorDiff, _ name: String) {
    window.setContentSize(NSSize(width: width, height: window.frame.height))
    window.contentView?.layoutSubtreeIfNeeded()
    settle(diff, name)
  }
}
