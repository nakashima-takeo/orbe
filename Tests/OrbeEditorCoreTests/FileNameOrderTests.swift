import Foundation
import XCTest

@testable import OrbeEditorCore

final class FileNameOrderTests: XCTestCase {
  private func sorted(_ names: [String]) -> [String] {
    names.sorted(by: FileNameOrder.precedes)
  }

  func testNumbersCompareAsNumbersAndCaseAndAccentsAreIgnored() {
    XCTAssertEqual(sorted(["file10", "file2", "File1"]), ["File1", "file2", "file10"])
    XCTAssertEqual(sorted(["b", "Äpfel", "a"]), ["a", "Äpfel", "b"])
  }

  func testNamesThatLookTheSameStillHaveAFixedOrder() {
    for (a, b) in [("a", "A"), ("foo1", "foo01")] {
      let forward = FileNameOrder.compare(a, b)
      XCTAssertNotEqual(forward, .orderedSame, "\(a) / \(b)")
      XCTAssertEqual(FileNameOrder.compare(b, a).rawValue, -forward.rawValue, "\(a) / \(b)")
    }
  }

  private func sortedPaths(_ paths: [String]) -> [String] {
    paths.map { ($0, FileNameOrder.PathKey($0)) }
      .sorted { FileNameOrder.comparePaths($0.1, $1.1) == .orderedAscending }
      .map(\.0)
  }

  func testPathsCompareByComponentWithFilesBeforeFolders() {
    XCTAssertEqual(
      sortedPaths([
        "src/b.swift", "z.txt", "src/a/x.swift", "a-b/y", "a/y", "src/a10.swift", "src/a2.swift",
      ]),
      ["z.txt", "a/y", "a-b/y", "src/a2.swift", "src/a10.swift", "src/b.swift", "src/a/x.swift"])
  }
}
