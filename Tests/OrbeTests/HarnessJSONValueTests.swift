import Foundation
import XCTest

@testable import Orbe

final class HarnessJSONValueTests: OrbeTestCase {
  func testDeeplyNestedJSONIsRejectedWithoutExhaustingABackgroundThreadStack() throws {
    let hidden = "\"\u{2200}" + Self.nested(100_000)
    let readable = [
      "128 段": Data(Self.nested(128).utf8),
      "文字列の中の括弧": Data(("[\"" + String(repeating: "[", count: 200) + "\"]").utf8),
    ]
    let rejected = [
      "129 段": Data(Self.nested(129).utf8),
      "10 万段": Data(Self.nested(100_000).utf8),
      "閉じない 10 万段": Data(String(repeating: "[", count: 100_000).utf8),
      "UTF-16 の 400 段": Self.nested(400).data(using: .utf16LittleEndian),
      "UTF-16 の引用符に見えるバイトの後の 10 万段": hidden.data(using: .utf16BigEndian),
    ]
    for (name, json) in readable {
      XCTAssertNotNil(Self.parseOnSmallStack(json), name)
    }
    for (name, json) in rejected {
      XCTAssertNil(Self.parseOnSmallStack(try XCTUnwrap(json, name)), name)
    }
  }

  private static func nested(_ levels: Int) -> String {
    String(repeating: "[", count: levels) + String(repeating: "]", count: levels)
  }

  private final class Box: @unchecked Sendable {
    var value: HarnessJSONValue?
  }

  private static func parseOnSmallStack(_ json: Data) -> HarnessJSONValue? {
    let box = Box()
    let done = DispatchSemaphore(value: 0)
    let thread = Thread {
      box.value = HarnessJSONValue.parse(line: json)
      done.signal()
    }
    thread.stackSize = 512 * 1024
    thread.start()
    done.wait()
    return box.value
  }
}
