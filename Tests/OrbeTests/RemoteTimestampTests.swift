import Foundation
import OrbeRemoteWire
import XCTest

final class RemoteTimestampTests: OrbeTestCase {
  private func text(_ timestamp: RemoteTimestamp) throws -> String {
    try JSONDecoder().decode([String].self, from: JSONEncoder().encode([timestamp]))[0]
  }

  func testTheSameInstantIsTheSameUTCTextInEveryTimeZone() throws {
    let original = NSTimeZone.default
    defer { NSTimeZone.default = original }
    let instant = RemoteTimestamp(Date(timeIntervalSince1970: 1_798_693_950.123))

    for name in ["Asia/Tokyo", "America/Los_Angeles", "UTC"] {
      NSTimeZone.default = try XCTUnwrap(TimeZone(identifier: name))
      XCTAssertEqual(try text(instant), "2026-12-31T05:12:30.123Z", name)
    }
  }

  func testEveryMillisecondSurvivesTheText() throws {
    let start = 1_798_693_950.0
    let timestamps = (0..<1000).map {
      RemoteTimestamp(Date(timeIntervalSince1970: start + Double($0) / 1000))
    }

    XCTAssertEqual(
      try JSONDecoder().decode([RemoteTimestamp].self, from: JSONEncoder().encode(timestamps)),
      timestamps)
    XCTAssertEqual(
      try timestamps.map { try text($0).suffix(4) },
      (0..<1000).map { String(format: "%03dZ", $0) }.map { $0.suffix(4) })
  }
}
