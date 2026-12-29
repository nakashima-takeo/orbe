import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension RenderedRemoteImagesTests {
  func testRewritingTheTextDoesNotChangeWhichImagesAreRequested() throws {
    let hosted = try hostRendered()
    hosted.window.appearance = NSAppearance(named: .darkAqua)
    let (kept, lost) = (try RemoteImage("残す図"), try RemoteImage("消す図"))
    let (dark, light) = (try RemoteImage("暗い外観の図"), try RemoteImage("明るい外観の図"))
    let images = [kept, lost, dark, light]
    let opened = [kept, lost, dark].map(\.name)
    let written = """
      段落\(kept.markdown)\(kept.markdown)\(lost.markdown)
      <picture>\(dark.source(for: "dark"))<img src="\(light.url)" alt="明暗の図"></picture>
      """
    let other = try caseFile("other.md", "ほかの文書\n")
    let document = try hosted.session.open(
      try caseFile("a.md", written), as: .pinned, form: .code, countsAsOpened: true)

    let first = try requested(images, in: hosted) {
      write("段落" + kept.markdown, to: document)
      hosted.setForm(.rendered)
    }
    XCTAssertEqual(first, opened, "見せる前に消した画像も要求する")

    let shown = try requested(images, in: hosted) {
      write("字だけ\n", to: document)
      try hosted.view.waitVisible("字だけ")
      let unthemed = """
        <picture><source type="image/webp" srcset="\(light.url)"><img src="\(kept.url)" alt="残す図"></picture>
        """
      write("段落\(lost.markdown)\(light.markdown)\(kept.markdown)\n\(unthemed)\n", to: document)
      try waitHeld([light.name], in: hosted)
      append(kept.markdown, to: document)
      try waitHeld([light.name, kept.name], in: hosted)
    }
    XCTAssertEqual(shown, [], "消した画像を書き戻しても、書き方を替えても、もう一方の外観の画像を書いても、要求しない")

    let returned = try requested(images, in: hosted) {
      try hosted.show(other)
      hosted.pane.activate(document.url)
      hosted.waitShown()
    }
    XCTAssertEqual(returned, opened, "戻ったときに要求する画像も、本文に残した画像に依らない")
    try press(kept.name, in: hosted)
    append(kept.markdown, to: document)
    try waitHeld([light.name, kept.name], in: hosted)
  }

  func testRewritingALocalImageDoesNotRequestARemoteImage() throws {
    let hosted = try hostRendered()
    hosted.window.appearance = NSAppearance(named: .darkAqua)
    let (unused, shown) = (try RemoteImage("使わない図"), try RemoteImage("外部の図"))
    let local = try caseFile("near.png", "")
    try pngImage(side: 2).write(to: local)
    func waitLocal(width: Int) throws {
      try hosted.view.wait(
        until: "return document.querySelector('main img')?.naturalWidth === \(width)", "手元の画像が出る")
    }
    let written = """
      <picture>\(unused.source(for: "dark"))<img src="near.png" alt="手元の図"></picture>

      <picture><source media="(prefers-color-scheme: dark)" srcset="near.png">
      <img src="\(shown.url)" alt="外部の図"></picture>

      """
    let opened = try requested([unused, shown], in: hosted) {
      try hosted.show(try caseFile("a.md", written))
      try waitLocal(width: 2)
    }
    XCTAssertEqual(opened, [shown.name])

    let reloaded = try requested([unused, shown], in: hosted) {
      try pngImage(side: 3).write(to: local)
      try waitLocal(width: 3)
    }
    XCTAssertEqual(reloaded, [])
  }

  func testALoadedImageWithoutANaturalSizeStaysWhenItsParagraphChanges() throws {
    let hosted = try hostRendered()
    _ = try caseFile(
      "wide.svg", "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"100vw\" height=\"9\"/>")
    try hosted.show(try caseFile("other.md", "ほかの文書\n"))
    try hosted.view.run(
      """
      window.addEventListener("error", (event) => {
        event.stopPropagation();
        event.target.src = document.querySelector("main img[src^=orbe-rendered]").src;
        event.target.addEventListener("load", () => { window.isReplaced = true; });
      }, true);
      """)
    let written = "![手元の図](wide.svg)\n\n段落" + (try RemoteImage("外部の図").markdown)
    let document = try hosted.show(try caseFile("a.md", written))
    try hosted.view.wait(until: "return window.isReplaced === true", "替えた画像を読み込める")

    write(written.replacingOccurrences(of: "![外部", with: "書き換え![外部"), to: document)
    try hosted.view.waitVisible("書き換え")
    let images = "document.querySelectorAll('main img[src^=orbe-rendered]')"
    XCTAssertEqual(try hosted.view.run("return \(images).length") as? Int, 2, "画像のまま")
  }
}
