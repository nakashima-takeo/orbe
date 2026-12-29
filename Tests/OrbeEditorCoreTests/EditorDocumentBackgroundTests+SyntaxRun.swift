import OrbeTestSupport
import XCTest
import os

@testable import OrbeEditorCore

extension EditorDocumentBackgroundTests {
  func waitForTheSyntaxRun(of document: EditorDocument) throws {
    let worker = try XCTUnwrap(document.syntax)
    let reached = OSAllocatedUnfairLock(initialState: false)
    Task.detached {
      await worker.mark()
      reached.withLock { $0 = true }
    }
    pumpMain(until: { reached.withLock { $0 } }, timeout: 30, "構文の裏の仕事の列の目印")
    nextTurn()
  }

  func finishTheSyntaxRunWithoutReceiving(of document: EditorDocument) throws {
    let worker = try XCTUnwrap(document.syntax)
    XCTAssertTrue(sleepUntil(30) { worker.parseCount == 1 }, "編集を取り込む")
    let reached = OSAllocatedUnfairLock(initialState: false)
    Task.detached {
      await worker.mark()
      reached.withLock { $0 = true }
    }
    XCTAssertTrue(sleepUntil(30) { reached.withLock { $0 } }, "構文の裏の仕事の列の目印")
  }
}

extension SyntaxWorker {
  fileprivate func mark() {}
}
