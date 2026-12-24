import AppKit
import XCTest

/// `NSAlert` のシートの文言を読んで閉じる共有補助（`OrbeTestCase` 拡張）。
@MainActor
extension OrbeTestCase {
  struct AlertSheetContent {
    let labels: [String]
    let targetText: String?
  }

  func dismissAlertSheet(
    on window: OrbeWindowFake, context: String,
    returnCode: NSApplication.ModalResponse = .alertFirstButtonReturn
  ) throws -> AlertSheetContent {
    let sheet = try XCTUnwrap(window.attachedSheet, "シートが提示される: \(context)")
    var labels: [String] = []
    var targetText: String?
    if let content = sheet.contentView {
      collectAlertContent(in: content, labels: &labels, targetText: &targetText)
    }
    window.endSheet(sheet, returnCode: returnCode)
    XCTAssertNil(window.attachedSheet)
    return AlertSheetContent(labels: labels, targetText: targetText)
  }

  private func collectAlertContent(
    in view: NSView, labels: inout [String], targetText: inout String?
  ) {
    if let field = view as? NSTextField, !field.stringValue.isEmpty {
      labels.append(field.stringValue)
    } else if let textView = view as? NSTextView, !textView.string.isEmpty {
      targetText = textView.string
    }
    for sub in view.subviews {
      collectAlertContent(in: sub, labels: &labels, targetText: &targetText)
    }
  }
}
