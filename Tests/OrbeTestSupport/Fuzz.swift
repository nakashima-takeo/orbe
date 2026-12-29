import Foundation
import XCTest

public enum Fuzz {
  public static func skipFullScaleIfExcluded() throws {
    try XCTSkipIf(
      ProcessInfo.processInfo.environment["ORBE_SKIP_LONG_FUZZ"] == "1",
      "ORBE_SKIP_LONG_FUZZ=1 で飛ばす")
  }

  public static func step(
    _ test: XCTestCase, _ context: @autoclosure () -> String, file: StaticString = #filePath,
    line: UInt = #line, _ body: () throws -> Void
  ) -> Bool {
    let before = test.testRun?.totalFailureCount ?? 0
    do {
      try body()
    } catch {
      XCTFail("最初の失敗: \(context()): \(error)", file: file, line: line)
      return false
    }
    guard (test.testRun?.totalFailureCount ?? 0) > before else { return true }
    XCTFail("最初の失敗: \(context())", file: file, line: line)
    return false
  }
}
