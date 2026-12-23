import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 検索欄への着地を待つ間の打鍵と、検索欄から出た後の焦点。
extension HarnessStreamSearchTests {
  private func source(inquiries: [HarnessInquiry]) -> HarnessStreamModel.PreviewSource {
    DesignSceneFixtures.harnessSearchSource(
      reply: DesignSceneFixtures.harnessSearchReplyHead, inquiries: inquiries)
  }

  private var inquiry: HarnessInquiry { DesignSceneFixtures.harnessSamplePermissionInquiry() }

  /// 検索欄で `⌘F` をもう一度押してから入力欄へ移っても、後から届いた確認カードに着地する。
  func testInquiryLandsOnDockAfterFindAgainInFieldAndMoveToComposer() throws {
    let stage = try makeLongStage()
    stage.openSearch(typing: "項目")
    XCTAssertTrue(stage.window.performKeyEquivalent(with: .key("f")))
    XCTAssertEqual(stage.focus, .search)
    let composer = try XCTUnwrap(stage.stream.focusCoordinator.composerTextView)
    XCTAssertTrue(stage.window.makeFirstResponder(composer))
    stage.settle()
    XCTAssertEqual(stage.focus, .composer)

    stage.show(source(inquiries: [inquiry]))
    stage.waitFor({ stage.focus == .dock }, "確認カードに着地する")
  }

  /// 確認カードで押した `⌘F` に続く打鍵は、検索欄が出る前でも確認カードを操作しない。
  func testKeysRightAfterFindDoNotOperateInquiryDock() throws {
    let stage = try makeStage(source(inquiries: [inquiry]))
    stage.waitFor({ stage.focus == .dock }, "前提: 確認カードに焦点がある")
    let selected = { stage.stream.inquiryDock.permissionDraftsById["p1"]?.selectedButtonIndex }
    deliverKeyDown(.key("3", []), to: stage.window)
    XCTAssertEqual(selected(), 2, "前提: 数字キーで選択が変わる")

    XCTAssertTrue(stage.window.performKeyEquivalent(with: .key("f")))
    XCTAssertTrue(stage.window.firstResponder === stage.host)
    deliverKeyDown(.key("1", []), to: stage.window)
    XCTAssertEqual(selected(), 2)
    XCTAssertTrue(stage.window.firstResponder === stage.host)
    stage.waitFor({ stage.focus == .search }, "検索欄に着地する")
  }

  /// 入力欄で押した `⌘F` に続く打鍵は、検索欄が出る前でも次の指示に混ざらない。
  func testKeysRightAfterFindDoNotEnterComposer() throws {
    let stage = try makeLongStage()
    XCTAssertEqual(stage.focus, .composer, "前提: 入力欄に焦点がある")
    XCTAssertTrue(stage.window.performKeyEquivalent(with: .key("f")))
    deliverKeyDown(.key("a", []), to: stage.window)
    XCTAssertTrue(stage.window.firstResponder === stage.host)
    XCTAssertEqual(stage.stream.composer.draft, "")
    stage.waitFor({ stage.focus == .search }, "検索欄に着地する")
  }

  /// 検索欄の `Tab` と `⇧Tab` は、確認カード、無ければ入力欄へ移り、検索バーと語を残す。
  func testTabLeavesSearchFieldAndKeepsSearchOpen() throws {
    let cases: [([HarnessInquiry], HarnessFocusCoordinator.ActiveFocus)] = [
      ([], .composer), ([inquiry], .dock),
    ]
    for (inquiries, destination) in cases {
      for key in [NSEvent.SpecialKey.tab, .backTab] {
        let stage = try makeStage(source(inquiries: inquiries))
        stage.openSearch(typing: "項目")
        deliverKeyDown(
          .specialKey(key, key == .backTab ? .shift : []), to: stage.window)
        stage.waitFor({ stage.focus == destination }, "\(destination) へ移る")
        stage.settle()
        XCTAssertEqual(stage.focus, destination)
        XCTAssertTrue(stage.search.isPresented)
        XCTAssertEqual(stage.search.bar.needle, "項目")
      }
    }
  }
}
