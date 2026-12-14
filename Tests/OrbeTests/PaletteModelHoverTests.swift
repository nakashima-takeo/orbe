import SwiftUI
import XCTest

@testable import Orbe

/// ホバー選択追従と入力モダリティ・ガード、および `rows`＋`customBody` 併存時の端到達スクロール要求を検証する。
/// ガードは「選択を置いた側が意図を持っている間は実マウス移動があるまでホバーに奪わせない」で、`selected` への
/// 代入経路が増えても効き続ける必要がある。併存面では先頭・末尾有効行からラップせず上端バナー・下端カードへ到達させる。
@MainActor
final class PaletteModelHoverTests: OrbeTestCase {
  private func model() -> PaletteModel {
    let m = PaletteModel()
    m.rows = (0..<5).map { PaletteModel.RowItem(label: "row\($0)") }
    return m
  }

  /// 初期は `.keyboard`。開いた直後にカーソルがカード上にあってもホバーが初期選択を奪わない。
  func testHoverIsSuppressedBeforeAnyPointerMove() {
    let m = model()
    m.selected = 2
    m.hoverSelect(4)
    XCTAssertEqual(m.selected, 2)
  }

  /// ホバー追従はモダリティを維持し、続くホバーも効き続ける。
  func testHoverKeepsPointerModality() {
    let m = model()
    m.inputModality = .pointer
    m.hoverSelect(1)
    m.hoverSelect(3)
    XCTAssertEqual(m.selected, 3)
  }

  /// キー移動は `.keyboard` へ戻す。スクロールで行がカーソル下へ来ても選択を奪われない。
  func testKeyMoveRestoresKeyboardModality() {
    let m = model()
    m.inputModality = .pointer
    m.move(1)
    m.hoverSelect(4)
    XCTAssertEqual(m.selected, 1)
  }

  /// ホバー以外の代入（絞り込みでの先頭リセット・ドリルイン等、パレットモデルが直接置く経路）も
  /// `.keyboard` へ戻す。矢印移動だけを守ると、打鍵で行が入れ替わった瞬間に奪取が漏れる。
  func testModelDrivenSelectionRestoresKeyboardModality() {
    let m = model()
    m.inputModality = .pointer
    m.selected = 0  // 行集合の入れ替え時にパレットモデルが置く選択
    m.hoverSelect(4)
    XCTAssertEqual(m.selected, 0)
  }

  /// `rows`＋`customBody` 併存時は先頭／末尾有効行でラップせず端到達スクロール要求を出し、
  /// `jump` も両端到達要求を発火する（対: `customBody == nil` では従来どおりラップし要求しない）。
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

    // hoverSelect による選択変更でも scrollEdgeRequest をクリアする。
    m.inputModality = .pointer
    m.hoverSelect(1)
    XCTAssertEqual(m.selected, 1)
    XCTAssertNil(m.scrollEdgeRequest, "hoverSelect で選択が動いたら端スクロール要求をクリア")

    // 対の検証: customBody == nil では端でラップし scrollEdgeRequest を発火しない。
    let plain = PaletteModel()
    plain.rows = m.rows
    plain.place(1)
    plain.move(-1)
    XCTAssertEqual(plain.selected, 2, "通常リストは先頭から ↑ で末尾へラップする")
    XCTAssertNil(plain.scrollEdgeRequest)
  }

  /// `isCustomBodyOnly` の 4 組合せ契約と、全行無効＋`customBody` 併存時の `move` / `jump` 段階スクロール要求を守る。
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

    // 全行無効の併存面: move(1) で customBodyTop → bottom → bottom(トークン更新)。
    m.move(1)
    XCTAssertEqual(m.scrollEdgeRequest?.edge, .customBodyTop)
    m.move(1)
    XCTAssertEqual(m.scrollEdgeRequest?.edge, .bottom)
    let bottomToken = m.scrollEdgeRequest?.token
    m.move(1)
    XCTAssertEqual(m.scrollEdgeRequest?.edge, .bottom)
    XCTAssertNotEqual(m.scrollEdgeRequest?.token, bottomToken)

    // move(-1) で bottom → customBodyTop → top → top(トークン更新)。
    m.move(-1)
    XCTAssertEqual(m.scrollEdgeRequest?.edge, .customBodyTop)
    m.move(-1)
    XCTAssertEqual(m.scrollEdgeRequest?.edge, .top)
    let topToken = m.scrollEdgeRequest?.token
    m.move(-1)
    XCTAssertEqual(m.scrollEdgeRequest?.edge, .top)
    XCTAssertNotEqual(m.scrollEdgeRequest?.token, topToken)

    // jump は全行無効でも両端スクロールを要求する。
    m.jump(1)
    XCTAssertEqual(m.scrollEdgeRequest?.edge, .bottom)
    m.jump(-1)
    XCTAssertEqual(m.scrollEdgeRequest?.edge, .top)

    // 対の検証: customBody == nil の全行無効リストでは move / jump とも no-op。
    m.customBody = nil
    m.clearScrollEdgeRequest()
    XCTAssertFalse(m.isCustomBodyOnly)
    m.move(1)
    m.jump(1)
    XCTAssertNil(m.scrollEdgeRequest)
  }

  /// 選択不変かつ末尾維持では下端系 `scrollEdgeRequest` を維持する一方、
  /// 末尾の下へ行が追加されて非末尾化した場合や選択変化時は下端系要求をクリアし、
  /// `move(-1)` が逆スクロールせず即座に上の有効行へ移動することを守る。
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

    // 選択不変かつ末尾維持の place / clampSelection では下端系要求を維持する。
    m.place(1)
    m.clampSelection()
    XCTAssertEqual(m.scrollEdgeRequest?.edge, .bottom)

    // 末尾の下に有効行が追加されて非末尾化すると clampSelection が下端系要求をクリアする。
    m.rows.append(.init(label: "row-2", enabled: true))
    m.clampSelection()
    XCTAssertEqual(m.selected, 1)
    XCTAssertNil(m.scrollEdgeRequest, "非末尾化で下端系 scrollEdgeRequest をクリア")

    // 仮に非末尾行で .bottom が残っていても move(-1) は段階戻りせず即座に上の行へ移る。
    m.requestScrollEdge(.bottom)
    m.move(-1)
    XCTAssertEqual(m.selected, 0, "非末尾からの ↑ は下段へ逆スクロールせず上の行へ移動")
    XCTAssertNil(m.scrollEdgeRequest)

    // .top は place / clampSelection で消えないが、選択変化時の .customBodyTop はクリアされる。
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
