import Foundation
import XCTest

@testable import OrbeEditorCore

final class SyntaxParserTests: XCTestCase {
  func testClosingStopsAParseInProgress() throws {
    let registry = LanguageRegistry(queriesRoot: Queries.root)
    let rules = try XCTUnwrap(registry.rules(for: SyntaxLanguage.swift))
    let text = TextRope(String(repeating: "let a = f(b, c) + 1 // note\n", count: 40_000))
    for round in 1...5 {
      let cancellation = SyntaxCancellation()
      let parser = SyntaxParser(cancellation: cancellation)
      let signal = DispatchSemaphore(value: 0)
      DispatchQueue.global().async {
        signal.wait()
        cancellation.cancel()
      }
      let started = Date()
      signal.signal()
      let outcome = parser.parse(rules.language, ranges: [], old: nil, text: text, origin: 0)
      guard case .cancelled = outcome else {
        return XCTFail("\(round) 回目: \(Date().timeIntervalSince(started)) 秒で最後まで解析した")
      }
    }
  }
}
