import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessStreamSearchTests {
  private func source(inquiries: [HarnessInquiry]) -> HarnessStreamModel.PreviewSource {
    DesignSceneFixtures.harnessSearchSource(
      reply: DesignSceneFixtures.harnessSearchReplyHead, inquiries: inquiries)
  }

  private var inquiry: HarnessInquiry { DesignSceneFixtures.harnessSamplePermissionInquiry() }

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

  func testKeysRightAfterFindInInquiryDockEnterSearchField() throws {
    let stage = try makeStage(source(inquiries: [inquiry]))
    stage.waitFor({ stage.focus == .dock }, "前提: 確認カードに焦点がある")
    let selected = { stage.stream.inquiryDock.permissionDraftsById["p1"]?.selectedButtonIndex }
    deliverKeyDown(.key("3", []), to: stage.window)
    XCTAssertEqual(selected(), 2, "前提: 数字キーで選択が変わる")

    XCTAssertTrue(stage.window.performKeyEquivalent(with: .key("f")))
    deliverKeyDown(.key("1", []), to: stage.window)
    XCTAssertEqual(stage.search.bar.needle, "1")
    stage.settle()
    deliverKeyDown(.key("2", []), to: stage.window)
    XCTAssertEqual(stage.search.bar.needle, "12", "着地の後始末が打った文字を選択せず、次の打鍵で置き換わらない")
    XCTAssertEqual(selected(), 2)
  }

  func testKeysRightAfterFindInComposerEnterSearchField() throws {
    let stage = try makeLongStage()
    XCTAssertEqual(stage.focus, .composer, "前提: 入力欄に焦点がある")
    XCTAssertTrue(stage.window.performKeyEquivalent(with: .key("f")))
    deliverKeyDown(.key("a", []), to: stage.window)
    XCTAssertEqual(stage.search.bar.needle, "a")
    XCTAssertEqual(stage.stream.composer.draft, "")
  }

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
