import SwiftUI
import XCTest

@testable import Orbe

@MainActor
final class PaletteModelHoverTests: OrbeTestCase {
  private func model() -> PaletteModel {
    let m = PaletteModel()
    m.rows = (0..<5).map { PaletteModel.RowItem(label: "row\($0)") }
    return m
  }

  func testHoverKeepsPointerModality() {
    let m = model()
    m.inputModality = .pointer
    m.hoverSelect(1)
    m.hoverSelect(3)
    XCTAssertEqual(m.selected, 3)
  }

  func testModelDrivenSelectionRestoresKeyboardModality() {
    let m = model()
    m.inputModality = .pointer
    m.selected = 0
    m.hoverSelect(4)
    XCTAssertEqual(m.selected, 0)
  }

  func testCombinedCustomBodyMoveAndJumpRequestScrollEdgesWithoutWrapping() {
    let m = PaletteModel()
    m.rows = [
      .init(label: "banner", enabled: false, failure: true),
      .init(label: "action-1", enabled: true),
      .init(label: "action-2", enabled: true),
    ]
    m.customBody = AnyView(EmptyView())
    m.place(1)

    m.move(-1)
    XCTAssertEqual(m.selected, 1, "先頭有効行からの ↑ はラップしない")
    XCTAssertEqual(m.scrollEdgeRequest?.edge, .top)

    m.move(1)
    XCTAssertEqual(m.selected, 2, "通常移動で端要求をクリアする")
    XCTAssertNil(m.scrollEdgeRequest)

    m.move(1)
    XCTAssertEqual(m.selected, 2, "末尾有効行からの 1 回目 ↓ は customBodyTop へ進む")
    XCTAssertEqual(m.scrollEdgeRequest?.edge, .customBodyTop)

    m.move(1)
    XCTAssertEqual(m.selected, 2, "customBodyTop からの 2 回目 ↓ は bottom へ進む")
    XCTAssertEqual(m.scrollEdgeRequest?.edge, .bottom)
    let firstBottomToken = m.scrollEdgeRequest?.token
    m.move(1)
    XCTAssertEqual(m.scrollEdgeRequest?.edge, .bottom)
    XCTAssertNotEqual(m.scrollEdgeRequest?.token, firstBottomToken, "再度の端押しでトークン更新")

    m.move(-1)
    XCTAssertEqual(m.selected, 2, "bottom からの ↑ は selected を維持して customBodyTop へ戻す")
    XCTAssertEqual(m.scrollEdgeRequest?.edge, .customBodyTop)

    m.move(-1)
    XCTAssertEqual(m.selected, 2, "customBodyTop からの ↑ は端要求をクリアして末尾有効行へ戻す")
    XCTAssertNil(m.scrollEdgeRequest)

    m.move(-1)
    XCTAssertEqual(m.selected, 1, "端要求クリア後の ↑ で 1 つ上の有効行へ戻る")
    XCTAssertNil(m.scrollEdgeRequest)

    m.jump(-1)
    XCTAssertEqual(m.selected, 1)
    XCTAssertEqual(m.scrollEdgeRequest?.edge, .top)
    m.jump(1)
    XCTAssertEqual(m.selected, 2)
    XCTAssertEqual(m.scrollEdgeRequest?.edge, .bottom)

    m.inputModality = .pointer
    m.hoverSelect(1)
    XCTAssertEqual(m.selected, 1)
    XCTAssertNil(m.scrollEdgeRequest, "hoverSelect で選択が動いたら端スクロール要求をクリア")

    let plain = PaletteModel()
    plain.rows = m.rows
    plain.place(1)
    plain.move(-1)
    XCTAssertEqual(plain.selected, 2, "通常リストは先頭から ↑ で末尾へラップする")
    XCTAssertNil(plain.scrollEdgeRequest)
  }

  func testIsCustomBodyOnlyAndAllDisabledCombinedScrollRequests() {
    let m = PaletteModel()
    XCTAssertFalse(m.isCustomBodyOnly, "rows 空・customBody nil は false")

    m.customBody = AnyView(EmptyView())
    XCTAssertTrue(m.isCustomBodyOnly, "rows 空・customBody 非 nil のみ true")

    m.rows = [
      .init(label: "error-banner", enabled: false, failure: true),
      .init(label: "info-row", enabled: false),
    ]
    XCTAssertFalse(m.isCustomBodyOnly, "rows 非空の併存面は false")

    m.move(1)
    XCTAssertEqual(m.scrollEdgeRequest?.edge, .customBodyTop)
    m.move(1)
    XCTAssertEqual(m.scrollEdgeRequest?.edge, .bottom)
    let bottomToken = m.scrollEdgeRequest?.token
    m.move(1)
    XCTAssertEqual(m.scrollEdgeRequest?.edge, .bottom)
    XCTAssertNotEqual(m.scrollEdgeRequest?.token, bottomToken)

    m.move(-1)
    XCTAssertEqual(m.scrollEdgeRequest?.edge, .customBodyTop)
    m.move(-1)
    XCTAssertEqual(m.scrollEdgeRequest?.edge, .top)
    let topToken = m.scrollEdgeRequest?.token
    m.move(-1)
    XCTAssertEqual(m.scrollEdgeRequest?.edge, .top)
    XCTAssertNotEqual(m.scrollEdgeRequest?.token, topToken)

    m.jump(1)
    XCTAssertEqual(m.scrollEdgeRequest?.edge, .bottom)
    m.jump(-1)
    XCTAssertEqual(m.scrollEdgeRequest?.edge, .top)

    m.customBody = nil
    m.clearScrollEdgeRequest()
    XCTAssertFalse(m.isCustomBodyOnly)
    m.move(1)
    m.jump(1)
    XCTAssertNil(m.scrollEdgeRequest)
  }

  func testCombinedBottomEdgeClearsOnNonLastOrSelectionChangeAndPreservesTop() {
    let m = PaletteModel()
    m.rows = [
      .init(label: "row-0", enabled: true),
      .init(label: "row-1", enabled: true),
    ]
    m.customBody = AnyView(EmptyView())
    m.place(1)
    m.jump(1)
    XCTAssertEqual(m.scrollEdgeRequest?.edge, .bottom)

    m.place(1)
    m.clampSelection()
    XCTAssertEqual(m.scrollEdgeRequest?.edge, .bottom)

    m.rows.append(.init(label: "row-2", enabled: true))
    m.clampSelection()
    XCTAssertEqual(m.selected, 1)
    XCTAssertNil(m.scrollEdgeRequest, "非末尾化で下端系 scrollEdgeRequest をクリア")

    m.requestScrollEdge(.bottom)
    m.move(-1)
    XCTAssertEqual(m.selected, 0, "非末尾からの ↑ は下段へ逆スクロールせず上の行へ移動")
    XCTAssertNil(m.scrollEdgeRequest)

    m.place(2)
    m.move(1)
    XCTAssertEqual(m.scrollEdgeRequest?.edge, .customBodyTop)
    m.place(0)
    XCTAssertNil(m.scrollEdgeRequest, "選択変化で下端系要求をクリア")

    m.requestScrollEdge(.top)
    m.place(1)
    m.clampSelection()
    XCTAssertEqual(m.scrollEdgeRequest?.edge, .top, "上端復帰要求は place/clampSelection で維持")
  }
}
