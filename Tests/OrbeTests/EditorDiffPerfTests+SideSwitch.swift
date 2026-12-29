import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffPerfTests {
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
        EditorDiff.Key(root: repo.root, path: path, kind: .workingTree))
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
      if let document { session.close([document.url]) }
    }
  }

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
        settle(try session.openDiff(key(0)), name)
        var times: [(cpu: Double, wall: Double)] = []
        for k in 1...6 {
          times.append(try mainTime { settle(try session.openDiff(key(k)), name) })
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

  private func resize(_ window: NSWindow, width: CGFloat, _ diff: EditorDiff, _ name: String) {
    window.setContentSize(NSSize(width: width, height: window.frame.height))
    window.contentView?.layoutSubtreeIfNeeded()
    settle(diff, name)
  }
}
