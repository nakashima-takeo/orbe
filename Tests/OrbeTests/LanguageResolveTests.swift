import XCTest

@testable import Orbe

final class LanguageResolveTests: OrbeTestCase {
  func testJapanesePrefixResolvesToJa() {
    XCTAssertEqual(Language.resolve(preferred: "ja-JP"), .ja, "地域付きも ja 接頭辞で日本語")
  }

  func testOtherOrMissingResolvesToEn() {
    XCTAssertEqual(Language.resolve(preferred: "fr"), .en, "未対応言語は英語へ倒す")
    XCTAssertEqual(Language.resolve(preferred: nil), .en, "OS 設定が空でも既定は英語")
  }
}
