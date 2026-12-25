import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class RenderedPictureTests: OrbeTestCase {
  private static func svg(_ attributes: String) -> String {
    #"<svg xmlns="http://www.w3.org/2000/svg" \#(attributes)><circle cx="6" cy="6" r="6"/></svg>"#
  }

  func testAnSvgFitsTheBodyAndKeepsItsProportions() throws {
    let samples = [
      (attributes: #"width="200" height="100""#, size: NSSize(width: 200, height: 100)),
      (attributes: #"viewBox="0 0 24 12""#, size: NSSize(width: 24, height: 12)),
      (attributes: #"viewBox="0 0 400 1""#, size: NSSize(width: 400, height: 1)),
      (attributes: #"viewBox="0 0 1 200""#, size: NSSize(width: 1, height: 200)),
      (attributes: #"width="4000" height="1000""#, size: NSSize(width: 4000, height: 1000)),
      (attributes: #"width="500" height="5000""#, size: NSSize(width: 500, height: 5000)),
    ]
    let hosted = try hostRendered()
    for (index, (attributes, size)) in samples.enumerated() {
      try hosted.show(try caseFile("\(index).svg", Self.svg(attributes)))
      let found = try hosted.view.run(
        """
        const box = document.images[0].getBoundingClientRect();
        return [box.left, box.top, box.width, box.height, innerWidth, innerHeight];
        """)
      let values = try XCTUnwrap(found as? [Double])
      let picture = NSRect(x: values[0], y: values[1], width: values[2], height: values[3])
      let body = NSRect(x: 0, y: 0, width: values[4], height: values[5])
      XCTAssertTrue(body.contains(picture), "\(attributes): \(picture) が \(body) に収まる")
      let scale = max(picture.width, picture.height) / max(size.width, size.height)
      XCTAssertEqual(picture.width, size.width * scale, accuracy: 0.05, "\(attributes): 縦横比")
      XCTAssertEqual(picture.height, size.height * scale, accuracy: 0.05, "\(attributes): 縦横比")
      if index == 0 {
        XCTAssertEqual(picture.width, size.width, accuracy: 1, "\(attributes): 指定された大きさ")
      } else {
        let share = max(picture.width / body.width, picture.height / body.height)
        XCTAssertGreaterThan(share, 0.6, "\(attributes): 本体いっぱい")
      }
    }
  }

  func testThePictureFollowsTheTextAndSaysWhenItCannotBeShown() throws {
    let hosted = try hostRendered()
    let document = try hosted.show(
      try caseFile("a.svg", Self.svg(#"width="200" height="100""#)))
    func replaceText(with text: String) {
      document.surface.selectedRange = NSRange(location: 0, length: document.text.length)
      document.surface.placeView.perform(#selector(NSResponder.insertText(_:)), with: text)
    }

    let title = L10n.string(.editorSvgUnavailableTitle, .ja)
    let unavailable = [
      "<svg", Self.svg(#"width="0" height="100""#), Self.svg(#"height="0" viewBox="0 0 24 12""#),
    ]
    for text in unavailable {
      replaceText(with: text)
      try hosted.view.wait(
        until:
          "return document.body.innerText.includes('\(title)') && document.images.length === 0",
        "\(text): 絵の代わりに文言が出る")
      XCTAssertEqual(hosted.session.form(of: document.url), .rendered)

      replaceText(with: Self.svg(#"width="120" height="60""#))
      try hosted.view.wait(
        until: "return document.images[0]?.naturalWidth === 120", "本文が直れば、新しい絵が出る")
    }
  }

  func testOnlyAZeroWidthOrHeightOnTheRootCountsAsZeroSize() {
    let zero = [
      #"<svg width="0" height="100"/>"#, #"<svg viewBox="0 0 24 12" height='0px'>"#,
      #"<svg width = " .0em ">"#, #"<svg width="0.0e3">"#,
      """
      <?xml version="1.0"?>
      <!-- don't: <svg width="5"> -->
      <!DOCTYPE svg PUBLIC "-//W3C//DTD SVG 1.1//EN" "svg11.dtd" [
        <!-- it's ]> --> <!ENTITY a "<svg width='5'>">
      ]>
      <s:svg xmlns:s="http://www.w3.org/2000/svg"
        id=">" width="0">
      """,
    ]
    let others = [
      #"<svg width="10" height="0.5"><rect width="0"/></svg>"#, #"<svg viewBox="0 0 400 1"/>"#,
      #"<svg stroke-width="0" x:height="0"/>"#, #"<svg id=' width="0"'/>"#, #"<svg width="05"/>"#,
      #"<svg width="0%" style="height:0"/>"#, #"<!-- <svg width="0"/> --><svg/>"#, "<svg", "",
      #"<!-- a --><svg width="5"><!-- b --><rect width="0"/></svg>"#,
    ]
    for text in zero { XCTAssertTrue(RenderedPicture.hasZeroSize(TextRope(text)), text) }
    for text in others { XCTAssertFalse(RenderedPicture.hasZeroSize(TextRope(text)), text) }
  }

  func testRenamingToAnotherKindShowsTheDocumentAsThatKind() throws {
    let hosted = try hostRendered()
    let (pane, view) = (hosted.pane, hosted.view)
    let document = try hosted.show(try caseFile("a.md", "段落\n"))
    func rename(to name: String) {
      XCTAssertTrue(hosted.tab.group.rename(document.url, to: name), name)
      pane.layoutSubtreeIfNeeded()
    }
    pane.showSearch(seed: "段落")

    rename(to: "a.svg")
    hosted.waitShown()
    try view.wait(
      until: "return document.body.innerText.includes('\(title(.editorSvgUnavailableTitle))')",
      "SVG として読む")
    XCTAssertNil(pane.findField.model, "探す対象の無い欄は閉じる")
    XCTAssertEqual(pane.renderedContextMenu().items.map(\.title), [])

    rename(to: "a.md")
    hosted.waitShown()
    try view.waitVisible("段落")
    XCTAssertEqual(pane.renderedContextMenu().items.map(\.title), [title(.menuCopy)])

    rename(to: "a.html")
    XCTAssertTrue(pane.document === document, "コード表示になる")
    XCTAssertEqual(pane.fileAction, .openInBrowser(saves: false))
    rename(to: "a.svg")
    XCTAssertTrue(pane.document === document, "コード表示のまま")
    XCTAssertEqual(pane.fileAction, .show(.rendered))
  }
}
