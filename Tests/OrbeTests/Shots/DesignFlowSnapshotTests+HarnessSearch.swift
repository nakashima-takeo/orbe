import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 会話内検索の視覚 flow（Dark / Light）。`⌘F` で開く → 語を打つ → `Enter` で、畳まれたログ・差分の右端・長いコード・表の右端・
/// 長い発話・省略されたコマンドの一致へ順に移る → 回答が伸びる → リンクの URL 表示が検索バーを避ける → `Esc` で閉じる、を撮る。
extension DesignFlowSnapshotTests {
  func testHarnessSearch() throws {
    let dir = previewDir("flows")
    for dark in [true, false] {
      let stage = try HarnessSearchStage(
        source: DesignSceneFixtures.harnessSearchSource(
          reply: DesignSceneFixtures.harnessSearchReplyHead),
        size: NSSize(width: 920, height: 680), dark: dark)
      defer { stage.tearDown() }
      placeOffscreen(stage.window)
      let window = stage.window
      let search = stage.search

      XCTAssertTrue(window.performKeyEquivalent(with: .key("f")))
      stage.waitFor({ stage.focus == .search }, "検索欄に焦点が入る")
      try stage.capture(index: 0, label: "opened", dark: dark, dir: dir)

      let before = try stage.scrollOffset()
      for character in DesignSceneFixtures.harnessSearchNeedle {
        deliverKeyDown(.key(String(character), []), to: window)
      }
      stage.waitFor({ search.hasAnswer && search.matches.count == 7 }, "語の一致がすべて見つかる")
      stage.settle()
      XCTAssertEqual(try stage.scrollOffset(), before, accuracy: 0.5, "語を打つだけでは画面を動かさない")
      try stage.capture(index: 1, label: "typed", dark: dark, dir: dir)

      let labels = ["folded_log", "diff_trailing", "code", "table_trailing", "request", "command"]
      for (offset, label) in labels.enumerated() {
        deliverKeyDown(.specialKey(.carriageReturn), to: window)
        stage.waitFor({ search.bar.matchSelected == offset + 1 }, "\(label) の一致を選ぶ")
        stage.awaitCurrentMatch(label)
        try stage.capture(index: offset + 2, label: label, dark: dark, dir: dir)
      }

      deliverKeyDown(.specialKey(.carriageReturn), to: window)
      stage.awaitCurrentMatch("応答中の回答")
      let landed = try stage.scrollOffset()
      stage.extendReply()
      XCTAssertEqual(search.bar.matchSelected, 7)
      XCTAssertEqual(try stage.scrollOffset(), landed, accuracy: 0.5, "回答が伸びても位置を保つ")
      try stage.capture(index: 8, label: "reply_extended", dark: dark, dir: dir)

      try stage.hoverLinkAtBottomInNarrowWindow()
      try stage.capture(index: 9, label: "link_hover", dark: dark, dir: dir)
      stage.clearHover()

      deliverKeyDown(.key("\u{1b}", []), to: window)
      stage.waitFor({ stage.focus == .composer }, "入力欄へ戻る")
      try stage.capture(index: 10, label: "closed", dark: dark, dir: dir)
    }
  }
}

extension HarnessSearchStage {
  fileprivate func extendReply() {
    stream.previewSource = DesignSceneFixtures.harnessSearchSource(
      reply: DesignSceneFixtures.harnessSearchReplyHead
        + DesignSceneFixtures.harnessSearchReplyTail)
    stream.handleBodyChange(.hubEvent(.pendingChanged(sessionId: "s1")))
    pause(0.4)
  }

  /// 下端の左右どちらにも URL が収まらない幅へ窓を狭め、会話の下端の中央にポインタを置いて、リンクの URL を左上へ退避させる。
  fileprivate func hoverLinkAtBottomInNarrowWindow() throws {
    resize(width: 560)
    var target: (HarnessInlineLinkTextView, HarnessTextLayoutManager.LinkHitRect)?
    for textView in views(HarnessInlineLinkTextView.self) {
      guard let container = textView.textContainer else { continue }
      let hit = textView.harnessLayoutManager.linkHitRects(
        in: container, origin: textView.textContainerOrigin
      ).first { $0.payload.url.absoluteString == DesignSceneFixtures.harnessSearchLinkURL }
      if let hit { target = (textView, hit) }
    }
    let (textView, hit) = try XCTUnwrap(target)
    let viewport = host.linkHoverViewportRect
    let point = host.convert(NSPoint(x: viewport.midX, y: viewport.minY + 14), to: nil)
    window.pointer = point
    XCTAssertTrue(
      host.linkHoverController.updateHover(
        owner: textView, link: hit.payload, windowPoint: point))
    settle()
    XCTAssertEqual(host.linkHover?.model.corner, .topLeft)
  }

  private func resize(width: CGFloat) {
    window.setContentSize(NSSize(width: width, height: 680))
    pause(0.4)
  }

  fileprivate func clearHover() {
    host.clearHoveredLink()
    resize(width: 920)
  }

  /// 表示のアニメーションが収まるまで待つ。
  private func pause(_ seconds: TimeInterval) {
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    settle()
  }

  fileprivate func capture(index: Int, label: String, dark: Bool, dir: URL) throws {
    pause(0.2)
    let target = try XCTUnwrap(window.contentView)
    let rep = try XCTUnwrap(target.bitmapImageRepForCachingDisplay(in: target.bounds))
    target.cacheDisplay(in: target.bounds, to: rep)
    let file = dir.appendingPathComponent(
      String(format: "harness_search_%02d_%@%@.png", index, label, dark ? "" : "_light"))
    try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: file)
    print("[flow] wrote \(file.path)")
  }
}
