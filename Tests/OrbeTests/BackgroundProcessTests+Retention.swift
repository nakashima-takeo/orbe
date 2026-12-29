import Foundation
import XCTest

@testable import Orbe

extension BackgroundProcessTests {
  func testCaptureTailRetainsTrailingBytesAcrossSingleAndMultipleReads() throws {
    let exact = try outcome(
      of: start(
        BackgroundProcess(
          spec(
            "printf 'TAIL_01234' >&2; exit 0",
            stderr: .init(limit: 10, overflowStops: false, retention: .tail)))))
    XCTAssertEqual(exact.ending, .exited(0))
    XCTAssertEqual(String(bytes: exact.stderr.data, encoding: .utf8), "TAIL_01234")
    XCTAssertFalse(exact.stderr.truncated, "上限ちょうどは truncated == false")

    let singleOver = try outcome(
      of: start(
        BackgroundProcess(
          spec(
            "python3 -c 'import sys; sys.stderr.write(\"x\" * 70000 + \"TAIL_END99\")'",
            stderr: .init(limit: 10, overflowStops: false, retention: .tail)))))
    XCTAssertEqual(singleOver.ending, .exited(0))
    XCTAssertEqual(String(bytes: singleOver.stderr.data, encoding: .utf8), "TAIL_END99")
    XCTAssertTrue(singleOver.stderr.truncated)

    let multiLimit = 90 * 1024
    let multiOver = try outcome(
      of: start(
        BackgroundProcess(
          spec(
            "python3 -c 'import sys; sys.stderr.write(\"A\" * 70000 + \"B\" * 70000 + \"FINAL_CAUSE\")'",
            stderr: .init(limit: multiLimit, overflowStops: false, retention: .tail)))))
    XCTAssertEqual(multiOver.ending, .exited(0))
    XCTAssertEqual(multiOver.stderr.data.count, multiLimit)
    XCTAssertTrue(multiOver.stderr.truncated)
    let multiText = try XCTUnwrap(String(bytes: multiOver.stderr.data, encoding: .utf8))
    let expectedHeadAs = multiLimit - 70_000 - "FINAL_CAUSE".utf8.count
    XCTAssertEqual(
      multiText,
      String(repeating: "A", count: expectedHeadAs)
        + String(repeating: "B", count: 70_000)
        + "FINAL_CAUSE")
  }

  func testCaptureTailZeroLimitOverflowStopAndDefaultHeadRetention() throws {
    let zeroLimit = try outcome(
      of: start(
        BackgroundProcess(
          spec(
            "printf 'abc' >&2",
            stderr: .init(limit: 0, overflowStops: false, retention: .tail)))))
    XCTAssertTrue(zeroLimit.stderr.data.isEmpty)
    XCTAssertTrue(zeroLimit.stderr.truncated)

    let stoppingTail = try outcome(
      of: start(
        BackgroundProcess(
          spec(
            "python3 -c 'import sys; sys.stderr.write(\"x\" * 4096); sys.stderr.flush()'; sleep 10",
            elapsed: 10,
            stderr: .init(limit: 16, overflowStops: true, retention: .tail)))))
    XCTAssertEqual(stoppingTail.ending, .limited(.output))
    XCTAssertEqual(stoppingTail.stderr.data.count, 16)
    XCTAssertTrue(stoppingTail.stderr.truncated)

    let defaultHead = try outcome(
      of: start(
        BackgroundProcess(
          spec(
            "printf 'HEAD_01234_TAIL_56789' >&2",
            stderr: .init(limit: 10, overflowStops: false)))))
    XCTAssertEqual(String(bytes: defaultHead.stderr.data, encoding: .utf8), "HEAD_01234")
    XCTAssertTrue(defaultHead.stderr.truncated)
  }
}
