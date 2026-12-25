import CryptoKit
import Foundation
import XCTest

@testable import OrbeEditorCore

final class DiskSyncTests: XCTestCase {
  private func synced(_ text: String) -> DiskSync {
    DiskSync(.init(text: TextRope(text), digest: SHA256.hash(data: Data(text.utf8)), hasBOM: false))
  }

  func testAnOutcomeOfAnOlderVersionIsIgnored() {
    var sync = synced("abc")
    XCTAssertTrue(sync.textDidChange(length: 3), "前提: 長さが同じなら確かめ中")
    XCTAssertFalse(sync.settle(ComparisonOutcome(version: 1, same: true), version: 2))
    XCTAssertTrue(sync.isDirty, "古い版の「同じ」で下ろさない")
    XCTAssertTrue(sync.settle(ComparisonOutcome(version: 2, same: true), version: 2))
    XCTAssertFalse(sync.isDirty)
  }

  func testAnOutcomeIsIgnoredUnlessChecking() {
    var sync = synced("abc")
    XCTAssertTrue(sync.textDidChange(length: 3))
    XCTAssertFalse(sync.textDidChange(length: 4), "前提: 長さが違えばその場で違う")
    XCTAssertFalse(sync.settle(ComparisonOutcome(version: 2, same: true), version: 2))
    XCTAssertTrue(sync.isDirty)

    sync.sync(
      .init(text: TextRope("abcd"), digest: SHA256.hash(data: Data("abcd".utf8)), hasBOM: false))
    XCTAssertFalse(sync.settle(ComparisonOutcome(version: 2, same: false), version: 2))
    XCTAssertFalse(sync.isDirty, "揃った後の「違う」で立てない")
  }
}
