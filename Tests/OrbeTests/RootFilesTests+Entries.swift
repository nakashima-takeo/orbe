import OrbeTestSupport
import XCTest

@testable import Orbe

/// 改名と新規作成は、外で同時にできたファイルを消さない。壊れると、利用者がほかの道具で作ったばかりのファイルが失われる。
extension RootFilesTests {
  /// 同じ名前のファイルが同時に外でできたら、その中身が残る。重なる時を選べないので、繰り返す。
  func testAFileCreatedOutsideAtTheSameMomentIsKept() throws {
    let dir = TestScratch.caseDir
    let files = RootFiles(root: dir.path)
    let from = dir.appendingPathComponent("from")
    for n in 0..<1000 {
      let to = dir.appendingPathComponent("to-\(n)")
      let renames = n.isMultiple(of: 2)
      if renames { try Data().write(to: from) }
      let started = DispatchSemaphore(value: 0)
      let ended = DispatchSemaphore(value: 0)
      nonisolated(unsafe) var created = false
      DispatchQueue.global(qos: .userInteractive).async {
        started.signal()
        created = (try? Data("outside".utf8).write(to: to, options: .withoutOverwriting)) != nil
        ended.signal()
      }
      started.wait()
      if renames {
        try? RootFiles.move(PathMove(renaming: from.path, to: to.lastPathComponent))
      } else {
        try? files.createFile(at: to)
      }
      ended.wait()
      guard created else { continue }
      XCTAssertEqual(try Data(contentsOf: to), Data("outside".utf8), renames ? "改名" : "新規作成")
    }
  }
}
